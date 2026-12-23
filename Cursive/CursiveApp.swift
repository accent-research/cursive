import CursiveKeyboardKit
import SwiftUI

nonisolated enum AppStrings {
    static var bundle: Bundle { KeyboardKitStrings.localizedBundle(for: .main) }
}

@main
struct CursiveApp: App {
    init() {
        UITestHook.applySettings()
        KeyboardKitStrings.setActiveLanguage(KeyboardSettings.load().primaryLanguage)
        SystemAccessibility.syncCurrent()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
