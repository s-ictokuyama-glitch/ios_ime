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

@MainActor
final class KeyboardSession {
    enum Key {
        case flick(FlickKey, FlickDirection?)
        case modify(FlickDirection?)
        case literal(String), layout(KeyboardLayout)
        case convert, select(String)
        case delete, space, commit, newline
    }

    private final class Commit {
        let reading: String
        let cursor: Int
        let text: String
        let context: DocumentContext
        let priorMove: CursorMove?
        let recordID: Int?
        let restoreGeneration: Int
        var confirmed: DocumentContext?

        init(reading: String, cursor: Int, text: String, context: DocumentContext,
             priorMove: CursorMove?, recordID: Int?, restoreGeneration: Int) {
            self.reading = reading
            self.cursor = cursor
            self.text = text
            self.context = context
            self.priorMove = priorMove
            self.recordID = recordID
            self.restoreGeneration = restoreGeneration
        }

        func matches(_ current: DocumentContext) -> Bool {
            if let confirmed { return current == confirmed }
            guard priorMove?.inTransit(current) != true, current.documentIdentifier == context.documentIdentifier,
                  current.selection?.isEmpty != false,
                  current.right == context.right, let left = current.left,
                  left != context.left, left.hasSuffix(text) else { return false }
            let prefix = left.dropLast(text.count)
            let previous = context.left ?? ""
            return previous.hasSuffix(prefix) && (!prefix.isEmpty || left.count >= previous.count)
        }
    }

    private enum ConversionWork {
        case idle, restored, waiting, waitingForCursor
        case running(Task<Void, Never>)

        var active: Bool {
            switch self {
            case .idle, .restored: return false
            case .waiting, .waitingForCursor, .running: return true
            }
        }
    }

    private let document: any KeyboardDocument
    private let converter: (any KeyboardConverter)?
    private let timer: (any ConversionTimer)?
    private var inputRevision = 0
    private var change: (revision: Int, context: DocumentContext)?
    private var context: DocumentContext?
    private var pendingMove: CursorMove?
    private var lastCommit: Commit?
    private(set) var layout: KeyboardLayout = .kana
    private(set) var isTrackingCursor = false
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
            guard let self else { return }
            switch self.conversion {
            case .waiting: break
            case .waitingForCursor: self.pendingMove?.timedOut = true
            default: return
            }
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

    private var undoableCommit: Commit? {
        guard let lastCommit, lastCommit.restoreGeneration == store.restoreGeneration else { return nil }
        let current = document.context
        guard lastCommit.matches(current) else { return nil }
        if lastCommit.confirmed == nil { lastCommit.confirmed = current }
        return lastCommit
    }

    var canUndo: Bool { undoableCommit != nil }

    func setAlphabetLayout(_ style: AlphabetLayout) {
        guard (personal.alphabetLayout ?? .qwerty) != style else { return }
        lastCommit = nil
        store.update { $0.alphabetLayout = style }
    }

    func beginTrackpad() {
        guard !isTrackingCursor else { return }
        pendingMove = nil
        change = nil
        lastCommit = nil
        commit()
        isTrackingCursor = true
    }

    private var trackpadPosition: DocumentContext {
        let observed = document.context
        guard let pendingMove else { return observed }
        guard let current = pendingMove.resolve(observed, marking: "") else { return pendingMove.target }
        self.pendingMove = nil
        return current
    }

    private func moveCursor(from start: DocumentContext, by offset: Int) {
        let move = start.moving(by: offset)
        if let pendingMove {
            pendingMove.advance(to: move.context)
        } else {
            pendingMove = CursorMove(origin: start, target: move.context)
        }
        document.moveCursor(byUTF16Offset: move.utf16Offset)
    }

    func moveCursor(by offset: Int) {
        guard isTrackingCursor, offset != 0 else { return }
        moveCursor(from: trackpadPosition, by: offset)
    }

    func moveCursorByLine(down: Bool) {
        guard isTrackingCursor else { return }
        let start = trackpadPosition
        moveCursor(from: start, by: start.lineOffset(down: down))
    }

    func endTrackpad() {
        guard isTrackingCursor else { return }
        change = nil
        isTrackingCursor = false
        readMovedContext()
    }

    @discardableResult
    private func readMovedContext() -> Bool {
        guard let pendingMove else { return true }
        let marked = selectedCandidate ?? candidates.first ?? reading
        guard let current = pendingMove.resolve(document.context, marking: marked) else { return false }
        self.pendingMove = nil
        if !reading.isEmpty { context = current }
        return true
    }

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
        case .idle, .restored, .waitingForCursor: break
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
        lastCommit = nil
        let interrupted = conversion.active || pendingResult != nil
        if interrupted || pressedCandidate != nil { cancelConversion() }
        let previous = generation
        do {
            try await store.restore(bytes)
        } catch {
            if interrupted, previous == generation { revertToReading() }
            throw error
        }
        lastCommit = nil
        revertToReading()
    }

    func detach() {
        onChange = nil
        timer?.onFire = nil
        isTrackingCursor = false
        reset()
    }

    deinit {
        if case let .running(task) = conversion { task.cancel() }
    }

    func documentWillChange() {
        change = (inputRevision, document.context)
    }

    func documentDidChange() {
        let beforeChange = change?.revision == inputRevision ? change?.context : nil
        change = nil
        if isTrackingCursor { return }
        if let pendingMove {
            let current = document.context
            guard current.documentIdentifier == pendingMove.target.documentIdentifier,
                  current.selection?.isEmpty != false else { reset(); return }
            if readMovedContext() {
                switch conversion {
                case .waitingForCursor, .running: convert()
                case .idle where pendingMove.timedOut && selectedCandidate == nil && pressedCandidate == nil:
                    convert()
                default: break
                }
            } else if pendingMove.timedOut, !pendingMove.inTransit(current),
                      let beforeChange, beforeChange != current {
                reset()
            }
            return
        }
        if let lastCommit, lastCommit.confirmed == nil {
            if lastCommit.priorMove?.inTransit(document.context) == true { return }
            if lastCommit.context == beforeChange || lastCommit.priorMove != nil, canUndo { return }
        }
        if let beforeChange, beforeChange != document.context {
            reset()
        } else if let lastCommit, !canUndo, lastCommit.context != document.context {
            self.lastCommit = nil
        }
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
        guard !isTrackingCursor else { return }
        inputRevision &+= 1
        switch key {
        case let .flick(key, direction):
            guard let text = key.text(for: direction) else { return }
            if key.isPunctuation {
                commit(punctuation: text, undoable: true)
                return
            }
            if reading.isEmpty {
                lastCommit = nil
                context = document.context
            }
            reading += text
            readingCursor += text.utf16.count
            updateReading(immediate: key.hasClosingBracket && direction == .right)
        case let .modify(direction):
            modify(direction)
        case let .literal(text):
            commit()
            document.insert(text)
        case let .layout(layout):
            commit()
            self.layout = layout
        case .convert:
            convert()
        case let .select(candidate):
            guard candidates.contains(candidate) else { return }
            cancelConversion()
            selectedCandidate = candidate
            document.mark(candidate)
        case .delete:
            if reading.isEmpty {
                lastCommit = nil
                document.deleteBackward()
            } else {
                readingCursor -= reading.removeLast().utf16.count
                updateReading()
            }
        case .commit:
            commit(undoable: true)
        case .space:
            commit()
            document.insert(" ")
        case .newline:
            commit()
            document.insert("\n")
        }
    }

    private func modify(_ direction: FlickDirection?) {
        guard let last = reading.last else {
            defer { lastCommit = nil }
            if direction == nil, let commit = undoableCommit { undo(commit) }
            return
        }
        guard let replacement = KanaModifier.replacement(for: last, direction: direction),
              replacement != last else { return }
        reading.removeLast()
        reading.append(replacement)
        readingCursor += replacement.utf16.count - last.utf16.count
        updateReading()
    }

    private func undo(_ commit: Commit) {
        for _ in commit.text { document.deleteBackward() }
        if let id = commit.recordID { store.undoRecord(id) }
        context = commit.context
        reading = commit.reading
        readingCursor = commit.cursor
        conversion = .restored
        document.mark(reading, cursor: readingCursor)
    }

    private func commit(punctuation: String? = nil, undoable: Bool = false) {
        guard !reading.isEmpty else {
            lastCommit = nil
            if let punctuation { document.insert(punctuation) }
            return
        }
        let surface = selectedCandidate ?? candidates.first ?? reading
        let text = punctuation.map { surface + $0 } ?? surface
        let record = candidates.first.map {
            store.record(reading: reading, surface: surface, corrected: surface != $0)
        }
        let original = reading
        let cursor = readingCursor
        let previous = pendingMove?.target ?? context
        let priorMove = pendingMove
        reset()
        if punctuation != nil { document.mark(text) }
        document.commit()
        if undoable, let previous {
            lastCommit = Commit(reading: original, cursor: cursor, text: text, context: previous, priorMove: priorMove,
                                recordID: record, restoreGeneration: store.restoreGeneration)
        }
    }

    private func reset() {
        clearCandidates()
        pendingMove = nil
        lastCommit = nil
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
        case .idle, .restored: break
        case .waiting, .waitingForCursor: timer?.cancel()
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
        if case .restored = conversion { return }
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
        guard conversionEnabled, let converter, !reading.isEmpty else { return }
        if !readMovedContext(), let pendingMove {
            guard pendingMove.timedOut else {
                cancelConversion()
                conversion = .waitingForCursor
                timer?.arm(milliseconds: 50)
                return
            }
            context = DocumentContext(left: nil, selection: nil, right: nil,
                                      documentIdentifier: pendingMove.target.documentIdentifier)
        }
        guard let context else { return }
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
