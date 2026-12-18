import CursiveKeyboardKit
import SwiftUI

@main
struct CursiveApp: App {
    init() {
        UITestHook.applySettings()
        SystemAccessibility.syncCurrent()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
