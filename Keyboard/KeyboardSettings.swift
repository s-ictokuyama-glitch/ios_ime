import UIKit

enum KeyboardModel: Int, CaseIterable {
    case standard, highPrecision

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
final class KeyboardSettings: UIView {
    private let current = UILabel()
    private let peak = UILabel()
    private let models = UISegmentedControl(items: KeyboardModel.allCases.map(\.title))
    private var timer: Timer?

    var onSelect: ((KeyboardModel) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        accessibilityViewIsModal = true
        let title = UILabel()
        title.text = "変換とメモリ使用量"
        title.font = .boldSystemFont(ofSize: 17)
        let close = UIButton(type: .system)
        close.setTitle("閉じる", for: .normal)
        close.addAction(UIAction { [weak self] _ in self?.hide() }, for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [title, close])
        models.accessibilityLabel = "次の変換に使うモデル"
        models.addAction(UIAction { [weak self] _ in
            guard let self, let model = KeyboardModel(rawValue: models.selectedSegmentIndex) else { return }
            onSelect?(model)
        }, for: .valueChanged)
        for label in [current, peak] {
            label.font = .monospacedDigitSystemFont(ofSize: 17, weight: .medium)
        }
        let thresholds = UILabel()
        thresholds.text = "目標 42 MB 以下　警告 48 MB 以上"
        thresholds.font = .systemFont(ofSize: 14)
        thresholds.textColor = .secondaryLabel
        let stack = UIStackView(arrangedSubviews: [header, models, current, peak, thresholds])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(model: KeyboardModel) {
        models.selectedSegmentIndex = model.rawValue
        isHidden = false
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
        isHidden = true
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
