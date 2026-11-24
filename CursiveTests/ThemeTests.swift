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

    /// User, 2026-11-19: every preset but three shows Apple's keyboard background (Amber Light
    /// too since 2026-11-21); those three, and the user's own themes, paint their own.
    @Test func presetsMatchTheSystemBackgroundButThree() {
        let own: Set = ["solarizedLight", "solarizedDark", "highContrast"]
        for theme in KeyboardTheme.presets {
            #expect(theme.transparentBackground == !own.contains(theme.id), "\(theme.id)")
            // See-through at 2 % with Apple's background, never fully clear: iOS drops touches
            // on clear pixels (2026-11-19).
            let alpha = theme.rootBackground.cgColor.alpha
            #expect(alpha > 0, "never fully clear: iOS drops touches there")
            #expect(theme.transparentBackground ? alpha < 0.05 : alpha == 1)
            #expect((theme.surface == .clear) == theme.transparentBackground)
        }
    }

    /// A transparent background per theme (user, 2026-11-19): on by default for most presets,
    /// switchable for any theme, kept in the library, copied with a theme, and an older
    /// library without the choices still loads.
    @Test func transparencyIsAChoicePerTheme() throws {
        var library = ThemeLibrary()
        #expect(library.theme(id: "amber")?.transparentBackground == true)
        #expect(library.theme(id: "solarizedDark")?.transparentBackground == false)
        library.setTransparent(false, themeID: "amber")
        library.setTransparent(true, themeID: "solarizedDark")
        let copy = try library.addCopy(of: #require(library.theme(id: "solarizedDark")))
        let saved = try JSONDecoder().decode(ThemeLibrary.self, from: JSONEncoder().encode(library))
        #expect(saved.theme(id: "amber")?.transparentBackground == false)
        #expect(saved.theme(id: "solarizedDark")?.transparentBackground == true)
        #expect(saved.theme(id: copy.id)?.transparentBackground == true, "a copy starts as its original")
        library.remove(id: copy.id)
        #expect(library.transparency[copy.id] == nil)
        let old = try JSONDecoder().decode(
            ThemeLibrary.self, from: Data(#"{"custom":[],"lightThemeID":"light","darkThemeID":"nord"}"#.utf8)
        )
        #expect(old.lightThemeID == "light" && old.darkThemeID == "nord")
        #expect(old.theme(isDark: true).transparentBackground)
    }
}

/// See-through keys (user, 2026-11-24): a choice per theme next to Apple's background, on by
/// default where the background is.
extension ThemeTests {
    @Test func seeThroughKeysDefaultWithTheBackgroundAndAreKeptPerTheme() throws {
        for theme in KeyboardTheme.presets {
            #expect(theme.transparentKeys == theme.transparentBackground, "\(theme.id)")
        }
        var library = ThemeLibrary()
        #expect(library.theme(id: "amber")?.transparentKeys == true)
        library.setTransparentKeys(false, themeID: "amber")
        #expect(library.theme(id: "amber")?.transparentKeys == false)
        #expect(library.theme(id: "amber")?.transparentBackground == true, "the background is its own choice")
        let copy = library.addCopy(of: try #require(library.theme(id: "amber")))
        #expect(library.theme(id: copy.id)?.transparentKeys == false, "a copy starts as its original")
        let data = try JSONEncoder().encode(library)
        #expect(try JSONDecoder().decode(ThemeLibrary.self, from: data) == library)
        // Settings saved before the choice existed load with the defaults.
        let old = #"{"custom":[],"transparency":{},"lightThemeID":"amberLight","darkThemeID":"amber"}"#
        let loaded = try JSONDecoder().decode(ThemeLibrary.self, from: Data(old.utf8))
        #expect(loaded.theme(id: "amber")?.transparentKeys == true)
    }

    @Test @MainActor func seeThroughKeysLetTheBackgroundShowThrough() {
        var theme = KeyboardTheme.amber
        theme.transparentKeys = true
        let key = KeyCapView(spec: KeySpec(.character("a")), theme: theme)
        key.frame = CGRect(x: 0, y: 0, width: 40, height: 46)
        key.layoutIfNeeded()
        if #available(iOS 26.0, *) {
            #expect(key.backgroundColor == .clear || key.backgroundColor == nil, "glass, not a fill")
            #expect(key.subviews.contains { $0 is UIVisualEffectView })
        } else {
            var alpha: CGFloat = 0
            key.backgroundColor?.getRed(nil, green: nil, blue: nil, alpha: &alpha)
            #expect(alpha < 1, "iOS 18: a translucent fill")
        }
        theme.transparentKeys = false
        key.theme = theme
        #expect(!key.subviews.contains { $0 is UIVisualEffectView })
        var alpha: CGFloat = 0
        key.backgroundColor?.getRed(nil, green: nil, blue: nil, alpha: &alpha)
        #expect(alpha == 1)
    }

    /// The development switch for measuring glass on the phone (2026-11-24): per-key glass,
    /// the keys in one glass container, or solid keys; touches reach the keys in each.
    @Test(arguments: KeyGlassMode.allCases) @MainActor
    func keyGlassModesKeepTheKeysWorking(_ mode: KeyGlassMode) {
        var theme = KeyboardTheme.amber
        theme.transparentKeys = true
        let view = KeyboardView(theme: theme)
        view.keyGlassMode = mode
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 216)
        view.layoutIfNeeded()
        let keys = Array(view.keyViews.joined())
        #expect(!keys.isEmpty)
        let glassKeys = keys.filter { $0.subviews.contains { $0 is UIVisualEffectView } }
        if #available(iOS 26.0, *) {
            #expect(glassKeys.isEmpty == (mode == .solid))
            #expect((view.glassContainer != nil) == (mode == .container))
            if let container = view.glassContainer {
                #expect(keys.allSatisfy { $0.superview === container.contentView })
                #expect(container.frame == view.bounds)
                #expect(!container.isUserInteractionEnabled)
            }
        }
        let a = keys.first { $0.spec.action == .character("a") }
        let point = CGPoint(x: a?.frame.midX ?? 0, y: a?.frame.midY ?? 0)
        #expect(view.key(at: point) === a)
        #expect(view.hitTest(point, with: nil) === view, "touches go to the keyboard view")
        view.keyGlassMode = .perKey
        #expect(view.glassContainer == nil)
        #expect(view.keyViews.joined().allSatisfy { $0.superview === view })
    }
}
