import UIKit

/// One color, stored as sRGB components (0–1). Saved as a hex string ("#RRGGBB" or
/// "#RRGGBBAA") so the themes file stays readable.
public nonisolated struct ThemeColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
        self.alpha = Self.clamp(alpha)
    }

    /// `0xRRGGBB`.
    public init(hex: UInt32, alpha: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, alpha: alpha
        )
    }

    /// The color in sRGB; colors outside sRGB (Display P3 from the color picker) are clamped.
    public init(_ color: UIColor) {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)
        let converted = srgb.flatMap {
            color.cgColor.converted(to: $0, intent: .defaultIntent, options: nil)
        }
        let parts = (converted ?? color.cgColor).components ?? []
        switch parts.count {
        case 4...: self.init(red: parts[0], green: parts[1], blue: parts[2], alpha: parts[3])
        case 2: self.init(red: parts[0], green: parts[0], blue: parts[0], alpha: parts[1])
        default: self.init(red: 0, green: 0, blue: 0)
        }
    }

    public init?(hexString: String) {
        var text = Substring(hexString)
        if text.hasPrefix("#") {
            text = text.dropFirst()
        }
        guard text.count == 6 || text.count == 8, let value = UInt64(text, radix: 16) else { return nil }
        if text.count == 6 {
            self.init(hex: UInt32(value))
        } else {
            self.init(hex: UInt32(value >> 8), alpha: Double(value & 0xFF) / 255)
        }
    }

    public var hexString: String {
        func byte(_ value: Double) -> String {
            String(format: "%02X", Int((value * 255).rounded()))
        }
        return "#" + byte(red) + byte(green) + byte(blue) + (alpha < 1 ? byte(alpha) : "")
    }

    public var uiColor: UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    /// WCAG relative luminance (0 black … 1 white), ignoring alpha.
    public var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// This color drawn over an opaque `background`.
    public func composited(over background: ThemeColor) -> ThemeColor {
        ThemeColor(
            red: red * alpha + background.red * (1 - alpha),
            green: green * alpha + background.green * (1 - alpha),
            blue: blue * alpha + background.blue * (1 - alpha)
        )
    }

    /// WCAG contrast ratio between two opaque colors (1 … 21).
    public static func contrast(_ first: ThemeColor, _ second: ThemeColor) -> Double {
        let (lighter, darker) = first.luminance > second.luminance
            ? (first.luminance, second.luminance) : (second.luminance, first.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let color = ThemeColor(hexString: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a hex color: \(text)")
        }
        self = color
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hexString)
    }

    /// Clamped to 0–1 and rounded to 8 bits, what the hex form stores, so a color survives
    /// saving unchanged.
    private static func clamp(_ value: Double) -> Double {
        let clamped = value.isFinite ? min(max(value, 0), 1) : 0
        return (clamped * 255).rounded() / 255
    }
}

/// Colors for the keyboard: a built-in preset or one the user made in the app (see
/// `ThemeLibrary`). Each part of the keyboard takes its color from one `Role`.
public nonisolated struct KeyboardTheme: Codable, Hashable, Identifiable, Sendable {
    public enum Role: String, CaseIterable, Codable, CodingKeyRepresentable, Sendable {
        case background
        /// Letter keys and the space bar; also the panel's rows and the pop-up.
        case keyFill
        /// Shift, backspace, 123, return, globe.
        case specialKeyFill
        /// A key while it's held.
        case pressedFill
        /// Key labels, the word in the text, the panel's titles.
        case keyText
        /// Alternative suggestions, hints, the settings button.
        case barText
        /// The swipe trail, switches, swipe actions.
        case accent

        /// The name in the app's theme editor.
        public var title: String {
            switch self {
            case .background: String(localized: "Background", bundle: KeyboardKitStrings.bundle)
            case .keyFill: String(localized: "Letter keys", bundle: KeyboardKitStrings.bundle)
            case .specialKeyFill: String(localized: "Other keys", bundle: KeyboardKitStrings.bundle)
            case .pressedFill: String(localized: "Pressed key", bundle: KeyboardKitStrings.bundle)
            case .keyText: String(localized: "Key labels", bundle: KeyboardKitStrings.bundle)
            case .barText: String(localized: "Suggestions", bundle: KeyboardKitStrings.bundle)
            case .accent: String(localized: "Accent", bundle: KeyboardKitStrings.bundle)
            }
        }
    }

    public var id: String
    public var name: String
    public var displayName: String {
        switch id {
        case "amber": String(localized: "Amber", bundle: KeyboardKitStrings.bundle)
        case "amberLight": String(localized: "Amber Light", bundle: KeyboardKitStrings.bundle)
        case "dark": String(localized: "Dark", bundle: KeyboardKitStrings.bundle)
        case "light": String(localized: "Light", bundle: KeyboardKitStrings.bundle)
        case "highContrast": String(localized: "High Contrast", bundle: KeyboardKitStrings.bundle)
        case "solarizedDark": String(localized: "Solarized Dark", bundle: KeyboardKitStrings.bundle)
        case "solarizedLight": String(localized: "Solarized Light", bundle: KeyboardKitStrings.bundle)
        case "gruvboxDark": String(localized: "Gruvbox Dark", bundle: KeyboardKitStrings.bundle)
        case "gruvboxLight": String(localized: "Gruvbox Light", bundle: KeyboardKitStrings.bundle)
        default: name
        }
    }
    /// Missing roles (a file from an older version) fall back to the default theme's colors.
    public var colors: [Role: ThemeColor]
    /// Liquid Glass, the user's choice for this theme (user, 2026-11-24, one setting for what
    /// were "Apple's keyboard background" and "See-through keys"): iOS 26's glass keyboard
    /// panel shows behind the keys and the keys are glass. Kept by `ThemeLibrary` (not in the
    /// theme's own data); on by default for most presets.
    public var liquidGlass: Bool

    /// Liquid Glass as drawn (available on every supported OS since iOS 26.0 is the minimum).
    public var usesLiquidGlass: Bool {
        liquidGlass
    }

    enum CodingKeys: String, CodingKey {
        case id, name, colors
    }

    public init(id: String, name: String, colors: [Role: ThemeColor]) {
        self.id = id
        self.name = name
        self.colors = colors
        liquidGlass = Self.liquidGlassByDefault.contains(id)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: container.decode(String.self, forKey: .id), name: container.decode(String.self, forKey: .name),
            colors: container.decode([Role: ThemeColor].self, forKey: .colors)
        )
    }

    public subscript(role: Role) -> ThemeColor {
        get { colors[role] ?? Self.amber.colors[role] ?? ThemeColor(hex: 0x808080) }
        set { colors[role] = newValue }
    }

    /// Built-in themes can't be edited or deleted; the app duplicates them instead.
    public var isPreset: Bool {
        Self.presets.contains { $0.id == id }
    }

    /// A dark background: system parts of the keyboard (scroll bars, swipe-action text) use
    /// the dark appearance.
    public var isDark: Bool {
        self[.background].luminance < 0.4
    }

    // MARK: UIKit colors

    public var background: UIColor {
        self[.background].uiColor
    }

    /// Presets with Liquid Glass unless the user turns it off (user, 2026-11-19: "match the
    /// first party UI"): every preset but Solarized Light and Dark and High Contrast (Amber
    /// Light too since 2026-11-21, user). The user's own themes start as the theme they were
    /// copied from.
    public static let liquidGlassByDefault: Set<String> = [
        "amber", "amberLight", "light", "dark", "gruvboxDark", "gruvboxLight", "nord", "dracula",
    ]

    /// The keyboard's root: with Liquid Glass, the theme's colour at 2 %, so iOS 26's
    /// glass panel shows through and matches whatever app is behind it (user, 2026-11-19, after
    /// a trial: same stutter rate as a solid colour, 33 % of swipes with a gap over 25 ms).
    /// Never fully clear: iOS doesn't deliver touches that land on fully clear pixels.
    /// Otherwise the theme's background.
    public var rootBackground: UIColor {
        usesLiquidGlass ? background.withAlphaComponent(0.02) : background
    }

    /// What the keyboard's other surfaces (keys area, panel, emoji picker) are painted: clear
    /// over the root's see-through colour with Liquid Glass, otherwise the theme's background.
    public var surface: UIColor {
        usesLiquidGlass ? .clear : background
    }

    public var keyFill: UIColor {
        self[.keyFill].uiColor
    }

    public var specialKeyFill: UIColor {
        self[.specialKeyFill].uiColor
    }

    public var pressedFill: UIColor {
        self[.pressedFill].uiColor
    }

    public var keyText: UIColor {
        self[.keyText].uiColor
    }

    public var barText: UIColor {
        self[.barText].uiColor
    }

    /// The swipe trail and other highlights.
    public var swipeTrail: UIColor {
        self[.accent].uiColor
    }

    // MARK: Presets

    /// The default in Dark Mode: dark background, yellow text (`docs/requirements.md`). The trail is
    /// amber, like the app icon's C.
    public static let amber = KeyboardTheme(id: "amber", name: "Amber", colors: [
        .background: ThemeColor(hex: 0x121212),
        // Letter keys a step above Apple's dark keyboard colour (#2D2D2F), special keys a step
        // above them, pressed above both (2026-11-19).
        .keyFill: ThemeColor(hex: 0x3C3C3E),
        .specialKeyFill: ThemeColor(hex: 0x525254),
        .pressedFill: ThemeColor(hex: 0x6A6A6C),
        .keyText: ThemeColor(hex: 0xFFD600),
        .barText: ThemeColor(hex: 0xFFD600, alpha: 0.7),
        .accent: ThemeColor(hex: 0xFFB333),
    ])

    /// The default in Light Mode: the system keyboard's light grey and white keys, with dark
    /// navy labels instead of black, so it's told apart from the system keyboard at a glance.
    public static let light = KeyboardTheme(id: "light", name: "Light", colors: [
        .background: ThemeColor(hex: 0xD2D4DA),
        .keyFill: ThemeColor(hex: 0xFFFFFF),
        .specialKeyFill: ThemeColor(hex: 0xAEB3BD),
        .pressedFill: ThemeColor(hex: 0x8E939D),
        .keyText: ThemeColor(hex: 0x1A2C5B),
        .barText: ThemeColor(hex: 0x1A2C5B, alpha: 0.8),
        .accent: ThemeColor(hex: 0x007AFF),
    ])

    /// Close to the system keyboard in Dark Mode.
    public static let dark = KeyboardTheme(id: "dark", name: "Dark", colors: [
        .background: ThemeColor(hex: 0x1C1C1E),
        .keyFill: ThemeColor(hex: 0x5A5A5E),
        .specialKeyFill: ThemeColor(hex: 0x48484A), // shows on Apple's dark panel (2026-11-19)
        .pressedFill: ThemeColor(hex: 0x7C7C80),
        .keyText: ThemeColor(hex: 0xFFFFFF),
        .barText: ThemeColor(hex: 0xEBEBF5, alpha: 0.7),
        .accent: ThemeColor(hex: 0x0A84FF),
    ])

    /// Amber's colors on a light background, for people who like Amber but use Light Mode.
    public static let amberLight = KeyboardTheme(id: "amberLight", name: "Amber Light", colors: [
        .background: ThemeColor(hex: 0xF4EEDF),
        .keyFill: ThemeColor(hex: 0xFFFDF7),
        .specialKeyFill: ThemeColor(hex: 0xE4D9BE),
        .pressedFill: ThemeColor(hex: 0xC9B98F),
        .keyText: ThemeColor(hex: 0x4A3500),
        .barText: ThemeColor(hex: 0x6E5200),
        .accent: ThemeColor(hex: 0xE08A00),
    ])

    /// White on black with bright highlights.
    public static let highContrast = KeyboardTheme(id: "highContrast", name: "High Contrast", colors: [
        .background: ThemeColor(hex: 0x000000),
        .keyFill: ThemeColor(hex: 0x262626),
        .specialKeyFill: ThemeColor(hex: 0x141414),
        .pressedFill: ThemeColor(hex: 0x5C5C5C),
        .keyText: ThemeColor(hex: 0xFFFFFF),
        .barText: ThemeColor(hex: 0xFFFFFF),
        .accent: ThemeColor(hex: 0x00E5FF),
    ])

    /// Cursive's own themes.
    public static let builtIn = [amber, amberLight, dark, light, highContrast]

    // MARK: Community palettes

    // Colors from published palettes (all MIT; license texts in `ThirdParty/Themes/`, credited on
    // the app's About screen and below the theme list). Each palette's own colors where it has
    // one for the role; a few in-between shades (marked "derived") are Cursive's, because the
    // palettes have no separate shade for keys. Key labels and suggestions keep 4.5:1 contrast
    // (`ThemeTests`), which sometimes means a palette's brighter foreground over its usual one.

    /// Solarized by Ethan Schoonover.
    public static let solarizedDark = KeyboardTheme(id: "solarizedDark", name: "Solarized Dark", colors: [
        .background: ThemeColor(hex: 0x002B36), // base03
        .keyFill: ThemeColor(hex: 0x0E4655), // derived, lighter than base02
        .specialKeyFill: ThemeColor(hex: 0x073642), // base02
        .pressedFill: ThemeColor(hex: 0x586E75), // base01
        .keyText: ThemeColor(hex: 0xEEE8D5), // base2
        .barText: ThemeColor(hex: 0x93A1A1), // base1
        .accent: ThemeColor(hex: 0xB58900), // yellow
    ])

    public static let solarizedLight = KeyboardTheme(id: "solarizedLight", name: "Solarized Light", colors: [
        .background: ThemeColor(hex: 0xEEE8D5), // base2
        .keyFill: ThemeColor(hex: 0xFDF6E3), // base3
        .specialKeyFill: ThemeColor(hex: 0xDDD6C1), // derived, darker than base2
        .pressedFill: ThemeColor(hex: 0x93A1A1), // base1
        .keyText: ThemeColor(hex: 0x073642), // base02
        .barText: ThemeColor(hex: 0x073642, alpha: 0.8), // base02, softened
        .accent: ThemeColor(hex: 0x268BD2), // blue
    ])

    /// gruvbox by Pavel Pertsev (morhetz).
    public static let gruvboxDark = KeyboardTheme(id: "gruvboxDark", name: "Gruvbox Dark", colors: [
        .background: ThemeColor(hex: 0x1D2021), // bg0_h
        .keyFill: ThemeColor(hex: 0x3C3836), // bg1
        .specialKeyFill: ThemeColor(hex: 0x504945), // bg2: shows on Apple's dark panel (2026-11-19)
        .pressedFill: ThemeColor(hex: 0x665C54), // bg3
        .keyText: ThemeColor(hex: 0xEBDBB2), // fg
        .barText: ThemeColor(hex: 0xA89984), // fg4
        .accent: ThemeColor(hex: 0xFABD2F), // yellow
    ])

    public static let gruvboxLight = KeyboardTheme(id: "gruvboxLight", name: "Gruvbox Light", colors: [
        .background: ThemeColor(hex: 0xF2E5BC), // bg0_s
        .keyFill: ThemeColor(hex: 0xFBF1C7), // bg0
        .specialKeyFill: ThemeColor(hex: 0xEBDBB2), // bg1
        .pressedFill: ThemeColor(hex: 0xD5C4A1), // bg2
        .keyText: ThemeColor(hex: 0x3C3836), // fg
        .barText: ThemeColor(hex: 0x665C54), // fg3
        .accent: ThemeColor(hex: 0xB57614), // faded yellow
    ])

    /// Nord by Sven Greb.
    public static let nord = KeyboardTheme(id: "nord", name: "Nord", colors: [
        .background: ThemeColor(hex: 0x2E3440), // nord0
        .keyFill: ThemeColor(hex: 0x434C5E), // nord2
        .specialKeyFill: ThemeColor(hex: 0x56607A), // derived, lighter than nord2 (Apple's dark panel)
        .pressedFill: ThemeColor(hex: 0x4C566A), // nord3
        .keyText: ThemeColor(hex: 0xECEFF4), // nord6
        .barText: ThemeColor(hex: 0xD8DEE9, alpha: 0.75), // nord4, softened
        .accent: ThemeColor(hex: 0x88C0D0), // nord8
    ])

    /// Dracula by Dracula Theme (Zeno Rocha and contributors).
    public static let dracula = KeyboardTheme(id: "dracula", name: "Dracula", colors: [
        .background: ThemeColor(hex: 0x282A36), // background
        .keyFill: ThemeColor(hex: 0x44475A), // current line
        .specialKeyFill: ThemeColor(hex: 0x525569), // derived, lighter than current line (Apple's dark panel)
        .pressedFill: ThemeColor(hex: 0x6272A4), // comment
        .keyText: ThemeColor(hex: 0xF8F8F2), // foreground
        .barText: ThemeColor(hex: 0xBD93F9), // purple
        .accent: ThemeColor(hex: 0xFF79C6), // pink
    ])

    public static let community = [solarizedDark, solarizedLight, gruvboxDark, gruvboxLight, nord, dracula]

    public static let presets = builtIn + community
}
