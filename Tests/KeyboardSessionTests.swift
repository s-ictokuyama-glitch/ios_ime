import KanaKanjiConverterModule
import Testing
@testable import AzooKeyCore

private actor Converter: KeyboardConverter {
    enum Failure: Error { case unavailable }

    private(set) var requests: [ConversionRequest] = []
    private var interrupt: (@MainActor @Sendable () -> Void)?
    private let unavailable: Bool

    init(unavailable: Bool = false) {
        self.unavailable = unavailable
    }

    func duringNextRefinement(_ action: @escaping @MainActor @Sendable () -> Void) {
        interrupt = action
    }

    func primary(_ reading: String) -> [String] {
        ["加奈", "仮名", "香奈", reading]
    }

    func refine(_ request: ConversionRequest) async throws -> Inference {
        requests.append(request)
        if unavailable { throw Failure.unavailable }
        if let action = interrupt {
            interrupt = nil
            await action()
            #expect(Task.isCancelled)
        }
        return Inference(text: "仮名", promptTokens: 5, generatedTokens: 2,
                         forward: .zero, prefill: .zero, cachedBytes: 0)
    }
}

@MainActor
private final class Document: KeyboardDocument {
    var left = "左"
    var marked = ""
    var right = "右"
    var text: String { left + marked + right }
    var context: DocumentContext { .init(left: left, selection: nil, right: right) }

    func mark(_ text: String) {
        marked = text
    }

    func commit() {
        left += marked
        marked = ""
    }

    func insert(_ text: String) {
        marked = ""
        left += text
    }

    func deleteBackward() {
        if !left.isEmpty { left.removeLast() }
    }
}

@MainActor
struct KeyboardSessionTests {
    private let ka = FlickKey.japanese[0][1]
    private let na = FlickKey.japanese[1][1]
    private let wa = FlickKey.japanese[3][0]

    @Test func repeatedTapsStayMarkedUntilCommit() {
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.press(.flick(ka, nil))
        session.press(.flick(wa, .top))
        #expect(document.marked == "かかん")
        #expect(document.left == "左")

        session.press(.commit)
        #expect(document.marked.isEmpty)
        #expect(document.left == "左かかん")
        session.press(.flick(na, nil))
        #expect(document.marked == "な")
        #expect(document.text == "左かかんな右")
    }

    @Test func flicksSelectKanaWithoutInsertingAnUnassignedDirection() {
        let document = Document()
        let session = KeyboardSession(document: document)
        for direction in [FlickDirection.left, .top, .right, .bottom] {
            session.press(.flick(ka, direction))
        }
        session.press(.flick(wa, .bottom))
        #expect(document.marked == "きくけこ")
        #expect(document.text == "左きくけこ右")
    }

    @Test func deleteConsumesMarkedTextBeforeTheLeftContext() {
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.press(.flick(na, nil))
        session.press(.delete)
        #expect(document.marked == "か")
        session.press(.delete)
        #expect(document.marked.isEmpty)
        #expect(document.text == "左右")
        session.press(.delete)
        #expect(document.text == "右")
    }

    @Test func externalCursorMoveDoesNotRepeatTheReading() {
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.documentWillChange()
        document.commit()
        document.right = document.text
        document.left = ""
        session.documentDidChange()
        session.press(.flick(na, nil))
        #expect(document.marked == "な")
        #expect(document.text == "な左か右")
    }

    @Test func unchangedDocumentKeepsTheReading() {
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.documentWillChange()
        session.documentDidChange()
        session.press(.flick(na, nil))
        #expect(document.marked == "かな")
    }

    @Test func separatorsCommitTheReadingOnceAtTheCursor() {
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.press(.space)
        #expect(document.left == "左か ")
        session.press(.flick(na, nil))
        session.press(.newline)
        session.press(.commit)
        #expect(document.marked.isEmpty)
        #expect(document.text == "左か な\n右")
    }

    private func convertKana(_ session: KeyboardSession) async {
        session.press(.flick(ka, nil))
        session.press(.flick(na, nil))
        session.press(.convert)
        await session.waitForConversion()
    }

    @Test func stagesUseContextBeforeTheFirstStroke() async throws {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        var marks = [String]()
        session.onChange = { marks.append(document.marked) }
        session.press(.flick(ka, nil))
        document.left = "左か"
        document.right = "変更後"
        session.press(.flick(na, nil))
        #expect(session.candidates.isEmpty)
        #expect(await converter.requests.isEmpty)
        session.press(.convert)
        await session.waitForConversion()
        let requests = await converter.requests
        let request = try #require(requests.first)
        #expect(request.reading == "かな")
        #expect(request.left == "左")
        #expect(request.right == "右")
        #expect(marks == ["加奈", "仮名"])
        #expect(session.candidates == ["仮名", "加奈", "香奈", "かな"])
        #expect(session.inference?.generatedTokens == 2)
    }

    @Test func correctionsTrackOnlyTheLastFourCommittedAlternatives() async throws {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        await convertKana(session)
        session.press(.select("加奈"))
        session.press(.select("仮名"))
        session.press(.commit)
        await convertKana(session)
        session.press(.select("香奈"))
        session.press(.delete)
        session.press(.delete)
        let choices = ["香奈", "加奈", "香奈", "かな", "加奈"]
        for choice in choices {
            await convertKana(session)
            session.press(.select(choice))
            session.press(.commit)
        }
        await convertKana(session)
        let requests = await converter.requests
        try #require(requests.count == 8)
        #expect(requests[2].corrections.isEmpty)
        #expect(requests.last?.corrections == choices.suffix(4).map { Correction(reading: "かな", surface: $0) })
        #expect(document.left == "左仮名" + choices.joined())
        #expect(document.marked == "仮名")
    }

    @Test func selectingDuringRefinementStopsTheLateResult() async {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        await converter.duringNextRefinement { session.press(.select("香奈")) }
        await convertKana(session)
        #expect(document.marked == "香奈")
        #expect(session.inference == nil)
        session.press(.commit)
        await convertKana(session)
        let request = await converter.requests.last
        #expect(request?.corrections == [Correction(reading: "かな", surface: "香奈")])
        #expect(document.text == "左香奈仮名右")
    }

    @Test func replacingWithTheSameReadingRejectsTheOldInference() async {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        await converter.duringNextRefinement {
            session.press(.delete)
            session.press(.flick(na, nil))
        }
        await convertKana(session)
        #expect(document.marked == "かな")
        #expect(session.candidates.isEmpty)
        #expect(session.inference == nil)
    }

    @Test func movedCursorRejectsOutstandingConversion() async {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        await converter.duringNextRefinement {
            session.documentWillChange()
            document.commit()
            session.documentDidChange()
        }
        await convertKana(session)
        #expect(session.reading.isEmpty)
        #expect(document.text == "左加奈右")
        #expect(document.marked.isEmpty)
    }

    @Test func failedRefinementKeepsDictionaryChoices() async {
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter(unavailable: true))
        await convertKana(session)
        #expect(session.conversionFailed)
        #expect(document.marked == "加奈")
        session.press(.select("香奈"))
        session.press(.commit)
        #expect(document.text == "左香奈右")
        #expect(!session.conversionFailed)
    }
}
