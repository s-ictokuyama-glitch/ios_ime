import UIKit

@MainActor
final class ProfileBar: UIStackView {
    let text = KeyboardTextScrollView(frame: .zero)
    var finish: ((Bool) -> Void)?
    private let caption = UILabel()
    private let warning = UILabel()
    private weak var editor: ProfileEditor?
    private var rejectedValue: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        spacing = 4
        caption.font = .systemFont(ofSize: 12, weight: .semibold)
        caption.isAccessibilityElement = false
        caption.setContentHuggingPriority(.required, for: .horizontal)
        warning.font = .systemFont(ofSize: 12)
        warning.textColor = .systemRed
        warning.adjustsFontSizeToFitWidth = true
        warning.minimumScaleFactor = 0.75
        warning.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        warning.setContentHuggingPriority(.defaultHigh, for: .vertical)
        warning.isHidden = true
        let row = UIStackView(arrangedSubviews: [caption, text])
        row.spacing = 4
        let field = UIStackView(arrangedSubviews: [row, warning])
        field.axis = .vertical
        addArrangedSubview(field)
        for save in [false, true] {
            let button = UIButton(type: .system)
            button.setTitle(save ? "保存" : "中止", for: .normal)
            button.widthAnchor.constraint(equalToConstant: 48).isActive = true
            button.addAction(UIAction { [weak self] _ in self?.finish?(save) }, for: .touchUpInside)
            addArrangedSubview(button)
        }
        isHidden = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    func show(_ editor: ProfileEditor?) {
        isHidden = editor == nil
        if let rejectedValue, self.editor !== editor || editor?.text() != rejectedValue {
            self.rejectedValue = nil
            warning.text = nil
            warning.isHidden = true
        }
        self.editor = editor
        caption.text = editor?.field.rawValue
        text.accessibilityLabel = caption.text
        guard let editor else { text.show(""); return }
        let display = editor.display
        text.highlight(display.text, range: display.range, spoken: display.spoken)
    }

    func showError(_ message: String) {
        guard let editor else { return }
        rejectedValue = editor.text()
        warning.text = message
        warning.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}
