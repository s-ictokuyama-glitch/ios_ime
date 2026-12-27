import Foundation
import KanaKanjiConverterModule

protocol KeyboardConverter: Actor {
    func primary(_ reading: String) async throws -> [String]
    func refine(_ request: ConversionRequest) async throws -> Inference
}

extension OnDeviceConverter: KeyboardConverter {}

struct DocumentContext: Equatable {
    let left: String?
    let selection: String?
    let right: String?
}

@MainActor
protocol KeyboardDocument {
    var context: DocumentContext { get }
    func mark(_ text: String)
    func commit()
    func insert(_ text: String)
    func deleteBackward()
}

@MainActor
final class KeyboardSession {
    enum Key {
        case flick(FlickKey, FlickDirection?)
        case convert, select(String)
        case delete, space, commit, newline
    }

    private let document: any KeyboardDocument
    private let converter: (any KeyboardConverter)?
    private var beforeChange: DocumentContext?
    private var context: DocumentContext?
    private let store: PersonalStore
    private var conversion: Task<Void, Never>?
    private var generation = 0
    private(set) var reading = ""
    private(set) var candidates: [String] = []
    private(set) var selectedCandidate: String?
    private(set) var inference: Inference?
    private(set) var conversionFailed = false
    var onChange: (() -> Void)?

    init(document: any KeyboardDocument, converter: (any KeyboardConverter)? = nil, store: PersonalStore = .init()) {
        self.document = document
        self.converter = converter
        self.store = store
    }

    var personal: PersonalData { store.data }
    var location: StorageLocation? { store.location }
    var storageState: StorageState { store.state }
    var saveFailed: Bool { store.saveFailed }

    func openStorage(shared: (any StorageContainer)?, local: any StorageContainer) async throws {
        try await store.open(shared: shared, local: local)
    }

    func useModel(_ model: KeyboardModel) {
        guard model != personal.model else { return }
        revertToReading()
        store.update { $0.model = model }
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
        try await store.restore(bytes)
        revertToReading()
    }

    func detach() {
        onChange = nil
        reset()
    }

    deinit {
        conversion?.cancel()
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

    func press(_ key: Key) {
        beforeChange = nil
        switch key {
        case let .flick(key, direction):
            guard let text = key.text(for: direction) else { return }
            if reading.isEmpty { context = document.context }
            clearCandidates()
            reading += text
            document.mark(reading)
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
                clearCandidates()
                reading.removeLast()
                document.mark(reading)
                if reading.isEmpty {
                    context = nil
                    document.commit()
                }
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

    private func commit() {
        guard !reading.isEmpty else { return }
        if let first = candidates.first {
            let surface = selectedCandidate ?? first
            store.update { [reading] in $0.record(reading: reading, surface: surface, corrected: surface != first) }
        }
        reset()
        document.commit()
    }

    private func reset() {
        clearCandidates()
        reading = ""
        context = nil
    }

    private func cancelConversion() {
        generation &+= 1
        conversion?.cancel()
        conversion = nil
    }

    private func clearCandidates() {
        cancelConversion()
        candidates = []
        selectedCandidate = nil
        inference = nil
        conversionFailed = false
    }

    func revertToReading() {
        clearCandidates()
        if !reading.isEmpty { document.mark(reading) }
    }

    private func convert() {
        guard let converter, let context, !reading.isEmpty else { return }
        revertToReading()
        let input = ConversionRequest(reading: reading, left: context.left ?? "",
                                      right: context.right ?? "", corrections: personal.corrections, profile: personal.profile)
        conversion = Task { [weak self, generation] in
            do {
                try Task.checkCancellation()
                var request = input
                let primary = try await converter.primary(request.reading)
                guard self?.generation == generation, !Task.isCancelled else { return }
                self?.show(primary)
                try Task.checkCancellation()
                request.primary = primary
                let result = try await converter.refine(request)
                guard self?.generation == generation, !Task.isCancelled else { return }
                self?.show(result.candidates(from: primary), inference: result)
            } catch {
                guard self?.generation == generation, !Task.isCancelled else { return }
                self?.conversionFailed = true
                self?.onChange?()
            }
        }
    }

    private func show(_ candidates: [String], inference: Inference? = nil) {
        self.candidates = personal.includingDictionary(candidates, for: reading)
        self.inference = inference
        if let first = self.candidates.first { document.mark(first) }
        onChange?()
    }

    func waitForConversion() async {
        await conversion?.value
    }
}
