import UIKit

@MainActor
final class ReadingBar {
    let view = UIStackView()
    private let stage = UILabel()
    private let original = KeyboardTextScrollView(frame: .zero)
    private let edit = UILabel()

    init() {
        view.spacing = 8
        stage.font = .systemFont(ofSize: 12, weight: .semibold)
        stage.textAlignment = .center
        stage.backgroundColor = .tertiarySystemFill
        stage.layer.cornerRadius = 6
        stage.clipsToBounds = true
        stage.accessibilityLabel = "変換段階"
        original.accessibilityLabel = "読み確認バー"
        stage.widthAnchor.constraint(equalToConstant: 60).isActive = true
        edit.font = .boldSystemFont(ofSize: 16)
        edit.textColor = .systemBlue
        edit.isAccessibilityElement = false
        edit.setContentHuggingPriority(.required, for: .horizontal)
        for item in [stage, original, edit] { view.addArrangedSubview(item) }
    }

    func show(_ session: KeyboardSession?) {
        let phase = session?.stage ?? .input
        stage.text = phase.rawValue
        stage.accessibilityValue = phase.rawValue
        stage.textColor = phase == .refined ? .systemBlue : .secondaryLabel
        let reading = session?.reading ?? ""
        guard let highlight = session?.readingHighlight else {
            edit.isHidden = true
            original.show(session?.conversionFailed == true ? "変換できません　" + reading : reading)
            return
        }
        edit.isHidden = false
        edit.text = highlight.edit
        original.highlight(highlight.text, range: highlight.range, spoken: highlight.spoken)
    }
}

final class KeyboardTextScrollView: UIScrollView {
    private let font = UIFont.systemFont(ofSize: 17)
    private let label = UILabel()
    private var focus: CGFloat?
    private var needsPosition = true
    private var lastSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        showsHorizontalScrollIndicator = false
        label.font = font
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String) {
        if focus != nil {
            label.attributedText = nil
            label.font = font
            label.textColor = .label
        }
        label.text = text
        accessibilityValue = text
        focus = nil
        needsPosition = true
        setNeedsLayout()
    }

    func highlight(_ text: String, range: NSRange, spoken: String) {
        let value = NSMutableAttributedString(string: text, attributes: [.font: font])
        value.addAttributes([.foregroundColor: UIColor.systemBlue,
                             .font: UIFont.boldSystemFont(ofSize: 17),
                             .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
        label.attributedText = value
        accessibilityValue = spoken
        focus = value.attributedSubstring(from: NSRange(location: 0, length: range.location)).size().width
        needsPosition = true
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, needsPosition || lastSize != bounds.size else { return }
        lastSize = bounds.size
        needsPosition = false
        let width = max(0, ceil(label.intrinsicContentSize.width))
        contentSize = CGSize(width: width, height: bounds.height)
        label.frame = CGRect(origin: .zero, size: contentSize)
        let end = max(0, width - bounds.width)
        let x = focus.map { min(end, max(0, $0 - bounds.width / 2)) } ?? end
        contentOffset = CGPoint(x: x, y: 0)
    }
}
