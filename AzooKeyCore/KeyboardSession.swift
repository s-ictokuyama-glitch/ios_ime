import Foundation
import KanaKanjiConverterModule

protocol KeyboardConverter: Actor {
    func primary(_ reading: String) async throws -> [String]
    func refine(_ request: ConversionRequest) async throws -> Inference
}

extension OnDeviceConverter: KeyboardConverter {}

enum ConversionStage: String {
    case input = "入力中"
    case primary = "一次"
    case refining = "文脈…"
    case refined = "文脈"
}

struct DocumentContext: Equatable {
    let left: String?
    let selection: String?
    let right: String?
}

@MainActor
protocol KeyboardDocument {
    var context: DocumentContext { get }
    func mark(_ text: String, cursor: Int)
    func commit()
    func insert(_ text: String)
    func deleteBackward()
}

extension KeyboardDocument {
    func mark(_ text: String) {
        mark(text, cursor: text.utf16.count)
    }
}

@MainActor
final class KeyboardSession {
    enum Key {
        case flick(FlickKey, FlickDirection?)
        case convert, select(String)
        case delete, space, commit, newline
    }

    private enum ConversionWork {
        case idle, waiting
        case running(Task<Void, Never>)

        var active: Bool {
            if case .idle = self { return false }
            return true
        }
    }

    private let document: any KeyboardDocument
    private let converter: (any KeyboardConverter)?
    private let timer: (any ConversionTimer)?
    private var beforeChange: DocumentContext?
    private var context: DocumentContext?
    private let store: PersonalStore
    private var conversion = ConversionWork.idle
    private var generation = 0
    private var conversionEnabled = true
    private(set) var reading = ""
    private var readingCursor = 0
    private(set) var candidates: [String] = []
    private(set) var selectedCandidate: String?
    private(set) var pressedCandidate: String?
    private var pendingResult: (choices: [String], inference: Inference)?
    private(set) var inference: Inference?
    private(set) var conversionFailed = false
    var onChange: (() -> Void)?

    init(document: any KeyboardDocument, converter: (any KeyboardConverter)? = nil,
         store: PersonalStore = .init(), timer: (any ConversionTimer)? = nil) {
        self.document = document
        self.converter = converter
        self.store = store
        self.timer = converter == nil ? nil : (timer ?? DispatchConversionTimer())
        self.timer?.onFire = { [weak self] in
            guard let self, case .waiting = self.conversion else { return }
            self.conversion = .idle
            self.convert()
        }
    }

    var stage: ConversionStage {
        if inference != nil { return .refined }
        if candidates.isEmpty { return .input }
        if case .running = conversion { return .refining }
        if pendingResult != nil { return .refining }
        return .primary
    }

    var readingCorrection: ReadingCorrection? {
        guard let correction = inference?.correction,
              (selectedCandidate ?? candidates.first) == correction.surface else { return nil }
        return correction
    }

    var readingHighlight: (text: String, range: NSRange, edit: String, spoken: String)? {
        guard let correction = readingCorrection else { return nil }
        let range = NSRange(location: correction.utf16Offset, length: 1)
        let fixed = (correction.reading as NSString).substring(with: range)
        let spoken = reading + "、誤打鍵補正、" + correction.reading
        if readingCursor < correction.reading.utf16.count {
            let gap = NSRange(location: range.location, length: 0)
            let text = (reading as NSString).replacingCharacters(in: gap, with: "│")
            return (text, range, "＋" + fixed, spoken)
        }
        let before = (reading as NSString).substring(with: range)
        return (reading, range, before + " → " + fixed, spoken)
    }

    var personal: PersonalData { store.data }
    var location: StorageLocation? { store.location }
    var storageState: StorageState { store.state }
    var saveFailed: Bool { store.saveFailed }

    func openStorage(shared: (any StorageContainer)?, local: any StorageContainer) async throws {
        let opening = storageState == .opening
        try await store.open(shared: shared, local: local)
        if opening { revertToReading() }
    }

    func setConversionEnabled(_ enabled: Bool) {
        guard conversionEnabled != enabled else { return }
        conversionEnabled = enabled
        revertToReading()
    }

    func setDelay(milliseconds: Int) {
        let delay = min(350, max(100, milliseconds))
        guard delay != personal.delayMilliseconds else { return }
        store.update { $0.delayMilliseconds = delay }
        switch conversion {
        case .idle: break
        case .waiting: timer?.arm(milliseconds: delay)
        case .running: revertToReading()
        }
    }

    func useModel(_ model: KeyboardModel) {
        guard model != personal.model else { return }
        store.update { $0.model = model }
        revertToReading()
    }

    func register(reading: String, surface: String) throws {
        try store.checkCanEditDictionary()
        guard PersonalData.validTerm(reading), PersonalData.validTerm(surface) else { throw PersonalData.Invalid.word }
        let words = personal.dictionary[reading] ?? []
        if words.contains(surface) { return }
        guard !words.isEmpty || personal.dictionary.count < PersonalData.maxReadings,
              words.count < PersonalData.maxWords else { throw PersonalData.Invalid.limit }
        store.update { $0.dictionary[reading, default: []].append(surface) }
        revertToReading()
    }

    func unregister(reading: String, surface: String) throws {
        try store.checkCanEditDictionary()
        store.update {
            $0.dictionary[reading]?.removeAll { $0 == surface }
            if $0.dictionary[reading]?.isEmpty == true { $0.dictionary[reading] = nil }
        }
        revertToReading()
    }

    func flush() async throws {
        try await store.flush()
    }

    func backup() async throws -> Data {
        try await store.backup()
    }

    func restore(_ bytes: Data) async throws {
        let interrupted = conversion.active || pendingResult != nil
        cancelConversion()
        let previous = generation
        do {
            try await store.restore(bytes)
        } catch {
            if interrupted, previous == generation { revertToReading() }
            throw error
        }
        revertToReading()
    }

    func detach() {
        onChange = nil
        timer?.onFire = nil
        reset()
    }

    deinit {
        if case let .running(task) = conversion { task.cancel() }
    }

    func documentWillChange() {
        beforeChange = document.context
    }

    func documentDidChange() {
        if let beforeChange, beforeChange != document.context {
            reset()
        }
        beforeChange = nil
    }

    func beginCandidatePress(_ text: String) {
        guard candidates.contains(text) else { return }
        pressedCandidate = text
    }

    func cancelCandidatePress() {
        guard pressedCandidate != nil else { return }
        pressedCandidate = nil
        if let pendingResult {
            self.pendingResult = nil
            show(pendingResult.choices, inference: pendingResult.inference)
        } else if conversionFailed {
            onChange?()
        }
    }

    func press(_ key: Key) {
        beforeChange = nil
        switch key {
        case let .flick(key, direction):
            guard let text = key.text(for: direction) else { return }
            if key.isPunctuation {
                commit(punctuation: text)
                return
            }
            if reading.isEmpty { context = document.context }
            reading += text
            readingCursor += text.utf16.count
            updateReading(immediate: key.hasClosingBracket && direction == .right)
        case .convert:
            convert()
        case let .select(candidate):
            guard candidates.contains(candidate) else { return }
            cancelConversion()
            selectedCandidate = candidate
            document.mark(candidate)
        case .delete:
            if reading.isEmpty {
                document.deleteBackward()
            } else {
                readingCursor -= reading.removeLast().utf16.count
                updateReading()
            }
        case .commit:
            commit()
        case .space:
            commit()
            document.insert(" ")
        case .newline:
            commit()
            document.insert("\n")
        }
    }

    private func commit(punctuation: String? = nil) {
        guard !reading.isEmpty else {
            if let punctuation { document.insert(punctuation) }
            return
        }
        let surface = selectedCandidate ?? candidates.first ?? reading
        if let first = candidates.first {
            store.update { [reading] in $0.record(reading: reading, surface: surface, corrected: surface != first) }
        }
        reset()
        if let punctuation { document.mark(surface + punctuation) }
        document.commit()
    }

    private func reset() {
        clearCandidates()
        reading = ""
        readingCursor = 0
        context = nil
    }

    private func cancelConversion() {
        generation &+= 1
        pressedCandidate = nil
        pendingResult = nil
        let previous = conversion
        conversion = .idle
        switch previous {
        case .idle: break
        case .waiting: timer?.cancel()
        case let .running(task): task.cancel()
        }
    }

    private func clearCandidates(rearming: Bool = false) {
        if rearming, case .waiting = conversion { return }
        cancelConversion()
        candidates = []
        selectedCandidate = nil
        inference = nil
        conversionFailed = false
    }

    func revertToReading() {
        guard !reading.isEmpty else { return }
        updateReading()
    }

    private func updateReading(immediate: Bool = false) {
        let shouldWait = !reading.isEmpty && !immediate && conversionEnabled
        clearCandidates(rearming: shouldWait)
        document.mark(reading, cursor: readingCursor)
        if reading.isEmpty {
            context = nil
            document.commit()
        } else if immediate {
            convert()
        } else if shouldWait, let timer {
            conversion = .waiting
            timer.arm(milliseconds: store.data.delayMilliseconds)
        }
    }

    private func convert() {
        guard conversionEnabled, let converter, let context, !reading.isEmpty else { return }
        let wasConverted = !candidates.isEmpty
        clearCandidates()
        if wasConverted { document.mark(reading, cursor: readingCursor) }
        let input = ConversionRequest(reading: reading, left: context.left ?? "",
                                      right: context.right ?? "", corrections: personal.corrections, profile: personal.profile)
        conversion = .running(Task { [weak self, generation] in
            do {
                try Task.checkCancellation()
                var request = input
                let words = try await converter.primary(request.reading)
                guard self?.generation == generation, !Task.isCancelled else { return }
                let limit = OnDeviceConverter.dictionaryCandidateLimit + 1
                let primary = words.count <= limit ? words : Array(words.prefix(limit))
                self?.show(primary)
                try Task.checkCancellation()
                request.primary = primary
                let result = try await converter.refine(request)
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                self.conversion = .idle
                self.show(result.candidates(from: primary), inference: result)
            } catch {
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                self.conversion = .idle
                self.conversionFailed = true
                self.onChange?()
            }
        })
    }

    private func show(_ candidates: [String], inference: Inference? = nil) {
        if pressedCandidate != nil, let inference {
            pendingResult = (candidates, inference)
            return
        }
        var choices = personal.includingDictionary(candidates, for: reading)
        choices.removeAll(where: \.isEmpty)
        if let index = choices.firstIndex(where: { !Self.containsEmoji($0) }) {
            if index != 0 {
                let preferred = choices.remove(at: index)
                choices.insert(preferred, at: 0)
            }
        } else {
            choices.insert(reading, at: 0)
        }
        self.candidates = choices
        self.inference = inference
        document.mark(choices[0])
        onChange?()
    }

    private static func containsEmoji(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            // 数字、#、* は単独なら文字、囲みキーの一部なら絵文字。
            scalar.value == 0x20E3 || scalar.value == 0xFE0F || (!scalar.isASCII && scalar.properties.isEmoji)
        }
    }

    func waitForConversion() async {
        if case let .running(task) = conversion { await task.value }
    }
}
