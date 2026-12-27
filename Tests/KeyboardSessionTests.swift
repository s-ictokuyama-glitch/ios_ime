import Testing
@testable import AzooKeyCore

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
}
