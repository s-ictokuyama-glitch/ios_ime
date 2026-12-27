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
        case delete, space, commit, newline
    }

    private let document: any KeyboardDocument
    private var beforeChange: DocumentContext?
    private(set) var reading = ""

    init(document: any KeyboardDocument) {
        self.document = document
    }

    func documentWillChange() {
        beforeChange = document.context
    }

    func documentDidChange() {
        if let beforeChange, beforeChange != document.context {
            reading = ""
        }
        beforeChange = nil
    }

    func press(_ key: Key) {
        beforeChange = nil
        switch key {
        case let .flick(key, direction):
            guard let text = key.text(for: direction) else { return }
            reading += text
            document.mark(reading)
        case .delete:
            if reading.isEmpty {
                document.deleteBackward()
            } else {
                reading.removeLast()
                document.mark(reading)
                if reading.isEmpty { document.commit() }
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
        reading = ""
        document.commit()
    }
}
