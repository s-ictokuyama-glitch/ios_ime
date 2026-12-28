import UIKit

@MainActor
final class KeyboardPanel: UIView {
    private weak var owner: KeyboardViewController?
    private let globe = UIButton(type: .system)
    private var buttons: [FlickButton] = []
    private var page: KeyboardPage?
    private var canUndo = false
    private var composing = false
    private var editingProfile = false
    private var shifted = false
    private var haptics: UIImpactFeedbackGenerator?
    private var dragOrigin: CGPoint? {
        didSet {
            if (oldValue == nil) != (dragOrigin == nil) { setTracking(dragOrigin != nil) }
        }
    }
    private lazy var hold: UILongPressGestureRecognizer = {
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(track(_:)))
        gesture.minimumPressDuration = 0.35
        gesture.allowableMovement = 18
        return gesture
    }()

    init(owner: KeyboardViewController) {
        self.owner = owner
        super.init(frame: .zero)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.accessibilityLabel = "キーボードを切り替え"
        globe.addTarget(owner, action: #selector(UIInputViewController.handleInputModeList(from:with:)),
                        for: .allTouchEvents)
        addSubview(globe)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func prepareFeedback(fullAccess: Bool) {
        guard fullAccess else { haptics = nil; return }
        if haptics == nil { haptics = UIImpactFeedbackGenerator(style: .light) }
        haptics?.prepare()
    }

    func feedback() {
        haptics?.impactOccurred()
        haptics?.prepare()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let page else { return }
        let scale = CGAffineTransform(scaleX: bounds.width / 10, y: bounds.height / 4)
        for (index, slot) in page.keys.enumerated() {
            let frame = slot.bounds.applying(scale)
            if case .globe = slot.cap {
                globe.frame = frame
            } else {
                buttons[index].frame = frame
            }
        }
    }

    func show(_ session: KeyboardSession, editingProfile: Bool) {
        if dragOrigin != nil && !session.isTrackingCursor { dragOrigin = nil }
        let next = session.page
        let changed = page != next
        let undo = session.canUndo
        let pending = !session.reading.isEmpty
        guard changed || pending != composing || undo != canUndo || editingProfile != self.editingProfile else { return }
        self.editingProfile = editingProfile
        canUndo = undo
        composing = pending
        if changed {
            page = next
            shifted = false
            let count = next.keys.count
            while buttons.count < count {
                let button = FlickButton(frame: .zero)
                button.onTouch = { [weak self] in self?.feedback() }
                button.onPress = { [weak self] key, direction in self?.press(key, direction) }
                buttons.append(button)
                addSubview(button)
            }
            for button in buttons.dropFirst(count) { button.isHidden = true }
            setNeedsLayout()
        }
        updateKeys(all: changed)
    }

    private func updateKeys(all: Bool) {
        guard let page else { return }
        for (index, slot) in page.keys.enumerated() {
            let button = buttons[index]
            switch slot.cap {
            case .globe:
                button.isHidden = true
                continue
            case .enter, .modifier: break
            case .space where all:
                if hold.view !== button { button.addGestureRecognizer(hold) }
            default: if !all { continue }
            }
            button.isHidden = false
            button.configure(slot.cap, shifted: shifted, canUndo: canUndo, composing: composing,
                             saveOnReturn: editingProfile && !composing)
        }
    }

    private func press(_ key: Keycap, _ direction: FlickDirection?) {
        guard dragOrigin == nil else { return }
        if case .shift = key {
            shifted.toggle()
            updateKeys(all: true)
            return
        }
        let uppercase = shifted
        owner?.press(key, flick: direction, shifted: uppercase)
        if shifted, case .literal = key {
            shifted = false
            updateKeys(all: true)
        }
    }

    private func setTracking(_ active: Bool) {
        for button in buttons { button.hideLegends(active) }
        globe.isHidden = active
    }

    func reset() {
        for button in buttons { button.discardTouch() }
        page = nil
        cancelTrackpad()
    }

    private func cancelTrackpad() {
        guard dragOrigin != nil else { return }
        dragOrigin = nil
        owner?.endTrackpad()
    }

    @objc private func track(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            guard owner?.beginTrackpad() == true else { return }
            dragOrigin = point
        case .changed, .ended:
            guard let anchor = dragOrigin else { return }
            guard let next = owner?.dragTrackpad(from: anchor, to: point), gesture.state != .ended else {
                cancelTrackpad()
                return
            }
            dragOrigin = next
        case .cancelled, .failed:
            cancelTrackpad()
        default: break
        }
    }
}
