import KanaKanjiConverterModule
import UIKit

@MainActor
private struct InputDocument: KeyboardDocument {
    unowned let owner: KeyboardViewController

    var context: DocumentContext {
        let proxy = owner.textDocumentProxy
        return DocumentContext(left: proxy.documentContextBeforeInput, selection: proxy.selectedText,
                               right: proxy.documentContextAfterInput)
    }

    func mark(_ text: String) {
        let cursor = NSRange(location: text.utf16.count, length: 0)
        owner.mark(text, cursor: cursor)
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
    private static let storage = PersonalStore(waitForStorage: true)
    private static let startup = Task {
        let (shared, local) = await Task.detached {
            let manager = FileManager.default
            let base = "group.jp.personalime.MainApp"
            let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
            let identifiers = groups.filter { $0.hasPrefix(base + ".") } + [base]
            let shared = identifiers.lazy.compactMap { manager.containerURL(forSecurityApplicationGroupIdentifier: $0) }.first
            let local = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            return (shared.map { FileStorage(directory: $0.appendingPathComponent("PersonalIME")) },
                    FileStorage(directory: local.appendingPathComponent("PersonalIME")))
        }.value
        try await storage.open(shared: shared, local: local)
    }
    private static var model = KeyboardModel.standard
    private static let converter = OnDeviceConverter(
        dictionary: Bundle.main.bundleURL.appendingPathComponent("Dictionary", isDirectory: true),
        weight: KeyboardModel.standard.weight,
        associations: Bundle.main.bundleURL.appendingPathComponent("Associations.bin")
    )
    private let settings = KeyboardSettings(frame: .zero)
    private var storageReady = false
    private var modelChange: Task<Void, Never>?
    private let reading = UILabel()
    private let choices = UIScrollView()
    private let candidateRow = UIStackView()
    private let convertButton = UIButton(type: .system)
    private let commitButton = UIButton(type: .system)
    private var documentID: UUID?
    private var session: KeyboardSession?
    private var sendingKey = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        reading.font = .systemFont(ofSize: 17)
        reading.lineBreakMode = .byTruncatingHead
        reading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        reading.accessibilityLabel = "未確定文字列"

        choices.showsHorizontalScrollIndicator = false
        choices.isHidden = true
        candidateRow.spacing = 4
        candidateRow.translatesAutoresizingMaskIntoConstraints = false
        choices.addSubview(candidateRow)
        let content = choices.contentLayoutGuide
        NSLayoutConstraint.activate([
            candidateRow.topAnchor.constraint(equalTo: content.topAnchor),
            candidateRow.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            candidateRow.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            candidateRow.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            candidateRow.heightAnchor.constraint(equalTo: choices.frameLayoutGuide.heightAnchor)
        ])
        let gear = UIButton(type: .system)
        gear.setImage(UIImage(systemName: "gearshape"), for: .normal)
        gear.accessibilityLabel = "キーボード設定"
        gear.addAction(UIAction { [weak self] _ in
            guard let self, let session else { return }
            settings.show(session: session, fullAccess: hasFullAccess)
        }, for: .touchUpInside)
        settings.onSelect = { [weak self] model in self?.changeModel(model) }
        settings.onRestore = { [weak self] source in
            guard let self else { return }
            if session !== source { session?.revertToReading() }
            changeModel(source.personal.model)
        }
        let convert = button("変換", key: .convert, control: convertButton)
        let toolbar = UIStackView(arrangedSubviews: [reading, choices, convert, gear])
        toolbar.spacing = 6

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

        let keyboard = UIStackView(arrangedSubviews: [toolbar, rows])
        keyboard.axis = .vertical
        keyboard.spacing = 4
        keyboard.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboard)
        settings.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(settings)
        let guide = view.safeAreaLayoutGuide
        let height = view.heightAnchor.constraint(equalToConstant: 266)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            toolbar.heightAnchor.constraint(equalToConstant: 42),
            convert.widthAnchor.constraint(equalToConstant: 60),
            gear.widthAnchor.constraint(equalToConstant: 44),
            settings.topAnchor.constraint(equalTo: guide.topAnchor),
            settings.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            settings.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            settings.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            keyboard.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            keyboard.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 6),
            keyboard.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -6),
            keyboard.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -6)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateDocument()
        Task { [weak self] in
            let result = await Self.startup.result
            guard let self, let session else { return }
            storageReady = true
            switch result {
            case .success:
                changeModel(session.personal.model)
                settings.storageDidOpen(true)
            case .failure:
                let recovered = session.location != nil && !session.saveFailed
                if recovered { changeModel(session.personal.model) }
                settings.storageDidOpen(recovered)
            }
            refresh()
        }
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
        settings.hide()
        if documentID == textDocumentProxy.documentIdentifier {
            press(.commit)
        }
        Task { try? await Self.storage.flush() }
        session?.detach()
        session = nil
        documentID = nil
        super.viewWillDisappear(animated)
    }

    private func updateDocument() {
        let id = textDocumentProxy.documentIdentifier
        guard documentID != id else { return }
        documentID = id
        session?.detach()
        settings.hide()
        session = KeyboardSession(document: InputDocument(owner: self), converter: Self.converter, store: Self.storage)
        session?.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    fileprivate func mark(_ text: String, cursor: NSRange) {
        let previous = sendingKey
        sendingKey = true
        textDocumentProxy.setMarkedText(text, selectedRange: cursor)
        sendingKey = previous
    }

    private func changeModel(_ model: KeyboardModel) {
        session?.useModel(model)
        guard model != Self.model else { refresh(); return }
        Self.model = model
        session?.revertToReading()
        modelChange?.cancel()
        modelChange = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await Self.converter.useModel(at: model.weight)
            guard !Task.isCancelled else { return }
            self?.modelChange = nil
            self?.refresh()
        }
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
        reading.text = session?.conversionFailed == true ? "変換できません　" + text : text
        reading.accessibilityValue = text
        convertButton.isEnabled = !text.isEmpty && storageReady && modelChange == nil
        commitButton.isEnabled = !text.isEmpty
        commitButton.backgroundColor = text.isEmpty ? .systemFill : .systemBlue
        let candidates = session?.candidates ?? []
        reading.isHidden = !candidates.isEmpty
        choices.isHidden = candidates.isEmpty
        for view in candidateRow.arrangedSubviews { view.removeFromSuperview() }
        if session?.conversionFailed == true, !candidates.isEmpty {
            let label = UILabel()
            label.text = "一次変換のみ"
            label.font = .systemFont(ofSize: 12)
            candidateRow.addArrangedSubview(label)
        }
        let selected = session?.selectedCandidate ?? candidates.first
        for candidate in candidates {
            let control = button(candidate, key: .select(candidate))
            control.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            if selected == candidate {
                control.backgroundColor = .systemBlue
                control.setTitleColor(.white, for: .normal)
                control.accessibilityTraits.insert(.selected)
            }
            candidateRow.addArrangedSubview(control)
        }
        if session?.selectedCandidate == nil { choices.contentOffset = .zero }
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
