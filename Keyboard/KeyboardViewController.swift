import UIKit

@MainActor
private struct InputDocument: KeyboardDocument {
    unowned let owner: UIInputViewController

    var context: DocumentContext {
        let proxy = owner.textDocumentProxy
        return DocumentContext(left: proxy.documentContextBeforeInput, selection: proxy.selectedText,
                               right: proxy.documentContextAfterInput)
    }

    func mark(_ text: String) {
        let cursor = NSRange(location: text.utf16.count, length: 0)
        owner.textDocumentProxy.setMarkedText(text, selectedRange: cursor)
    }

    func commit() {
        owner.textDocumentProxy.unmarkText()
    }

    func insert(_ text: String) {
        owner.textDocumentProxy.insertText(text)
    }

    func deleteBackward() {
        owner.textDocumentProxy.deleteBackward()
    }
}

@MainActor
final class KeyboardViewController: UIInputViewController {
    private let reading = UILabel()
    private let commitButton = UIButton(type: .system)
    private var documentID: UUID?
    private var session: KeyboardSession?
    private var sendingKey = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        reading.font = .systemFont(ofSize: 17)
        reading.lineBreakMode = .byTruncatingHead
        reading.accessibilityLabel = "未確定文字列"

        let globe = UIButton(type: .system)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.accessibilityLabel = "キーボードを切り替え"
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)

        let actions = [
            button("削除", key: .delete),
            button("空白", key: .space),
            button("確定", key: .commit, control: commitButton),
            button("改行", key: .newline)
        ]
        let rows = UIStackView()
        rows.axis = .vertical
        rows.spacing = 6
        rows.distribution = .fillEqually
        for (keys, action) in zip(FlickKey.japanese, actions) {
            let row = UIStackView()
            row.spacing = 6
            row.distribution = .fillEqually
            if keys.count == 2 { row.addArrangedSubview(globe) }
            for key in keys {
                let control = FlickButton(key: key) { [weak self] direction in
                    self?.press(.flick(key, direction))
                }
                row.addArrangedSubview(control)
            }
            row.addArrangedSubview(action)
            rows.addArrangedSubview(row)
        }

        let keyboard = UIStackView(arrangedSubviews: [reading, rows])
        keyboard.axis = .vertical
        keyboard.spacing = 4
        keyboard.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboard)
        let guide = view.safeAreaLayoutGuide
        let height = view.heightAnchor.constraint(equalToConstant: 248)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            reading.heightAnchor.constraint(equalToConstant: 24),
            keyboard.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            keyboard.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 6),
            keyboard.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -6),
            keyboard.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -6)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateDocument()
    }

    override func textWillChange(_ textInput: (any UITextInput)?) {
        super.textWillChange(textInput)
        if !sendingKey { session?.documentWillChange() }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        documentDidChange()
    }

    override func selectionWillChange(_ textInput: (any UITextInput)?) {
        super.selectionWillChange(textInput)
        if !sendingKey { session?.documentWillChange() }
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        super.selectionDidChange(textInput)
        documentDidChange()
    }

    private func documentDidChange() {
        guard !sendingKey else { return }
        updateDocument()
        session?.documentDidChange()
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        if documentID == textDocumentProxy.documentIdentifier {
            session?.press(.commit)
        }
        session = nil
        documentID = nil
        super.viewWillDisappear(animated)
    }

    private func updateDocument() {
        let id = textDocumentProxy.documentIdentifier
        guard documentID != id else { return }
        documentID = id
        session = KeyboardSession(document: InputDocument(owner: self))
        refresh()
    }

    private func press(_ key: KeyboardSession.Key) {
        updateDocument()
        sendingKey = true
        session?.press(key)
        sendingKey = false
        refresh()
    }

    private func refresh() {
        let text = session?.reading ?? ""
        reading.text = text
        reading.accessibilityValue = text
        commitButton.isEnabled = !text.isEmpty
        commitButton.backgroundColor = text.isEmpty ? .systemFill : .systemBlue
    }

    private func button(_ title: String, key: KeyboardSession.Key, control: UIButton = UIButton(type: .system)) -> UIButton {
        control.setTitle(title, for: .normal)
        control.setTitleColor(control === commitButton ? .white : .label, for: .normal)
        control.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        control.backgroundColor = .systemFill
        control.layer.cornerRadius = 7
        control.addAction(UIAction { [weak self] _ in self?.press(key) }, for: .touchUpInside)
        return control
    }
}
