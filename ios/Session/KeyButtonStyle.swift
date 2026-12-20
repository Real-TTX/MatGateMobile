import UIKit

/// The look of a key of the terminal's key bar (`TerminalKeyBarView`; the desktop's keys are the session bar's, `SessionBar`).
enum KeyButtonStyle {
    /// A key: its label on ONE line, always – a title of a configuration wraps by itself where it may ("Strg+" over "V" when the stack measured
    /// the button narrower than its text), so the line break clips (it never has to: the row scrolls and the key keeps its width), and a pressed
    /// sticky key changes only its colour, not its weight (a wider title re-laid the row).
    static func keyConfiguration(_ label: String, on: Bool = false) -> UIButton.Configuration {
        var configuration = on ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
        configuration.title = label
        configuration.titleLineBreakMode = .byClipping
        configuration.buttonSize = .small
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 9, bottom: 5, trailing: 9)
        configuration.baseForegroundColor = on ? .white : .label
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.systemFont(ofSize: 15, weight: .medium)
            return attributes
        }
        return configuration
    }
}
