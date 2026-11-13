import UIKit

/// The long-press pop-up: a row of accented (or typographic) characters above the held key.
/// Nothing is chosen until the finger moves up into it; then the finger's x position picks
/// one. It does no touch handling of its own; `KeyboardView` drives it.
final class VariantPopupView: UIView {
    let variants: [String]
    /// The first cell on the right and the rest leftward, for keys near the right edge (user,
    /// 2026-11-13: a pop-up shifted left to fit put its first cells far from the finger).
    let isRightToLeft: Bool
    private let cellWidth: CGFloat
    private let padding: CGFloat = 4
    private let theme: KeyboardTheme
    private var labels: [UILabel] = []

    private(set) var selectedIndex: Int? {
        didSet { updateSelection() }
    }

    var selectedVariant: String? {
        selectedIndex.map { variants[$0] }
    }

    /// The cell that letting go on the held key types (its symbol, first), shown highlighted
    /// while the finger is still on the key so it's visible past the finger (user,
    /// 2026-11-12: "how do I know that q will be 1?"). Nil when letting go on the key types
    /// the key itself.
    var keyIndex: Int?

    /// The finger is on the held key: `keyIndex` shows as the choice.
    var isOnKey = false {
        didSet {
            if isOnKey != oldValue {
                updateSelection()
            }
        }
    }

    init(
        variants: [String], shifted: Bool, cellSize: CGSize, theme: KeyboardTheme, isRightToLeft: Bool = false
    ) {
        self.variants = variants
        self.isRightToLeft = isRightToLeft
        cellWidth = cellSize.width
        self.theme = theme
        super.init(frame: CGRect(
            x: 0, y: 0,
            width: CGFloat(variants.count) * cellSize.width + 2 * padding,
            height: cellSize.height + 2 * padding
        ))
        isUserInteractionEnabled = false
        backgroundColor = theme.keyFill
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = theme.keyText.withAlphaComponent(0.35).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.5
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)

        for (index, variant) in variants.enumerated() {
            let label = UILabel()
            label.text = shifted ? variant.uppercased() : variant
            label.font = .systemFont(ofSize: 23)
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.5
            label.layer.cornerRadius = 6
            label.layer.cornerCurve = .continuous
            label.clipsToBounds = true
            let slot = isRightToLeft ? variants.count - 1 - index : index
            label.frame = CGRect(
                x: padding + CGFloat(slot) * cellWidth, y: padding,
                width: cellWidth, height: cellSize.height
            )
            addSubview(label)
            labels.append(label)
        }
        updateSelection()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Selects the cell under `x` (in this view's coordinates), clamped to the ends.
    func select(atX x: CGFloat) {
        let slot = min(max(Int(((x - padding) / cellWidth).rounded(.down)), 0), variants.count - 1)
        let clamped = isRightToLeft ? variants.count - 1 - slot : slot
        if clamped != selectedIndex {
            selectedIndex = clamped
        }
    }

    /// The finger left the pop-up: nothing chosen.
    func deselect() {
        if selectedIndex != nil {
            selectedIndex = nil
        }
    }

    private func updateSelection() {
        let shown = selectedIndex ?? (isOnKey ? keyIndex : nil)
        for (index, label) in labels.enumerated() {
            let isSelected = index == shown
            label.backgroundColor = isSelected ? theme.keyText : .clear
            label.textColor = isSelected ? theme.background : theme.keyText
        }
    }
}
