import UIKit

@MainActor
final class ReadingBar {
    let view = UIStackView()
    private let stage = UILabel()
    private let original = ReadingScrollView(frame: .zero)
    private let edit = UILabel()

    init() {
        view.spacing = 8
        stage.font = .systemFont(ofSize: 12, weight: .semibold)
        stage.textAlignment = .center
        stage.backgroundColor = .tertiarySystemFill
        stage.layer.cornerRadius = 6
        stage.clipsToBounds = true
        stage.accessibilityLabel = "変換段階"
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
        guard let correction = session?.readingCorrection else {
            edit.isHidden = true
            original.show(session?.conversionFailed == true ? "変換できません　" + reading : reading)
            return
        }
        edit.isHidden = false
        let range = NSRange(location: correction.utf16Offset, length: 1)
        let inserted = reading.utf16.count < correction.reading.utf16.count
        let fixed = (correction.reading as NSString).substring(with: range)
        let before = (reading as NSString).substring(with: range)
        edit.text = inserted ? "＋" + fixed : before + " → " + fixed
        original.highlight(reading, range: range, correction: correction.reading)
    }
}

private final class ReadingScrollView: UIScrollView {
    private let font = UIFont.systemFont(ofSize: 17)
    private let label = UILabel()
    private var focus: CGFloat?
    private var needsPosition = true
    private var lastWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityLabel = "読み確認バー"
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

    func highlight(_ text: String, range: NSRange, correction: String) {
        let value = NSMutableAttributedString(string: text, attributes: [.font: font])
        value.addAttributes([.foregroundColor: UIColor.systemBlue,
                             .font: UIFont.boldSystemFont(ofSize: 17),
                             .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
        label.attributedText = value
        accessibilityValue = text + "、誤打鍵補正、" + correction
        focus = value.attributedSubstring(from: NSRange(location: 0, length: range.location)).size().width
        needsPosition = true
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, needsPosition || lastWidth != bounds.width else { return }
        lastWidth = bounds.width
        needsPosition = false
        let width = max(0, ceil(label.intrinsicContentSize.width))
        contentSize = CGSize(width: width, height: bounds.height)
        label.frame = CGRect(origin: .zero, size: contentSize)
        let end = max(0, width - bounds.width)
        let x = focus.map { min(end, max(0, $0 - bounds.width / 2)) } ?? end
        contentOffset = CGPoint(x: x, y: 0)
    }
}
