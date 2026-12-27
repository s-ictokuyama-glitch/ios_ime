import KanaKanjiConverterModule
import UIKit

private final class CandidateScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        view is UIButton || super.touchesShouldCancel(in: view)
    }
}

@MainActor
private struct InputDocument: KeyboardDocument {
    unowned let owner: KeyboardViewController

    var context: DocumentContext {
        let proxy = owner.textDocumentProxy
        return DocumentContext(left: proxy.documentContextBeforeInput, selection: proxy.selectedText,
                               right: proxy.documentContextAfterInput, documentIdentifier: proxy.documentIdentifier)
    }

    func mark(_ text: String, cursor: Int) {
        owner.mark(text, cursor: NSRange(location: cursor, length: 0))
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

    func moveCursor(byUTF16Offset offset: Int) {
        owner.textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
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
    private var conversionReady: Bool { storageReady && modelChange == nil }
    private let readingBar = ReadingBar()
    private let choices = CandidateScrollView()
    private let candidateRow = UIStackView()
    private let convertButton = UIButton(type: .system)
    private lazy var panel = KeyboardPanel(owner: self)
    private let toolbar = UIStackView()
    private var documentID: UUID?
    private var session: KeyboardSession?
    private var sendingKey = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground

        choices.showsHorizontalScrollIndicator = false
        choices.delaysContentTouches = false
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
        settings.onSettingChanged = { [weak self] in self?.refresh() }
        settings.onRestore = { [weak self] source in
            guard let self else { return }
            if session !== source { session?.revertToReading() }
            changeModel(source.personal.model)
        }
        let convert = button("変換", key: .convert, control: convertButton)
        for item in [choices, convert, gear] { toolbar.addArrangedSubview(item) }
        toolbar.spacing = 6

        let keyboard = UIStackView(arrangedSubviews: [readingBar.view, toolbar, panel])
        keyboard.axis = .vertical
        keyboard.spacing = 4
        keyboard.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboard)
        settings.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(settings)
        let guide = view.safeAreaLayoutGuide
        let height = view.heightAnchor.constraint(equalToConstant: 296)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            readingBar.view.heightAnchor.constraint(equalToConstant: 26),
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
        panel.prepareFeedback(fullAccess: hasFullAccess)
        updateDocument()
        Task { [weak self] in
            _ = await Self.startup.result
            guard let self, let session else { return }
            storageReady = true
            if session.storageState == .available { changeModel(session.personal.model) }
            session.setConversionEnabled(conversionReady)
            settings.render()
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
        panel.reset()
        panel.prepareFeedback(fullAccess: false)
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
        panel.reset()
        settings.hide()
        session = KeyboardSession(document: InputDocument(owner: self), converter: Self.converter, store: Self.storage)
        session?.setConversionEnabled(conversionReady)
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
        session?.setConversionEnabled(false)
        modelChange?.cancel()
        modelChange = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await Self.converter.useModel(at: model.weight)
            guard let self, !Task.isCancelled else { return }
            modelChange = nil
            session?.setConversionEnabled(conversionReady)
            refresh()
        }
        refresh()
    }

    private func press(_ key: KeyboardSession.Key) {
        operate { $0.press(key) }
    }

    func press(_ key: Keycap, flick: FlickDirection?, shifted: Bool) {
        operate { $0.press(key, flick: flick, shifted: shifted) }
    }

    func beginTrackpad() -> Bool {
        operate { $0.beginTrackpad() }
        return session?.isTrackingCursor == true
    }

    func dragTrackpad(from anchor: CGPoint, to point: CGPoint) -> CGPoint? {
        updateDocument()
        guard let session, session.isTrackingCursor else { return nil }
        sendingKey = true
        defer { sendingKey = false }
        let next = session.dragTrackpad(from: anchor, to: point)
        return session.isTrackingCursor ? next : nil
    }

    func endTrackpad() {
        session?.endTrackpad()
        refresh()
    }

    private func operate(_ action: (KeyboardSession) -> Void) {
        updateDocument()
        guard let session else { return }
        sendingKey = true
        action(session)
        sendingKey = false
        refresh()
    }

    private func refresh() {
        let text = session?.reading ?? ""
        readingBar.show(session)
        convertButton.isEnabled = !text.isEmpty && conversionReady
        if let session { panel.show(session) }
        toolbar.isUserInteractionEnabled = session?.isTrackingCursor != true
        let candidates = session?.candidates ?? []
        if session?.pressedCandidate != nil { return }
        if candidates.isEmpty, candidateRow.arrangedSubviews.isEmpty { return }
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
            control.addAction(UIAction { [weak session] _ in session?.beginCandidatePress(candidate) }, for: .touchDown)
            control.addAction(UIAction { [weak session] _ in session?.cancelCandidatePress() },
                              for: [.touchCancel, .touchUpOutside])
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
        control.setTitleColor(.label, for: .normal)
        control.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        control.backgroundColor = .systemFill
        control.layer.cornerRadius = 7
        control.addAction(UIAction { [weak self] _ in self?.panel.feedback() }, for: .touchDown)
        control.addAction(UIAction { [weak self] _ in self?.press(key) }, for: .touchUpInside)
        return control
    }
}
