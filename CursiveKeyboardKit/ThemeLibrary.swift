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
    /// The transparent-background choice per theme id, where it differs from the default
    /// (`KeyboardTheme.transparentByDefault`; user, 2026-11-19).
    public var transparency: [String: Bool] = [:]
    /// The transparent-keys choice per theme id, where it differs from the default (2026-11-24).
    public var keyTransparency: [String: Bool] = [:]
    public var lightThemeID = Self.defaultThemeID(isDark: false)
    public var darkThemeID = Self.defaultThemeID(isDark: true)

    /// Amber Light in Light Mode (user, 2026-11-14, replacing Light), Amber (dark/yellow) in
    /// Dark Mode.
    public static func defaultThemeID(isDark: Bool) -> String {
        isDark ? KeyboardTheme.amber.id : KeyboardTheme.amberLight.id
    }

    public init() {}

    enum CodingKeys: String, CodingKey {
        case custom, transparency, keyTransparency, lightThemeID, darkThemeID
    }

    /// Settings saved by an older version lack `transparency`: keep everything else.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        custom = try container.decodeIfPresent([KeyboardTheme].self, forKey: .custom) ?? []
        transparency = try container.decodeIfPresent([String: Bool].self, forKey: .transparency) ?? [:]
        keyTransparency = try container.decodeIfPresent([String: Bool].self, forKey: .keyTransparency) ?? [:]
        lightThemeID = try container.decodeIfPresent(String.self, forKey: .lightThemeID)
            ?? Self.defaultThemeID(isDark: false)
        darkThemeID = try container.decodeIfPresent(String.self, forKey: .darkThemeID)
            ?? Self.defaultThemeID(isDark: true)
    }

    public var all: [KeyboardTheme] {
        (KeyboardTheme.presets + custom).map { theme in
            var theme = theme
            theme.transparentBackground = transparency[theme.id] ?? theme.transparentBackground
            theme.transparentKeys = keyTransparency[theme.id] ?? theme.transparentKeys
            return theme
        }
    }

    /// Turns a theme's transparent background on or off.
    public mutating func setTransparent(_ isOn: Bool, themeID: String) {
        transparency[themeID] = isOn
    }

    /// Turns a theme's transparent keys on or off.
    public mutating func setTransparentKeys(_ isOn: Bool, themeID: String) {
        keyTransparency[themeID] = isOn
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
        transparency[copy.id] = theme.transparentBackground
        keyTransparency[copy.id] = theme.transparentKeys
        copy.name = uniqueName(startingWith: theme.isPreset ? "My \(theme.name)" : "\(theme.name) Copy")
        custom.append(Self.stored(copy))
        return copy
    }

    /// A theme as `custom` keeps it: its transparency lives in `transparency`, so the theme
    /// itself carries the default, as it does when read back.
    private static func stored(_ theme: KeyboardTheme) -> KeyboardTheme {
        var theme = theme
        theme.transparentBackground = KeyboardTheme.transparentByDefault.contains(theme.id)
        theme.transparentKeys = KeyboardTheme.transparentByDefault.contains(theme.id)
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
        transparency.removeValue(forKey: id)
        keyTransparency.removeValue(forKey: id)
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
