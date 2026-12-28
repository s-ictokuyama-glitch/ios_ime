import UIKit

@MainActor
final class FlickButton: UIControl {
    private let tile = UIView()
    private let label = UILabel()
    private let hint = UILabel()
    private var origin = CGPoint.zero
    private var title = ""
    private var shifted = false
    private var acceptsFlick = false
    private var fill = UIColor.systemFill
    private var ink = UIColor.label
    private(set) var cap = Keycap.space
    var onPress: ((Keycap, FlickDirection?) -> Void)?
    var onTouch: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        tile.layer.cornerRadius = 7
        tile.layer.cornerCurve = .continuous
        tile.isUserInteractionEnabled = false
        addSubview(tile)
        for item in [label, hint] {
            item.textAlignment = .center
            item.adjustsFontSizeToFitWidth = true
            item.minimumScaleFactor = 0.6
            tile.addSubview(item)
        }
        hint.textColor = .secondaryLabel
        hint.font = .systemFont(ofSize: 11, weight: .medium)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        tile.frame = bounds.insetBy(dx: bounds.width < 50 ? 2 : 3, dy: 3)
        let rect = tile.bounds.insetBy(dx: 3, dy: 0)
        let height: CGFloat = hint.text == nil || rect.height < 35 ? 0 : 14
        label.frame = CGRect(x: rect.minX, y: 0, width: rect.width, height: rect.height - height)
        hint.frame = CGRect(x: rect.minX, y: rect.height - height - 1, width: rect.width, height: height)
    }

    func configure(_ cap: Keycap, shifted: Bool, canUndo: Bool, composing: Bool, saveOnReturn: Bool) {
        self.cap = cap
        self.shifted = shifted
        title = cap.title(shifted: shifted, canUndo: canUndo, composing: composing)
        hint.text = nil
        acceptsFlick = false
        ink = .label
        fill = .systemGray4
        var fontSize: CGFloat = 16
        accessibilityLabel = title
        accessibilityHint = nil
        switch cap {
        case .kana:
            fill = .secondarySystemGroupedBackground
            fontSize = 23
            acceptsFlick = true
        case let .literal(key):
            fill = .secondarySystemGroupedBackground
            fontSize = key.center.count > 1 ? 15 : 21
            let others = key.alternatives
            if !others.isEmpty {
                acceptsFlick = true
                if key.center.count == 1 { hint.text = shifted ? others.uppercased() : others }
            }
        case .modifier:
            acceptsFlick = !canUndo
            if !canUndo { accessibilityLabel = "小書き・濁点・半濁点" }
        case .shift:
            accessibilityLabel = shifted ? "小文字に戻す" : "大文字"
            if shifted { fill = .systemBlue; ink = .white }
            fontSize = 23
        case .delete:
            accessibilityLabel = "削除"
            fontSize = 22
        case .space:
            accessibilityHint = "長押ししてカーソルを移動"
        case .enter:
            if saveOnReturn {
                title = "保存"
                accessibilityLabel = title
            }
            if composing || saveOnReturn { fill = .systemBlue; ink = .white }
        case let .change(_, right):
            if let right {
                acceptsFlick = true
                hint.text = right.title + " →"
                accessibilityHint = "右フリックで" + right.title
            }
        case .globe: break
        }
        label.font = .systemFont(ofSize: fontSize, weight: .medium)
        accessibilityCustomActions = acceptsFlick ? FlickDirection.allCases.compactMap { direction in
            guard let text = cap.preview(direction, shifted: shifted) else { return nil }
            return UIAccessibilityCustomAction(name: text) { [weak self] _ in
                self?.activate(direction)
                return true
            }
        } : nil
        reset()
        setNeedsLayout()
    }

    func hideLegends(_ hidden: Bool) {
        label.isHidden = hidden
        hint.isHidden = hidden
    }

    override func accessibilityActivate() -> Bool {
        activate(nil)
        return true
    }

    private func activate(_ direction: FlickDirection?) {
        onTouch?()
        onPress?(cap, direction)
    }

    private var activeTouch = false

    func discardTouch() {
        activeTouch = false
        reset()
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        activeTouch = true
        origin = touch.location(in: self)
        tile.backgroundColor = .systemBlue
        label.textColor = .white
        hint.textColor = .white
        onTouch?()
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard activeTouch else { return false }
        if let direction = direction(touch) {
            label.text = cap.preview(direction, shifted: shifted) ?? "×"
        } else {
            label.text = title
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        guard activeTouch else { return }
        discardTouch()
        guard let touch else { return }
        if !acceptsFlick && !bounds.insetBy(dx: -8, dy: -8).contains(touch.location(in: self)) { return }
        onPress?(cap, direction(touch))
    }

    override func cancelTracking(with event: UIEvent?) {
        discardTouch()
    }

    private func reset() {
        tile.backgroundColor = fill
        label.textColor = ink
        label.text = title
        hint.textColor = .secondaryLabel
    }

    private func direction(_ touch: UITouch) -> FlickDirection? {
        guard acceptsFlick else { return nil }
        let point = touch.location(in: self)
        let x = point.x - origin.x
        let y = point.y - origin.y
        guard max(abs(x), abs(y)) >= 12 else { return nil }
        if abs(x) > abs(y) { return x < 0 ? .left : .right }
        return y < 0 ? .top : .bottom
    }
}
