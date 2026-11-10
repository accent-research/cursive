import Foundation

/// What a key does when tapped.
enum KeyAction: Equatable {
    case character(String)
    case shift
    case backspace
    case space
    case returnKey
    case switchLayer(KeyboardLayer)
    case nextKeyboard
}

enum KeyboardLayer: Equatable {
    case letters
    case numbers
    case symbols
}

struct KeySpec: Equatable {
    let action: KeyAction
    /// Width relative to a standard letter key (1.0).
    let width: CGFloat

    init(_ action: KeyAction, width: CGFloat = 1) {
        self.action = action
        self.width = width
    }

    static func chars(_ string: String) -> [KeySpec] {
        string.map { KeySpec(.character(String($0))) }
    }
}

/// Pure description of the key rows for each layer. Geometry lives in `KeyboardView`;
/// keeping layout data separate makes key centers easy to reuse for swipe decoding later.
enum KeyboardLayout {
    static func rows(for layer: KeyboardLayer, showGlobe: Bool) -> [[KeySpec]] {
        var bottom: [KeySpec] = []
        switch layer {
        case .letters:
            bottom.append(KeySpec(.switchLayer(.numbers), width: 1.25))
        case .numbers, .symbols:
            bottom.append(KeySpec(.switchLayer(.letters), width: 1.25))
        }
        if showGlobe {
            bottom.append(KeySpec(.nextKeyboard, width: 1.25))
        }
        bottom.append(KeySpec(.space, width: showGlobe ? 5 : 6.25))
        bottom.append(KeySpec(.returnKey, width: 2.5))

        switch layer {
        case .letters:
            return [
                KeySpec.chars("qwertyuiop"),
                KeySpec.chars("asdfghjkl"),
                [KeySpec(.shift, width: 1.4)] + KeySpec.chars("zxcvbnm") + [KeySpec(.backspace, width: 1.4)],
                bottom,
            ]
        case .numbers:
            return [
                KeySpec.chars("1234567890"),
                KeySpec.chars("-/:;()$&@\""),
                [KeySpec(.switchLayer(.symbols), width: 1.4)] + KeySpec.chars(".,?!'")
                    + [KeySpec(.backspace, width: 1.4)],
                bottom,
            ]
        case .symbols:
            return [
                KeySpec.chars("[]{}#%^*+="),
                KeySpec.chars("_\\|~<>€£¥•"),
                [KeySpec(.switchLayer(.numbers), width: 1.4)] + KeySpec.chars(".,?!'")
                    + [KeySpec(.backspace, width: 1.4)],
                bottom,
            ]
        }
    }
}
