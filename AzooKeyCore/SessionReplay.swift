#if os(Linux)
import Foundation
import KanaKanjiConverterModule

@MainActor
private final class ReplayDocument: KeyboardDocument {
    private var initial: DocumentContext
    var context: DocumentContext {
        guard !committed.isEmpty else { return initial }
        return DocumentContext(left: (initial.left ?? "") + committed, selection: nil, right: initial.right,
                               documentIdentifier: initial.documentIdentifier)
    }
    var marked = ""
    var committed = ""

    init(_ input: ConversionRequest) {
        initial = DocumentContext(left: input.left, selection: nil, right: input.right, documentIdentifier: UUID())
    }

    func moveCursor(byUTF16Offset offset: Int) {
        let text = ((context.left ?? "") + (context.right ?? "")) as NSString
        let cursor = min(text.length, max(0, (context.left?.utf16.count ?? 0) + offset))
        initial = DocumentContext(left: text.substring(to: cursor), selection: nil, right: text.substring(from: cursor),
                                  documentIdentifier: initial.documentIdentifier)
        committed = ""
    }

    func mark(_ text: String, cursor: Int) { marked = text }
    func commit() {
        committed.append(marked)
        marked = ""
    }
    func insert(_ text: String) { committed.append(text) }
    func deleteBackward() { if !committed.isEmpty { committed.removeLast() } }
}

@MainActor
package struct SessionReplay {
    enum Failure: Error { case unsupportedInput, missingMark, incompleteConversion, missingCommit, missingStatistics }

    private static let store = PersonalStore()
    private static let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    package static func start() async throws {
        try await store.open(shared: nil, local: FileStorage(directory: directory))
    }

    package static func finish(count: Int) async throws {
        try await store.flush()
        let directory = directory
        let saved = try await Task.detached {
            defer { try? FileManager.default.removeItem(at: directory) }
            guard let bytes = try FileStorage(directory: directory).read() else { throw Failure.missingStatistics }
            return try JSONDecoder().decode(PersonalData.self, from: bytes)
        }.value
        guard saved == store.data, saved.conversionCount == count else {
            throw Failure.missingStatistics
        }
    }

    package let strokes: [Duration]
    package let primary: String
    package let candidates: [String]
    package let result: Inference
    package let highlightedReading: String?
    package let first: Duration
    package let display: Duration
    package let commit: Duration

    private static let keys: [Character: KeyboardSession.Key] = {
        var keys = [Character: KeyboardSession.Key]()
        for row in FlickKey.japanese {
            for key in row {
                keys[Character(key.center)] = .flick(key, nil)
                for direction in FlickDirection.allCases {
                    guard let text = key.text(for: direction) else { continue }
                    keys[Character(text)] = .flick(key, direction)
                }
            }
        }
        return keys
    }()

    package init(_ input: ConversionRequest, using converter: OnDeviceConverter, live: Bool) async throws {
        let document = ReplayDocument(input)
        let session = KeyboardSession(document: document, converter: converter, store: Self.store)
        let keys = input.reading.compactMap { Self.keys[$0] }
        guard !keys.isEmpty, keys.count == input.reading.count, input.corrections.isEmpty,
              input.profile == PersonalProfile() else { throw Failure.unsupportedInput }
        let clock = ContinuousClock()
        var strokeTimes = [Duration]()
        strokeTimes.reserveCapacity(keys.count)
        var last = clock.now
        var first: ContinuousClock.Instant?
        var primary: String?
        var display: ContinuousClock.Instant?
        session.onChange = { [weak session] in
            guard let session, let top = session.candidates.first, document.marked == top else { return }
            if session.stage == .refining {
                first = clock.now
                primary = top
            } else if session.stage == .refined {
                display = clock.now
            }
        }
        for key in keys {
            last = clock.now
            session.press(key)
            strokeTimes.append(last.duration(to: clock.now))
            guard !document.marked.isEmpty, session.stage == .input else { throw Failure.missingMark }
        }
        guard document.marked == input.reading else { throw Failure.missingMark }
        if live {
            let (events, signal) = AsyncStream<ConversionStage>.makeStream()
            let record = session.onChange
            session.onChange = { [weak session] in
                record?()
                if let session { signal.yield(session.stage) }
            }
            let timeout = Task {
                try? await Task.sleep(for: .seconds(10))
                signal.finish()
            }
            for await stage in events where stage != .refining { break }
            timeout.cancel()
        } else {
            session.press(.convert)
        }
        await session.waitForConversion()
        guard let first, let primary, let display, let result = session.inference,
              !session.conversionFailed, let top = session.candidates.first, document.marked == top,
              session.reading == input.reading, session.readingCorrection?.reading == result.correction?.reading
        else { throw Failure.incompleteConversion }
        candidates = session.candidates
        highlightedReading = session.readingHighlight?.text
        session.press(.commit)
        commit = last.duration(to: clock.now)
        guard document.marked.isEmpty, document.committed == top else { throw Failure.missingCommit }
        self.first = last.duration(to: first)
        self.display = last.duration(to: display)
        self.primary = primary
        self.result = result
        strokes = strokeTimes
    }
}
#endif
