import UIKit

@MainActor
final class FlickButton: UIControl {
    private let key: FlickKey
    private let select: (FlickDirection?) -> Void
    private let label = UILabel()
    private var origin = CGPoint.zero

    init(key: FlickKey, select: @escaping (FlickDirection?) -> Void) {
        self.key = key
        self.select = select
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = key.center
        accessibilityTraits = .keyboardKey
        layer.cornerRadius = 7
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 23)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        label.frame = bounds
        addSubview(label)
        reset()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityActivate() -> Bool {
        select(nil)
        return true
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        origin = touch.location(in: self)
        backgroundColor = .systemBlue
        label.textColor = .white
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        label.text = key.text(for: direction(touch)) ?? key.center
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        reset()
        if let touch { select(direction(touch)) }
    }

    override func cancelTracking(with event: UIEvent?) {
        reset()
    }

    private func reset() {
        backgroundColor = .systemBackground
        label.textColor = .label
        label.text = key.center
    }

    private func direction(_ touch: UITouch) -> FlickDirection? {
        let point = touch.location(in: self)
        let x = point.x - origin.x
        let y = point.y - origin.y
        guard max(abs(x), abs(y)) >= 12 else { return nil }
        if abs(x) > abs(y) { return x < 0 ? .left : .right }
        return y < 0 ? .top : .bottom
    }
}
