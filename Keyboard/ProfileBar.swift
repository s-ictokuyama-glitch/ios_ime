import UIKit

@MainActor
final class ProfileBar: UIStackView {
    let text = UILabel()
    var finish: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        spacing = 4
        text.font = .systemFont(ofSize: 16, weight: .semibold)
        text.lineBreakMode = .byTruncatingHead
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addArrangedSubview(text)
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
        text.textColor = .label
        guard let editor else { text.text = nil; return }
        text.text = editor.field.rawValue + "　" + editor.text(cursor: "│")
    }

    func showError(_ message: String) {
        text.text = message
        text.textColor = .systemRed
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}
