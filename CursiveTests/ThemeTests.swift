@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Theme colors, the theme library's editing rules and storage, and Light/Dark selection.
@MainActor
struct ThemeTests {
    private func makeStore() throws -> UserDefaults {
        let name = "CursiveTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        store.removePersistentDomain(forName: name)
        return store
    }

    @Test func hexRoundTrip() throws {
        let color = try #require(ThemeColor(hexString: "#FFB333"))
        #expect(color.hexString == "#FFB333")
        #expect(color.alpha == 1)
        let seeThrough = try #require(ThemeColor(hexString: "FFD600B3"))
        #expect(seeThrough.hexString == "#FFD600B3")
        #expect(abs(seeThrough.alpha - 0.7) < 0.01)
        #expect(ThemeColor(hexString: "#12345") == nil)
        #expect(ThemeColor(hexString: "zzzzzz") == nil)
    }

    @Test func uiColorRoundTripAndClamping() {
        let color = ThemeColor(hex: 0x2E2E2E)
        #expect(ThemeColor(color.uiColor).hexString == "#2E2E2E")
        // Display P3 red is outside sRGB: clamped, not wrapped.
        let wideGamut = ThemeColor(UIColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1))
        #expect(wideGamut.red == 1)
        #expect(wideGamut.green == 0)
        #expect(ThemeColor(red: 2, green: -1, blue: .nan).hexString == "#FF0000")
    }

    @Test func contrast() {
        let white = ThemeColor(hex: 0xFFFFFF)
        let black = ThemeColor(hex: 0x000000)
        #expect(abs(ThemeColor.contrast(white, black) - 21) < 0.01)
        #expect(ThemeColor.contrast(white, white) == 1)
    }

    /// The presets are readable: key labels and suggestions pass WCAG AA (4.5:1).
    @Test(arguments: KeyboardTheme.presets)
    func presetsAreReadable(theme: KeyboardTheme) {
        let background = theme[.background]
        let barText = theme[.barText].composited(over: background)
        for fill in [theme[.keyFill], theme[.specialKeyFill]] {
            #expect(ThemeColor.contrast(theme[.keyText], fill) >= 4.5, "\(theme.name)")
        }
        #expect(ThemeColor.contrast(barText, background) >= 4.5, "\(theme.name)")
        #expect(theme.isPreset)
    }

    @Test func presetIDsAreUnique() {
        #expect(Set(KeyboardTheme.presets.map(\.id)).count == KeyboardTheme.presets.count)
        #expect(KeyboardTheme.amber.isDark)
        #expect(!KeyboardTheme.light.isDark)
        #expect(!KeyboardTheme.amberLight.isDark)
    }

    @Test func amberKeepsTheOriginalColors() {
        let amber = KeyboardTheme.amber
        #expect(amber[.background].hexString == "#121212")
        #expect(amber[.keyText].hexString == "#FFD600")
        #expect(amber[.accent].hexString == "#FFB333")
    }

    @Test func defaultsAreAmberLightAndAmber() { // Amber Light since 2026-11-14 (user)
        let library = ThemeLibrary()
        #expect(library.theme(isDark: false) == .amberLight)
        #expect(library.theme(isDark: true) == .amber)
        #expect(library.custom.isEmpty)
    }

    @Test func copyEditDelete() {
        var library = ThemeLibrary()
        let copy = library.addCopy(of: .light)
        #expect(copy.name == "My Light")
        #expect(!copy.isPreset)
        #expect(copy.colors == KeyboardTheme.light.colors)
        #expect(library.addCopy(of: .light).name == "My Light 2")
        #expect(library.addCopy(of: copy).name == "My Light Copy")

        var edited = copy
        edited[.keyText] = ThemeColor(hex: 0xFF0000)
        library.update(edited)
        #expect(library.theme(id: copy.id)?[.keyText].hexString == "#FF0000")
        // Presets can't change.
        var preset = KeyboardTheme.light
        preset.name = "Changed"
        library.update(preset)
        #expect(library.theme(id: "light")?.name == "Light")

        library.setThemeID(copy.id, isDark: true)
        library.setThemeID(copy.id, isDark: false)
        #expect(library.theme(isDark: true).id == copy.id)
        library.remove(id: copy.id)
        #expect(library.theme(isDark: true) == .amber)
        #expect(library.theme(isDark: false) == .amberLight)
        #expect(library.custom.count == 2)
    }

    @Test func missingThemeFallsBackToDefault() {
        var library = ThemeLibrary()
        library.lightThemeID = "gone"
        library.darkThemeID = "gone"
        #expect(library.theme(isDark: false) == .amberLight)
        #expect(library.theme(isDark: true) == .amber)
    }

    @Test func missingRoleFallsBackToDefault() throws {
        let json = ##"{"id":"x","name":"Old","colors":{"background":"#FFFFFF"}}"##
        let theme = try JSONDecoder().decode(KeyboardTheme.self, from: Data(json.utf8))
        #expect(theme[.background].hexString == "#FFFFFF")
        #expect(theme[.accent] == KeyboardTheme.amber[.accent])
    }

    @Test func storageRoundTrip() throws {
        let store = try makeStore()
        #expect(ThemeLibrary.load(from: store) == ThemeLibrary())
        var library = ThemeLibrary()
        let copy = library.addCopy(of: .dark)
        library.setThemeID(copy.id, isDark: true)
        library.setThemeID(KeyboardTheme.light.id, isDark: false)
        library.save(to: store)
        #expect(ThemeLibrary.load(from: store) == library)

        // The keyboard reads it from the shared file.
        let url = FileManager.default.temporaryDirectory.appending(path: "themes-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: url) }
        KeyboardSettings.writeSharedFile(from: store, to: url)
        let values = try #require(KeyboardSettings.sharedFileValues(at: url))
        #expect(ThemeLibrary.load(values: values) == library)
    }

    @Test func resettingSettingsKeepsThemes() throws {
        let store = try makeStore()
        var library = ThemeLibrary()
        library.addCopy(of: .amber)
        library.save(to: store)
        KeyboardSettings.defaults.save(to: store)
        #expect(ThemeLibrary.load(from: store) == library)
    }

    @Test func corruptDataGivesDefaults() throws {
        let store = try makeStore()
        store.set(Data("not json".utf8), forKey: KeyboardSettings.themesKey)
        #expect(ThemeLibrary.load(from: store) == ThemeLibrary())
    }

    /// User, 2026-11-19: every preset but three has Liquid Glass (Amber Light too since
    /// 2026-11-21); those three, and the user's own themes, paint their own background. Before
    /// iOS 26 no theme does (user, 2026-11-24).
    @Test func presetsUseLiquidGlassButThree() {
        let own: Set = ["solarizedLight", "solarizedDark", "highContrast"]
        let hasGlass = if #available(iOS 26.0, *) { true } else { false }
        for theme in KeyboardTheme.presets {
            #expect(theme.liquidGlass == !own.contains(theme.id), "\(theme.id)")
            #expect(theme.usesLiquidGlass == (theme.liquidGlass && hasGlass), "\(theme.id)")
            // See-through at 2 % with Liquid Glass, never fully clear: iOS drops touches on
            // clear pixels (2026-11-19).
            let alpha = theme.rootBackground.cgColor.alpha
            #expect(alpha > 0, "never fully clear: iOS drops touches there")
            #expect(theme.usesLiquidGlass ? alpha < 0.05 : alpha == 1)
            #expect((theme.surface == .clear) == theme.usesLiquidGlass)
        }
    }

    /// Liquid Glass per theme (user, 2026-11-24; one setting for the transparent background of
    /// 2026-11-19 and the see-through keys): on by default for most presets, switchable for any
    /// theme, kept in the library, copied with a theme; an older library without the choices
    /// still loads, and the background choice saved before carries over.
    @Test func liquidGlassIsAChoicePerTheme() throws {
        var library = ThemeLibrary()
        #expect(library.theme(id: "amber")?.liquidGlass == true)
        #expect(library.theme(id: "solarizedDark")?.liquidGlass == false)
        library.setLiquidGlass(false, themeID: "amber")
        library.setLiquidGlass(true, themeID: "solarizedDark")
        let copy = try library.addCopy(of: #require(library.theme(id: "solarizedDark")))
        let saved = try JSONDecoder().decode(ThemeLibrary.self, from: JSONEncoder().encode(library))
        #expect(saved == library)
        #expect(saved.theme(id: "amber")?.liquidGlass == false)
        #expect(saved.theme(id: "solarizedDark")?.liquidGlass == true)
        #expect(saved.theme(id: copy.id)?.liquidGlass == true, "a copy starts as its original")
        library.remove(id: copy.id)
        #expect(library.liquidGlass[copy.id] == nil)
        let old = try JSONDecoder().decode(
            ThemeLibrary.self, from: Data(#"{"custom":[],"lightThemeID":"light","darkThemeID":"nord"}"#.utf8)
        )
        #expect(old.lightThemeID == "light" && old.darkThemeID == "nord")
        #expect(old.theme(isDark: true).liquidGlass)
        // Saved with the two switches: the background's choice is the Liquid Glass choice.
        let twoSwitches = #"{"custom":[],"transparency":{"amber":false,"nord":true},"keyTransparency":{"nord":false},"#
            + #""lightThemeID":"amberLight","darkThemeID":"amber"}"#
        let merged = try JSONDecoder().decode(ThemeLibrary.self, from: Data(twoSwitches.utf8))
        #expect(merged.theme(id: "amber")?.liquidGlass == false)
        #expect(merged.theme(id: "nord")?.liquidGlass == true)
    }

    /// Glass keys on iOS 26 with Liquid Glass; solid keys without it, and always before iOS 26.
    @Test @MainActor func liquidGlassKeysAreGlassOnlyOnIOS26() {
        var theme = KeyboardTheme.amber
        theme.liquidGlass = true
        let key = KeyCapView(spec: KeySpec(.character("a")), theme: theme)
        key.frame = CGRect(x: 0, y: 0, width: 40, height: 46)
        key.layoutIfNeeded()
        var alpha: CGFloat = 0
        if #available(iOS 26.0, *) {
            #expect(key.backgroundColor == .clear || key.backgroundColor == nil, "glass, not a fill")
            #expect(key.subviews.contains { $0 is UIVisualEffectView })
        } else {
            #expect(!key.subviews.contains { $0 is UIVisualEffectView })
            key.backgroundColor?.getRed(nil, green: nil, blue: nil, alpha: &alpha)
            #expect(alpha == 1, "before iOS 26: solid keys")
        }
        theme.liquidGlass = false
        key.theme = theme
        #expect(!key.subviews.contains { $0 is UIVisualEffectView })
        key.backgroundColor?.getRed(nil, green: nil, blue: nil, alpha: &alpha)
        #expect(alpha == 1)
    }
}
