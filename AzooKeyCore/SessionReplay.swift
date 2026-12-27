#if os(Linux)
import KanaKanjiConverterModule

@MainActor
private final class ReplayDocument: KeyboardDocument {
    let context: DocumentContext
    var marked = ""
    var committed = ""

    init(_ input: ConversionRequest) {
        context = DocumentContext(left: input.left, selection: nil, right: input.right)
    }

    func mark(_ text: String) { marked = text }
    func commit() {
        committed.append(marked)
        marked = ""
    }
    func insert(_ text: String) { committed.append(text) }
    func deleteBackward() { if !committed.isEmpty { committed.removeLast() } }
}

@MainActor
package struct SessionReplay {
    enum Failure: Error { case unsupportedInput, missingMark, incompleteConversion, missingCommit }

    package let strokes: [Duration]
    package let primary: String
    package let candidates: [String]
    package let result: Inference
    package let first: Duration
    package let display: Duration
    package let commit: Duration

    private static let keys: [Character: KeyboardSession.Key] = {
        var keys = [Character: KeyboardSession.Key]()
        for row in FlickKey.japanese {
            for key in row {
                keys[Character(key.center)] = .flick(key, nil)
                for (direction, text) in key.variations {
                    keys[Character(text)] = .flick(key, direction)
                }
            }
        }
        return keys
    }()

    package init(_ input: ConversionRequest, using converter: OnDeviceConverter) async throws {
        let document = ReplayDocument(input)
        let session = KeyboardSession(document: document, converter: converter)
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
            if session.inference == nil {
                first = clock.now
                primary = top
            } else {
                display = clock.now
            }
        }
        for key in keys {
            last = clock.now
            session.press(key)
            strokeTimes.append(last.duration(to: clock.now))
            guard !document.marked.isEmpty else { throw Failure.missingMark }
        }
        guard document.marked == input.reading else { throw Failure.missingMark }
        session.press(.convert)
        await session.waitForConversion()
        guard let first, let primary, let display, let result = session.inference,
              !session.conversionFailed, document.marked == result.text else { throw Failure.incompleteConversion }
        candidates = session.candidates
        session.press(.commit)
        commit = last.duration(to: clock.now)
        guard document.marked.isEmpty, document.committed == result.text else { throw Failure.missingCommit }
        self.first = last.duration(to: first)
        self.display = last.duration(to: display)
        self.primary = primary
        self.result = result
        strokes = strokeTimes
    }
}
#endif
