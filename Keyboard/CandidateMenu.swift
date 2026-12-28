import UIKit

@MainActor
final class CandidateMenu: UIScrollView {
    let reading: String
    let surface: String
    var choose: ((KeyboardSession.CandidateAction?) -> Void)?
    private let title = UILabel()

    init(session: KeyboardSession, surface: String) {
        self.reading = session.reading
        self.surface = surface
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        accessibilityViewIsModal = true
        title.text = reading + "　→　" + surface
        title.textAlignment = .center
        title.font = .systemFont(ofSize: 17, weight: .medium)
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.75
        title.numberOfLines = 2
        let options = UIStackView(arrangedSubviews: [title])
        options.axis = .vertical
        options.spacing = 6
        options.translatesAutoresizingMaskIntoConstraints = false
        addSubview(options)
        NSLayoutConstraint.activate([
            options.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor, constant: 12),
            options.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor, constant: -12),
            options.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor, constant: 8),
            options.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor, constant: -8),
            options.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor, constant: -24)
        ])

        func item(_ label: String, _ action: KeyboardSession.CandidateAction?, enabled: Bool = true) {
            var configuration = UIButton.Configuration.tinted()
            configuration.title = label
            let button = UIButton(configuration: configuration)
            button.isEnabled = enabled
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.addAction(UIAction { [weak self] _ in self?.choose?(action) }, for: .touchUpInside)
            options.addArrangedSubview(button)
        }
        let data = session.personal
        if data.pinned[reading] == surface {
            item(data.activePin(for: reading) == nil ? "以前の先頭固定を解除" : "先頭固定を解除", .unpin)
        } else {
            item("この読みで先頭に固定", .pin, enabled: !PersonalData.containsEmoji(surface))
        }
        item("この補正をブロック", .block)
        let recorded = data.unigrams[surface] != nil ||
            data.corrections.contains { $0.reading == reading && $0.surface == surface }
        item("学習履歴から削除", .forget, enabled: recorded)
        item("キャンセル", nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showError(_ message: String) {
        title.textColor = .systemRed
        title.text = message
        setContentOffset(.zero, animated: false)
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}
