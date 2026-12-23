import Foundation
import Synchronization

private final class SharedBundleToken {}

public nonisolated enum KeyboardKitStrings {
    public static let baseBundle = Bundle(for: SharedBundleToken.self)
    private static let activeCode = Mutex<String?>(nil)

    public static func setActiveLanguage(_ language: KeyboardLanguage?) {
        activeCode.withLock { $0 = language?.uiLocalizationCode }
    }

    public static var locale: Locale {
        guard let code = activeCode.withLock({ $0 }) else { return .current }
        return Locale(identifier: code)
    }

    public static func localizedBundle(for base: Bundle) -> Bundle {
        guard let code = activeCode.withLock({ $0 }),
              let url = base.url(forResource: code, withExtension: "lproj"),
              let localized = Bundle(url: url)
        else {
            return base
        }
        return localized
    }

    public static var bundle: Bundle {
        localizedBundle(for: baseBundle)
    }
}
