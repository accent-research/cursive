import SwiftUI

@main
struct CursiveApp: App {
    init() {
        UITestHook.applySettings()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
