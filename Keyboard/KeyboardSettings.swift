import UIKit
import UniformTypeIdentifiers

extension KeyboardModel {
    var title: String {
        switch self {
        case .standard: "標準 Q5_K_M"
        case .highPrecision: "高精度 Q8_0"
        }
    }

    var weight: URL {
        let name = self == .standard ? "Q5_K_M.gguf" : "Q8_0.gguf"
        return Bundle.main.bundleURL.appendingPathComponent(name)
    }
}

@MainActor
private final class PasteTarget: NSObject, UIPasteConfigurationSupporting {
    var pasteConfiguration: UIPasteConfiguration? = UIPasteConfiguration(forAccepting: NSString.self)
    let receive: (String?) -> Void

    init(receive: @escaping (String?) -> Void) { self.receive = receive }

    func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
        itemProviders.count == 1 && itemProviders[0].canLoadObject(ofClass: NSString.self)
    }

    func paste(itemProviders: [NSItemProvider]) {
        guard canPaste(itemProviders), let provider = itemProviders.first else {
            receive(nil)
            return
        }
        provider.loadObject(ofClass: NSString.self) { [weak self] item, _ in
            let text = (item as? NSString).map { $0 as String }
            Task { @MainActor [weak self] in self?.receive(text) }
        }
    }
}

@MainActor
final class KeyboardSettings: UIView {
    private let current = UILabel()
    private let peak = UILabel()
    private let models = UISegmentedControl(items: KeyboardModel.allCases.map(\.title))
    private let alphabet = UISegmentedControl(items: ["QWERTY", "12キー ABC"])
    private let delayLabel = UILabel()
    private let delay = UISlider()
    private let pages = UISegmentedControl(items: ["変換", "辞書", "個人", "保存と復元"])
    private let body = UIStackView()
    private let status = UILabel()
    private let scroll = UIScrollView()
    private var pasteTarget: PasteTarget?
    private var timer: Timer?
    private weak var session: KeyboardSession?
    private var fullAccess = false
    private var storage: StorageState { session?.storageState ?? .opening }
    private var busy = false
    private var available: Bool { storage == .available }

    var onSelect: ((KeyboardModel) -> Void)?
    var onSettingChanged: (() -> Void)?
    var onRestore: ((KeyboardSession) -> Void)?
    var onEditProfile: ((ProfileField) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        accessibilityViewIsModal = true
        let close = UIButton(type: .system)
        close.setTitle("閉じる", for: .normal)
        close.addAction(UIAction { [weak self] _ in
            if let self, !busy { hide() }
        }, for: .touchUpInside)
        pages.selectedSegmentIndex = 0
        pages.apportionsSegmentWidthsByContent = true
        pages.addAction(UIAction { [weak self] _ in self?.render() }, for: .valueChanged)
        let header = UIStackView(arrangedSubviews: [pages, close])
        header.spacing = 12
        close.setContentHuggingPriority(.required, for: .horizontal)
        models.accessibilityLabel = "次の変換に使うモデル"
        models.addAction(UIAction { [weak self] _ in
            guard let self, let model = KeyboardModel(rawValue: models.selectedSegmentIndex) else { return }
            onSelect?(model)
            save("モデルを保存しました")
        }, for: .valueChanged)
        alphabet.accessibilityLabel = "英字配列"
        alphabet.addAction(UIAction { [weak self] _ in
            guard let self, let style = AlphabetLayout(rawValue: alphabet.selectedSegmentIndex) else { return }
            session?.setAlphabetLayout(style)
            onSettingChanged?()
            save("英字配列を保存しました")
        }, for: .valueChanged)
        delayLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        delay.accessibilityLabel = "遅延ライブ変換の待ち時間"
        delay.minimumValue = 100
        delay.maximumValue = 350
        delay.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            updateDelayLabel()
            if !delay.isTracking { applyDelay() }
        }, for: .valueChanged)
        delay.addAction(UIAction { [weak self] _ in self?.applyDelay() },
                        for: [.touchUpInside, .touchUpOutside, .touchCancel])
        for label in [current, peak] {
            label.font = .monospacedDigitSystemFont(ofSize: 17, weight: .medium)
        }
        body.axis = .vertical
        body.spacing = 8
        body.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(body)
        status.numberOfLines = 2
        status.font = .systemFont(ofSize: 13, weight: .medium)
        status.textAlignment = .center
        status.setContentCompressionResistancePriority(.required, for: .vertical)
        let stack = UIStackView(arrangedSubviews: [header, scroll, status])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            header.heightAnchor.constraint(equalToConstant: 38),
            body.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            body.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            body.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            body.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(session: KeyboardSession, fullAccess: Bool) {
        self.session = session
        self.fullAccess = fullAccess
        isHidden = false
        render()
        updateMeter()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.updateMeter() }
        }
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        session = nil
        pasteTarget = nil
        isHidden = true
    }

    func render() {
        guard let session else { return }
        pasteTarget = nil
        for view in body.arrangedSubviews { view.removeFromSuperview() }
        scroll.contentOffset = .zero
        models.selectedSegmentIndex = session.personal.model.rawValue
        models.isEnabled = storage != .opening
        alphabet.selectedSegmentIndex = (session.personal.alphabetLayout ?? .qwerty).rawValue
        alphabet.isEnabled = storage != .opening
        if available {
            notify(session.location == .shared ? "保存先　App Group" : "保存先　キーボード内")
            if session.saveFailed { notify("保存に失敗しました。JSON をコピーしてください", error: true) }
        } else {
            notify(storage == .opening ? "読み込み中" : "保存先を開けません。変更は一時的です", error: storage == .unavailable)
        }
        switch pages.selectedSegmentIndex {
        case 1:
            dictionary(session)
            blockedCandidates(session)
        case 2:
            profile(session)
        case 3:
            let info = "設定、個人プロファイル、ユーザー辞書、先頭固定、補正ブロック、訂正履歴、個人統計を含みます。復元すると現在のデータを置き換えます。"
            note(info)
            action("JSON をコピー", enabled: fullAccess && storage != .opening) { $0.transfer(.copy) }
            pasteAction("JSON から復元", enabled: fullAccess && session.location != nil) { settings, text in
                settings.transfer(.restore(text))
            }
            if !fullAccess { note("コピーと復元にはフルアクセスが必要です。") }
        default:
            delay.value = Float(session.personal.delayMilliseconds)
            delay.isEnabled = storage != .opening
            updateDelayLabel()
            for view in [models, alphabet, delayLabel, delay, current, peak] { body.addArrangedSubview(view) }
            note("目標 42 MB 以下　警告 48 MB 以上")
        }
    }

    private func updateDelayLabel() {
        let value = Int(delay.value.rounded())
        delayLabel.text = "遅延ライブ変換　\(value) ms"
        delay.accessibilityValue = "\(value) ミリ秒"
    }

    private func applyDelay() {
        let value = Int(delay.value.rounded())
        guard let session, value != session.personal.delayMilliseconds else { return }
        session.setDelay(milliseconds: value)
        onSettingChanged?()
        save("待ち時間を保存しました")
    }

    private func note(_ text: String) {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: 14)
        label.textColor = .secondaryLabel
        body.addArrangedSubview(label)
    }

    private func action(_ title: String, enabled: Bool, _ handler: @escaping @MainActor (KeyboardSettings) -> Void) {
        var config = UIButton.Configuration.tinted()
        config.title = title
        let button = UIButton(configuration: config)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
        button.isEnabled = enabled
        button.addAction(UIAction { [weak self] _ in
            if let self, !busy { handler(self) }
        }, for: .touchUpInside)
        body.addArrangedSubview(button)
    }

    private func pasteAction(_ title: String, enabled: Bool,
                             _ handler: @escaping @MainActor (KeyboardSettings, String) -> Void) {
        let label = UILabel()
        label.text = title
        label.numberOfLines = 2
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let paste = UIPasteControl(configuration: UIPasteControl.Configuration())
        paste.accessibilityLabel = title
        if enabled {
            pasteTarget = PasteTarget { [weak self] text in
                guard let self, !busy else { return }
                guard let text else {
                    notify("テキストを1件コピーしてください", error: true)
                    return
                }
                handler(self, text)
            }
            paste.target = pasteTarget
        }
        let row = UIStackView(arrangedSubviews: [label, paste])
        row.spacing = 6
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        body.addArrangedSubview(row)
    }

    private func dictionary(_ session: KeyboardSession) {
        let reading = session.reading
        note("登録する表記をコピーし、キーボードで読みを入力してから設定を開いてください。")
        let title = reading.isEmpty ? "読みがありません" : "「" + reading + "」に登録"
        pasteAction(title, enabled: fullAccess && available && !reading.isEmpty) { settings, word in
            guard let session = settings.session else { return }
            do {
                try session.register(reading: reading, surface: word)
                settings.render()
                settings.save("「" + word + "」を登録しました")
                settings.onSelect?(session.personal.model)
            } catch PersonalStore.EditingError.busy {
                settings.notify("読み込みが終わってから登録してください", error: true)
            } catch {
                settings.notify("読み・表記の長さや登録件数を確認してください", error: true)
            }
        }
        if !fullAccess { note("登録にはフルアクセスが必要です。") }
        if let words = session.personal.dictionary[reading] {
            note("この読みの登録を削除")
            for word in words {
                action(word + "　削除", enabled: available) { settings in
                    guard let session = settings.session else { return }
                    do { try session.unregister(reading: reading, surface: word) } catch {
                        settings.notify("読み込みが終わってから削除してください", error: true)
                        return
                    }
                    settings.render()
                    settings.onSelect?(session.personal.model)
                    settings.save("削除しました")
                }
            }
        } else {
            note("登録した読みは \(session.personal.dictionary.count) 件です。読みを入力すると登録内容を確認できます。")
        }
    }

    private func blockedCandidates(_ session: KeyboardSession) {
        let reading = session.reading
        guard let blocked = session.personal.blocked[reading] else { return }
        note("「" + reading + "」の補正ブロック")
        for word in blocked.sorted() {
            action(word + "　解除", enabled: available) { settings in
                guard let session = settings.session else { return }
                do {
                    try session.unblock(word, for: reading)
                    settings.render()
                    settings.onSettingChanged?()
                    settings.save("補正ブロックを解除しました")
                } catch {
                    settings.notify("読みと保存先を確認してください", error: true)
                }
            }
        }
    }

    private func profile(_ session: KeyboardSession) {
        note("個人プロファイル　項目を選び、キーボード内で編集して保存します。空にして保存すると消去できます。")
        for field in ProfileField.allCases {
            let value = session.personal.profile[keyPath: field.path]
            action(field.rawValue + "　" + (value.isEmpty ? "未設定" : value), enabled: available) {
                $0.onEditProfile?(field)
            }
        }
        note("各項目は128バイトまで。文脈補正には末尾から最大25文字を使います。")
    }

    func save(_ success: String) {
        guard let session else { return }
        notify("保存中")
        Task {
            do {
                try await session.flush()
                if self.session === session { notify(success) }
            } catch {
                if self.session === session { notify("保存できません。JSON をコピーしてください", error: true) }
            }
        }
    }

    private enum BackupAction { case copy, restore(String) }

    private func transfer(_ action: BackupAction) {
        guard let session, !busy else { return }
        busy = true
        pages.isEnabled = false
        Task {
            defer {
                busy = false
                pages.isEnabled = true
            }
            do {
                switch action {
                case .copy:
                    notify("書き出し中")
                    let bytes = try await session.backup()
                    guard self.session === session else { return }
                    let type = UTType.utf8PlainText.identifier
                    UIPasteboard.general.setItems([[type: bytes]], options: [.localOnly: true])
                    notify("JSON をコピーしました。安全な場所に保存してください")
                case let .restore(text):
                    notify("復元中")
                    guard text.utf8.count <= PersonalData.maxJSONBytes else {
                        notify("読み込める JSON がありません", error: true)
                        return
                    }
                    let bytes = await Task.detached { Data(text.utf8) }.value
                    try await session.restore(bytes)
                    onRestore?(session)
                    guard self.session === session else { return }
                    render()
                    notify("復元しました")
                }
            } catch {
                switch action {
                case .copy: notify("コピーできませんでした", error: true)
                case .restore: notify("復元できませんでした。現在のデータを保持します", error: true)
                }
            }
        }
    }

    private func notify(_ text: String, error: Bool = false) {
        status.text = text
        status.textColor = error ? .systemRed : .secondaryLabel
    }

    private func updateMeter() {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let available = result == KERN_SUCCESS
        display(current, "現在", available ? info.phys_footprint : nil)
        let lifetime = UInt64(exactly: info.ledger_phys_footprint_peak)
        display(peak, "起動後ピーク", available ? lifetime : nil)
    }

    private func display(_ label: UILabel, _ title: String, _ bytes: UInt64?) {
        guard let bytes, bytes > 0 else {
            label.text = title + "　取得不可"
            label.textColor = .secondaryLabel
            return
        }
        let mb = Double(bytes) / 1_000_000
        let status = mb >= 48 ? "　警告" : (mb > 42 ? "　目標超過" : "")
        label.text = title + String(format: "　%.1f MB", mb) + status
        label.textColor = mb >= 48 ? .systemRed : .label
    }
}
