import CursiveKeyboardKit
import Foundation

extension LanguagePackManager {
    static let systemLanguageBootstrapKey = "didBootstrapSystemLanguage"

    /// On a brand-new install, matches `Locale.preferredLanguages` to a supported
    /// `KeyboardLanguage`, downloads its Apple-hosted pack automatically if needed,
    /// and activates the language + default regional layout. Never overrides an
    /// existing user's stored language choice, and retries on a later launch if an
    /// initial download fails while offline.
    @discardableResult
    func bootstrapSystemLanguageIfNeeded(
        preferredLanguages: [String] = Locale.preferredLanguages,
        defaults: UserDefaults? = KeyboardSettings.sharedDefaults(),
        onActivated: (KeyboardLanguage) -> Void
    ) async -> Bool {
        if defaults?.bool(forKey: Self.systemLanguageBootstrapKey) == true {
            return false
        }
        if KeyboardSettings.hasStoredPrimaryLanguage(in: defaults) {
            defaults?.set(true, forKey: Self.systemLanguageBootstrapKey)
            return false
        }
        let target = KeyboardLanguage.bestMatch(for: preferredLanguages)
        if target.isBundled {
            defaults?.set(true, forKey: Self.systemLanguageBootstrapKey)
            onActivated(.enUS)
            return true
        }
        if isInstalled(target) {
            defaults?.set(true, forKey: Self.systemLanguageBootstrapKey)
            onActivated(target)
            return true
        }
        await download(target) { _ in }
        guard isInstalled(target) else { return false }
        defaults?.set(true, forKey: Self.systemLanguageBootstrapKey)
        onActivated(target)
        return true
    }

    static func activateBootstrappedLanguage(
        _ language: KeyboardLanguage,
        in settings: inout KeyboardSettings,
        defaults: UserDefaults? = KeyboardSettings.sharedDefaults(),
        sharedFileURL: URL? = KeyboardSettings.sharedFileURL(),
        updateActiveStrings: Bool = true
    ) {
        if updateActiveStrings {
            KeyboardKitStrings.setActiveLanguage(language)
        }
        settings.primaryLanguage = language
        settings.letterLayout = settings.layout(for: language)
        applyInstalled(language, to: &settings)
        settings.save(to: defaults)
        KeyboardSettings.writeSharedFile(from: defaults, to: sharedFileURL)
    }
}
