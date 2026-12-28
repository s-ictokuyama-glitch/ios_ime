import UIKit

@MainActor
final class ProfileBar: UIStackView {
    let text = UILabel()
    var finish: ((Bool) -> Void)?
    private let warning = UILabel()
    private weak var editor: ProfileEditor?
    private var rejectedValue: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        spacing = 4
        text.font = .systemFont(ofSize: 16, weight: .semibold)
        text.lineBreakMode = .byTruncatingHead
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        warning.font = .systemFont(ofSize: 12)
        warning.textColor = .systemRed
        warning.adjustsFontSizeToFitWidth = true
        warning.minimumScaleFactor = 0.75
        warning.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        warning.setContentHuggingPriority(.defaultHigh, for: .vertical)
        warning.isHidden = true
        let field = UIStackView(arrangedSubviews: [text, warning])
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
        guard let editor else { text.text = nil; return }
        text.text = editor.field.rawValue + "　" + editor.text(cursor: "│")
    }

    func showError(_ message: String) {
        guard let editor else { return }
        rejectedValue = editor.text()
        warning.text = message
        warning.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}
