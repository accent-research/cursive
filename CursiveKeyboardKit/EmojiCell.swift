import UIKit

/// A backspace button that supports single-character delete via VoiceOver `accessibilityActivate()`.
final class AccessibleBackspaceButton: UIButton {
    var onAccessibilityActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard let onAccessibilityActivate else { return super.accessibilityActivate() }
        onAccessibilityActivate()
        return true
    }
}

/// One emoji in the grid or the search results.
final class EmojiCell: UICollectionViewCell {
    static let id = "emoji"
    let label = UILabel()
    private var onShowTones: (() -> Bool)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .center
        contentView.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ emoji: String, name: String?, side: CGFloat, tonesAction: (() -> Bool)? = nil) {
        label.text = emoji
        label.font = .systemFont(ofSize: max(16, side * 0.72))
        accessibilityLabel = name ?? emoji
        onShowTones = tonesAction
        accessibilityCustomActions = tonesAction == nil ? nil : [
            UIAccessibilityCustomAction(name: "Skin tones") { [weak self] _ in
                self?.onShowTones?() ?? false
            },
        ]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
    }
}

/// The skin tones of a held emoji: the emoji as is, then its tones in a row, or for two
/// people a 5 × 5 grid (row: the first person's tone, column: the second's). Pick by sliding
/// onto one and letting go, or by tapping one.
final class EmojiTonePopup: UIView {
    private final class ToneLabel: UILabel {
        var onActivate: (() -> Void)?

        override func accessibilityActivate() -> Bool {
            onActivate?()
            return true
        }
    }

    let rows: [[String]]
    var onChoose: ((String) -> Void)?
    private var cells: [(variant: String, label: ToneLabel)] = []
    private let theme: KeyboardTheme
    private let padding: CGFloat = 4
    private(set) var highlighted: String?

    init(rows: [[String]], base _: String, cellSide: CGFloat, theme: KeyboardTheme) {
        self.rows = rows
        self.theme = theme
        let columns = rows.map(\.count).max() ?? 1
        super.init(frame: CGRect(
            x: 0, y: 0, width: CGFloat(columns) * cellSide + 2 * padding,
            height: CGFloat(rows.count) * cellSide + 2 * padding
        ))
        accessibilityIdentifier = "emojiTones"
        backgroundColor = theme.keyFill
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = theme.keyText.withAlphaComponent(0.35).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.4
        layer.shadowRadius = 6
        for (row, variants) in rows.enumerated() {
            for (column, variant) in variants.enumerated() {
                let label = ToneLabel(frame: CGRect(
                    x: padding + CGFloat(column) * cellSide, y: padding + CGFloat(row) * cellSide,
                    width: cellSide, height: cellSide
                ))
                label.text = variant
                label.textAlignment = .center
                label.font = .systemFont(ofSize: cellSide * 0.7)
                label.layer.cornerRadius = 6
                label.clipsToBounds = true
                label.isAccessibilityElement = true
                label.accessibilityTraits = .button
                label.onActivate = { [weak self] in
                    self?.onChoose?(variant)
                }
                addSubview(label)
                cells.append((variant, label))
            }
        }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var variants: [String] {
        cells.map(\.variant)
    }

    func variant(at point: CGPoint) -> String? {
        cells.first { $0.label.frame.contains(point) }?.variant
    }

    func highlight(at point: CGPoint?) {
        highlighted = point.flatMap(variant(at:))
        for cell in cells {
            cell.label.backgroundColor = cell.variant == highlighted ? theme.swipeTrail.withAlphaComponent(0.5) : .clear
        }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        if let choice = variant(at: gesture.location(in: self)) {
            onChoose?(choice)
        }
    }
}
