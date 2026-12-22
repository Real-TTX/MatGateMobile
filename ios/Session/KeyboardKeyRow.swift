import MatRemoteCore
import UIKit

/// The keys a touch keyboard lacks, right on top of it in a desktop session (the owner, 22.12.2026: "kann man aber die Tasten auch wieder an der Tastatur
/// anzeigen? Tab usw., so Addon-Tasten"): the `inputAccessoryView` of `SessionInputView` while the on-screen keyboard is up. One scrolling row with the keys of
/// "Anpassen" (`SessionBarLayout.shownKeys`), the same as in the panel "Tasten" – which stays the place for all of them at once – and, fixed at the end, the
/// button that sends the keyboard away. Off in the settings (`Preferences.keysAtKeyboard`): the keyboard alone.
final class KeyboardKeyRow: UIInputView {
    private let model: SessionModel
    private let stack = UIStackView()
    private var keys: [KeyBar.ScreenButton] = []
    private var buttons: [UIButton] = []

    init(model: SessionModel) {
        self.model = model
        super.init(frame: CGRect(x: 0, y: 0, width: 375, height: 50), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = .flexibleHeight
        accessibilityIdentifier = "keyRow"

        let background = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        background.frame = bounds
        background.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(background)

        stack.axis = .horizontal
        stack.spacing = 5
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.addSubview(stack)

        let hide = hideButton()
        let line = UIStackView(arrangedSubviews: [scroll, hide])
        line.spacing = 4
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            line.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -4),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            hide.widthAnchor.constraint(equalToConstant: 44),
        ])
        registerForTraitChanges([UITraitVerticalSizeClass.self]) { (row: Self, _) in row.invalidateIntrinsicContentSize() }
        NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged), name: UserDefaults.didChangeNotification, object: nil)
        build()
        watch()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Lower on a phone held across: the keyboard leaves little of the picture there.
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: traitCollection.verticalSizeClass == .compact ? 42 : 50)
    }

    private static var german: Bool {
        (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("de")
    }

    private func build() {
        let chosen = SessionBarLayout.load(.standard).shownKeys(de: Self.german)
        guard chosen != keys || buttons.isEmpty else { return }
        keys = chosen
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        buttons = chosen.map { key in
            let button = UIButton(configuration: KeyButtonStyle.keyConfiguration(key.label))
            button.titleLabel?.numberOfLines = 1
            button.setContentHuggingPriority(.required, for: .horizontal)
            // the row scrolls: a key keeps its width
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.accessibilityLabel = key.title
            // not "key.…": that is the panel's, which can be open at the same time
            button.accessibilityIdentifier = "keyRow." + key.id
            button.addAction(UIAction { [weak self] _ in
                UIDevice.current.playInputClick()
                self?.model.press(key)
            }, for: .primaryActionTriggered)
            stack.addArrangedSubview(button)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(greaterThanOrEqualToConstant: 42),
                button.heightAnchor.constraint(equalTo: stack.heightAnchor, constant: -8),
            ])
            return button
        }
        refresh()
    }

    /// The sticky keys (Strg, Alt) shown pressed until the next key – of this row, the panel or the keyboard.
    private func refresh() {
        for (button, key) in zip(buttons, keys) where key.sticky {
            let on = model.isDown(key)
            guard on != button.isSelected else { continue }
            button.configuration = KeyButtonStyle.keyConfiguration(key.label, on: on)
            button.isSelected = on
            button.accessibilityTraits = on ? [.button, .selected] : [.button]
        }
    }

    private func watch() {
        withObservationTracking { _ = model.sticky } onChange: { [weak self] in
            Task { @MainActor in
                self?.refresh()
                self?.watch()
            }
        }
    }

    /// "Anpassen" chose other keys, or another order.
    @objc private func defaultsChanged() {
        DispatchQueue.main.async { [weak self] in self?.build() }
    }

    private func hideButton() -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "keyboard.chevron.compact.down",
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        configuration.baseForegroundColor = .label
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = String(localized: "Hide keyboard")
        button.accessibilityIdentifier = "keyRow.hideKeyboard"
        button.addAction(UIAction { [weak self] _ in self?.model.keyboardShown = false }, for: .primaryActionTriggered)
        return button
    }
}
