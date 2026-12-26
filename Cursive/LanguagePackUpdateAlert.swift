import CursiveKeyboardKit
import SwiftUI

@MainActor
private struct LanguagePackUpdatePromptModifier: ViewModifier {
    @Binding var settings: KeyboardSettings
    let manager: LanguagePackManager
    @State private var promptedLanguages: Set<KeyboardLanguage> = []
    @State private var pendingAlertLanguages: [KeyboardLanguage] = []
    @State private var isShowingAlert = false

    func body(content: Content) -> some View {
        content
            .task {
                guard !UITestHook.isActive else { return }
                await manager.bootstrapSystemLanguageIfNeeded { language in
                    LanguagePackManager.activateBootstrappedLanguage(language, in: &settings)
                }
                let updates = await manager.checkForUpdates()
                let unprompted = updates.filter { !promptedLanguages.contains($0) }
                guard !unprompted.isEmpty else { return }
                promptedLanguages.formUnion(updates)
                pendingAlertLanguages = updates
                isShowingAlert = true
            }
            .alert(
                String(localized: "Language pack updates available", bundle: AppStrings.bundle),
                isPresented: $isShowingAlert
            ) {
                if pendingAlertLanguages.count > 1 {
                    Button(String(localized: "Update all", bundle: AppStrings.bundle)) {
                        Task { await manager.updateAll() }
                    }
                } else {
                    Button(String(localized: "Update", bundle: AppStrings.bundle)) {
                        Task { await manager.updateAll() }
                    }
                }
                Button(String(localized: "Not now", bundle: AppStrings.bundle), role: .cancel) {}
            } message: {
                let names = ListFormatter.localizedString(byJoining: pendingAlertLanguages.map(\.title))
                Text(String(localized: "Updates are available for \(names).", bundle: AppStrings.bundle))
            }
    }
}

extension View {
    func languagePackUpdatePrompt(
        settings: Binding<KeyboardSettings>,
        manager: LanguagePackManager
    ) -> some View {
        modifier(LanguagePackUpdatePromptModifier(settings: settings, manager: manager))
    }
}
