import UIKit

/// The user's own themes and which theme the keyboard uses in Light and Dark Mode.
///
/// Like `KeyboardSettings`, the container app owns it and writes it to the App Group (the
/// defaults suite and the shared settings file, under `KeyboardSettings.themesKey`); the
/// keyboard only reads it. Kept apart from `KeyboardSettings` so "Reset to defaults" doesn't
/// delete anyone's themes.
public nonisolated struct ThemeLibrary: Codable, Equatable, Sendable {
    /// Themes the user made, in the order they were made.
    public var custom: [KeyboardTheme] = []
    /// The Liquid Glass choice per theme id, where it differs from the default
    /// (`KeyboardTheme.liquidGlassByDefault`). Stored under the old key `transparency` (the
    /// transparent background, user 2026-11-19), so that choice carries over; the separate
    /// see-through-keys choice of 2026-11-24 merged into it and is no longer read.
    public var liquidGlass: [String: Bool] = [:]
    public var lightThemeID = Self.defaultThemeID(isDark: false)
    public var darkThemeID = Self.defaultThemeID(isDark: true)

    /// Amber Light in Light Mode (user, 2026-11-14, replacing Light), Amber (dark/yellow) in
    /// Dark Mode.
    public static func defaultThemeID(isDark: Bool) -> String {
        isDark ? KeyboardTheme.amber.id : KeyboardTheme.amberLight.id
    }

    public init() {}

    enum CodingKeys: String, CodingKey {
        case custom, liquidGlass = "transparency", lightThemeID, darkThemeID
    }

    /// Settings saved by an older version may lack the Liquid Glass choices: keep everything else.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        custom = try container.decodeIfPresent([KeyboardTheme].self, forKey: .custom) ?? []
        liquidGlass = try container.decodeIfPresent([String: Bool].self, forKey: .liquidGlass) ?? [:]
        lightThemeID = try container.decodeIfPresent(String.self, forKey: .lightThemeID)
            ?? Self.defaultThemeID(isDark: false)
        darkThemeID = try container.decodeIfPresent(String.self, forKey: .darkThemeID)
            ?? Self.defaultThemeID(isDark: true)
    }

    public var all: [KeyboardTheme] {
        (KeyboardTheme.presets + custom).map { theme in
            var theme = theme
            theme.liquidGlass = liquidGlass[theme.id] ?? theme.liquidGlass
            return theme
        }
    }

    /// Turns a theme's Liquid Glass on or off.
    public mutating func setLiquidGlass(_ isOn: Bool, themeID: String) {
        liquidGlass[themeID] = isOn
    }

    /// The theme with this id, or nil if it's gone.
    public func theme(id: String) -> KeyboardTheme? {
        all.first { $0.id == id }
    }

    /// The theme for this appearance, or that appearance's default if it's gone.
    public func theme(isDark: Bool) -> KeyboardTheme {
        theme(id: themeID(isDark: isDark))
            ?? theme(id: Self.defaultThemeID(isDark: isDark))
            ?? .amber
    }

    public func themeID(isDark: Bool) -> String {
        isDark ? darkThemeID : lightThemeID
    }

    public mutating func setThemeID(_ id: String, isDark: Bool) {
        if isDark {
            darkThemeID = id
        } else {
            lightThemeID = id
        }
    }

    // MARK: Editing (container app)

    /// Adds an editable copy of `theme` and returns it.
    @discardableResult
    public mutating func addCopy(of theme: KeyboardTheme) -> KeyboardTheme {
        var copy = theme
        copy.id = UUID().uuidString
        liquidGlass[copy.id] = theme.liquidGlass
        let baseName = theme.isPreset
            ? String(localized: "My \(theme.displayName)", bundle: KeyboardKitStrings.bundle)
            : String(localized: "\(theme.name) Copy", bundle: KeyboardKitStrings.bundle)
        copy.name = uniqueName(startingWith: baseName)
        custom.append(Self.stored(copy))
        return copy
    }

    /// A theme as `custom` keeps it: its Liquid Glass choice lives in `liquidGlass`, so the theme
    /// itself carries the default, as it does when read back.
    private static func stored(_ theme: KeyboardTheme) -> KeyboardTheme {
        var theme = theme
        theme.liquidGlass = KeyboardTheme.liquidGlassByDefault.contains(theme.id)
        return theme
    }

    /// Saves changes to one of the user's themes (presets can't change).
    public mutating func update(_ theme: KeyboardTheme) {
        guard let index = custom.firstIndex(where: { $0.id == theme.id }) else { return }
        custom[index] = Self.stored(theme)
    }

    /// Deletes one of the user's themes; Light or Dark Mode using it goes back to its default.
    public mutating func remove(id: String) {
        custom.removeAll { $0.id == id }
        liquidGlass.removeValue(forKey: id)
        if lightThemeID == id {
            lightThemeID = Self.defaultThemeID(isDark: false)
        }
        if darkThemeID == id {
            darkThemeID = Self.defaultThemeID(isDark: true)
        }
    }

    private func uniqueName(startingWith base: String) -> String {
        let names = Set(all.map(\.name))
        guard names.contains(base) else { return base }
        var number = 2
        while names.contains("\(base) \(number)") {
            number += 1
        }
        return "\(base) \(number)"
    }

    // MARK: Storage

    public static func load(from store: UserDefaults? = KeyboardSettings.sharedDefaults()) -> ThemeLibrary {
        decode(store?.data(forKey: KeyboardSettings.themesKey))
    }

    /// From stored values (the shared settings file).
    public static func load(values: [String: Any]) -> ThemeLibrary {
        decode(values[KeyboardSettings.themesKey] as? Data)
    }

    /// Keyboard: from the shared settings file if there is one (see `KeyboardSettings`).
    public static func loadShared() -> ThemeLibrary {
        KeyboardSettings.sharedFileValues().map(load(values:)) ?? load()
    }

    /// Container app only; then call `KeyboardSettings.writeSharedFile()`.
    public func save(to store: UserDefaults? = KeyboardSettings.sharedDefaults()) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        store?.set(data, forKey: KeyboardSettings.themesKey)
    }

    private static func decode(_ data: Data?) -> ThemeLibrary {
        guard let data, let library = try? JSONDecoder().decode(ThemeLibrary.self, from: data) else {
            return ThemeLibrary()
        }
        return library
    }
}
