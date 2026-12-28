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
    private let gear = UIButton(type: .system)
    private let profileBar = ProfileBar(frame: .zero)
    private var editor: ProfileEditor?
    private var candidateMenu: CandidateMenu?
    private lazy var panel = KeyboardPanel(owner: self)
    private let toolbar = UIStackView()
    private var documentID: UUID?
    private var session: KeyboardSession?
    private var active: KeyboardSession? { editor?.keyboard ?? session }
    private var sendingKey = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground

        choices.showsHorizontalScrollIndicator = false
        choices.delaysContentTouches = false
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holdCandidate(_:)))
        hold.minimumPressDuration = 0.35
        hold.cancelsTouchesInView = false
        choices.addGestureRecognizer(hold)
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
        gear.setImage(UIImage(systemName: "gearshape"), for: .normal)
        gear.accessibilityLabel = "キーボード設定"
        gear.addAction(UIAction { [weak self] _ in
            guard let self, let session, editor == nil, candidateMenu == nil else { return }
            session.cancelCandidatePress()
            settings.show(session: session, fullAccess: hasFullAccess)
        }, for: .touchUpInside)
        settings.onSelect = { [weak self] model in self?.changeModel(model) }
        settings.onEditProfile = { [weak self] in self?.editProfile($0) }
        profileBar.finish = { [weak self] in self?.finishEditing(save: $0) }
        settings.onSettingChanged = { [weak self] in self?.refresh() }
        settings.onRestore = { [weak self] source in
            guard let self else { return }
            if session !== source { session?.revertToReading() }
            changeModel(source.personal.model)
        }
        let convert = button("変換", key: .convert, control: convertButton)
        for item in [choices, convert, gear] { toolbar.addArrangedSubview(item) }
        toolbar.spacing = 6

        let keyboard = UIStackView(arrangedSubviews: [profileBar, readingBar.view, toolbar, panel])
        keyboard.axis = .vertical
        keyboard.spacing = 4
        keyboard.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboard)
        settings.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(settings)
        let guide = view.safeAreaLayoutGuide
        let height = view.heightAnchor.constraint(equalToConstant: 296)
        height.priority = .defaultHigh
        let profileHeight = profileBar.heightAnchor.constraint(equalToConstant: 44)
        let gearWidth = gear.widthAnchor.constraint(equalToConstant: 44)
        profileHeight.priority = .defaultHigh
        gearWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height, profileHeight, gearWidth,
            readingBar.view.heightAnchor.constraint(equalToConstant: 26),
            toolbar.heightAnchor.constraint(equalToConstant: 42),
            convert.widthAnchor.constraint(equalToConstant: 60),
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
            editor?.keyboard.setConversionEnabled(conversionReady)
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
        discardOverlays()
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
        discardOverlays()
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

    private func discardOverlays() {
        candidateMenu?.removeFromSuperview()
        candidateMenu = nil
        editor?.keyboard.detach()
        editor = nil
    }

    private func editProfile(_ field: ProfileField) {
        updateDocument()
        guard let session, !settings.isHidden, editor == nil else { return }
        let editor = ProfileEditor(field: field, settings: session.personal, converter: Self.converter)
        editor.keyboard.setConversionEnabled(conversionReady)
        editor.keyboard.onChange = { [weak self] in self?.refresh() }
        panel.reset()
        settings.hide()
        self.editor = editor
        refresh()
        UIAccessibility.post(notification: .screenChanged, argument: profileBar.text)
    }

    private func finishEditing(save: Bool) {
        updateDocument()
        guard let editor, let session else { return }
        if save {
            do {
                try editor.save(to: session)
            } catch PersonalData.Invalid.settings {
                profileBar.showError("空白のみ・制御文字不可。128バイトまで")
                return
            } catch {
                profileBar.showError("設定を保存できません")
                return
            }
        }
        discardOverlays()
        panel.reset()
        settings.show(session: session, fullAccess: hasFullAccess)
        if save { settings.save("個人プロファイルを保存しました") }
        refresh()
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    private func changeModel(_ model: KeyboardModel) {
        session?.useModel(model)
        guard model != Self.model else { refresh(); return }
        Self.model = model
        session?.setConversionEnabled(false)
        editor?.keyboard.setConversionEnabled(false)
        modelChange?.cancel()
        modelChange = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await Self.converter.useModel(at: model.weight)
            guard let self, !Task.isCancelled else { return }
            modelChange = nil
            session?.setConversionEnabled(conversionReady)
            editor?.keyboard.setConversionEnabled(conversionReady)
            refresh()
        }
        refresh()
    }

    private func press(_ key: KeyboardSession.Key) {
        operate { $0.press(key) }
    }

    func press(_ key: Keycap, flick: FlickDirection?, shifted: Bool) {
        if case .enter = key, editor?.keyboard.reading.isEmpty == true {
            finishEditing(save: true)
            return
        }
        operate { $0.press(key, flick: flick, shifted: shifted) }
    }

    func beginTrackpad() -> Bool {
        operate { $0.beginTrackpad() }
        return active?.isTrackingCursor == true
    }

    func dragTrackpad(from anchor: CGPoint, to point: CGPoint) -> CGPoint? {
        updateDocument()
        guard let session = active, session.isTrackingCursor else { return nil }
        sendingKey = true
        defer { sendingKey = false }
        let next = session.dragTrackpad(from: anchor, to: point)
        if next != anchor, let editor { profileBar.show(editor) }
        return session.isTrackingCursor ? next : nil
    }

    func endTrackpad() {
        active?.endTrackpad()
        refresh()
    }

    private func operate(_ action: (KeyboardSession) -> Void) {
        let target = active
        updateDocument()
        guard let session = active, target === session, settings.isHidden, candidateMenu == nil else { return }
        sendingKey = true
        action(session)
        sendingKey = false
        refresh()
    }

    private func refresh() {
        let session = active
        if let menu = candidateMenu, session?.pressedCandidate != menu.surface || session?.reading != menu.reading {
            menu.removeFromSuperview()
            candidateMenu = nil
        }
        if editor != nil || !profileBar.isHidden {
            profileBar.show(editor)
            gear.isHidden = editor != nil
        }
        let text = session?.reading ?? ""
        readingBar.show(session)
        convertButton.isEnabled = !text.isEmpty && conversionReady
        if let session { panel.show(session, editingProfile: editor != nil) }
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
        let selected = session?.currentCandidate
        let pinned = candidates.isEmpty ? nil : session?.personal.activePin(for: text)
        for candidate in candidates {
            let control = button(candidate, key: .select(candidate))
            control.addAction(UIAction { [weak session] _ in session?.beginCandidatePress(candidate) }, for: .touchDown)
            control.addAction(UIAction { [weak self, weak session] _ in
                guard self?.candidateMenu == nil else { return }
                session?.cancelCandidatePress()
            }, for: [.touchCancel, .touchUpOutside])
            if editor == nil {
                control.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "候補の操作") { [weak self, weak session] _ in
                    guard let self, let session, session === self.session else { return false }
                    return presentMenu(for: candidate)
                }]
            }
            control.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            if pinned == candidate {
                control.setImage(UIImage(systemName: "pin.fill"), for: .normal)
                control.tintColor = selected == candidate ? .white : .systemBlue
                control.accessibilityLabel = candidate + "、先頭固定"
            }
            if selected == candidate {
                control.backgroundColor = .systemBlue
                control.setTitleColor(.white, for: .normal)
                control.accessibilityTraits.insert(.selected)
            }
            candidateRow.addArrangedSubview(control)
        }
        if session?.selectedCandidate == nil { choices.contentOffset = .zero }
    }

    @objc private func holdCandidate(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let surface = session?.pressedCandidate else { return }
        _ = presentMenu(for: surface)
    }

    private func presentMenu(for surface: String) -> Bool {
        let source = session
        updateDocument()
        guard let session, source === session, editor == nil, settings.isHidden,
              candidateMenu == nil, session.candidates.contains(surface) else { return false }
        session.beginCandidatePress(surface)
        let menu = CandidateMenu(session: session, surface: surface)
        menu.choose = { [weak self, weak menu] action in
            guard let self, let menu else { return }
            choose(action, from: menu)
        }
        candidateMenu = menu
        menu.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(menu)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            menu.topAnchor.constraint(equalTo: guide.topAnchor),
            menu.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            menu.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            menu.trailingAnchor.constraint(equalTo: guide.trailingAnchor)
        ])
        UIAccessibility.post(notification: .screenChanged, argument: nil)
        return true
    }

    private func choose(_ action: KeyboardSession.CandidateAction?, from menu: CandidateMenu) {
        updateDocument()
        guard candidateMenu === menu, let session, session.reading == menu.reading,
              session.pressedCandidate == menu.surface else { return }
        if let action {
            do {
                try session.apply(action, to: menu.surface, for: menu.reading)
            } catch PersonalData.Invalid.limit {
                menu.showError("登録上限です。ほかの設定を解除してください")
                return
            } catch {
                if session.pressedCandidate == nil { refresh() }
                else { menu.showError("候補と保存先を確認してください") }
                return
            }
            Task { [weak self] in
                do {
                    try await session.flush()
                } catch {
                    guard let self, self.session === session else { return }
                    if let candidateMenu {
                        candidateMenu.showError("前の変更を保存できませんでした")
                    } else if editor != nil {
                        profileBar.showError("前の変更を保存できませんでした")
                    } else {
                        settings.show(session: session, fullAccess: hasFullAccess)
                    }
                }
            }
        } else {
            menu.removeFromSuperview()
            candidateMenu = nil
            session.cancelCandidatePress()
            refresh()
        }
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    private func button(_ title: String, key: KeyboardSession.Key, control: UIButton = UIButton(type: .system)) -> UIButton {
        control.setTitle(title, for: .normal)
        control.setTitleColor(.label, for: .normal)
        control.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        control.backgroundColor = .systemFill
        control.layer.cornerRadius = 7
        control.addAction(UIAction { [weak self] _ in self?.panel.feedback() }, for: .touchDown)
        control.addAction(UIAction { [weak self, weak control] _ in
            guard control?.superview != nil else { return }
            self?.press(key)
        }, for: .touchUpInside)
        return control
    }
}
