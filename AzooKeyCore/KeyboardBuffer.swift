import Foundation
import KanaKanjiConverterModule

@MainActor
final class KeyboardBuffer: KeyboardDocument {
    private(set) var context: DocumentContext
    private(set) var marked = ""

    init(left: String, right: String = "") {
        context = DocumentContext(left: left, selection: nil, right: right, documentIdentifier: UUID())
    }

    var contextMayIncludeMark: Bool { false }

    func prepareToReplaceMark() { marked = "" }

    func mark(_ text: String, cursor: Int) { marked = text }

    func commit() { insert(marked) }

    func insert(_ text: String) {
        context = context.inserting(text)
        marked = ""
    }

    func deleteBackward() { context = context.deletingBackward }

    func moveCursor(byUTF16Offset offset: Int) {
        let left = context.left ?? ""
        let text = left + (context.right ?? "")
        let cursor = min(text.utf16.count, max(0, left.utf16.count + offset))
        let index = String.Index(utf16Offset: cursor, in: text)
        guard index == text.endIndex || text.indices.contains(index) else { return }
        context = DocumentContext(left: String(text[..<index]), selection: nil, right: String(text[index...]),
                                  documentIdentifier: context.documentIdentifier)
    }
}

enum ProfileField: String, CaseIterable {
    case domain = "分野"
    case topic = "話題"
    case style = "文体"
    case preference = "表記の好み"

    var path: WritableKeyPath<PersonalProfile, String> {
        switch self {
        case .domain: \.profile
        case .topic: \.topic
        case .style: \.style
        case .preference: \.preference
        }
    }
}

@MainActor
final class ProfileEditor {
    let field: ProfileField
    let keyboard: KeyboardSession
    private let buffer: KeyboardBuffer

    init(field: ProfileField, settings: PersonalData, converter: (any KeyboardConverter)?) {
        self.field = field
        buffer = KeyboardBuffer(left: settings.profile[keyPath: field.path])
        keyboard = KeyboardSession(document: buffer, converter: converter)
        keyboard.setAlphabetLayout(settings.alphabetLayout ?? .qwerty)
        keyboard.setDelay(milliseconds: settings.delayMilliseconds)
    }

    private var beforeCursor: String { (buffer.context.left ?? "") + buffer.marked }
    private var afterCursor: String { buffer.context.right ?? "" }

    func text() -> String { beforeCursor + afterCursor }

    var display: (text: String, range: NSRange, spoken: String) {
        let left = beforeCursor
        let right = afterCursor
        return (left + "│" + right, NSRange(location: left.utf16.count, length: 1), left + "、入力位置、" + right)
    }

    func save(to session: KeyboardSession) throws {
        var next = session.personal.profile
        next[keyPath: field.path] = text()
        try session.setProfile(next)
    }
}
