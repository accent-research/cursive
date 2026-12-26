import CursiveKeyboardKit
import SwiftUI

nonisolated enum AppStrings {
    static var bundle: Bundle { KeyboardKitStrings.localizedBundle(for: .main) }
}

@main
struct CursiveApp: App {
    init() {
        UITestHook.applySettings()
        let store = KeyboardSettings.sharedDefaults()
        let loaded = KeyboardSettings.load(from: store)
        let initialUI = UITestHook.isActive
            ? loaded.primaryLanguage
            : KeyboardSettings.effectiveUILanguage(settings: loaded, in: store)
        KeyboardKitStrings.setActiveLanguage(initialUI)
        SystemAccessibility.syncCurrent()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
