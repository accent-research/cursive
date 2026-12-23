import Foundation
import Synchronization

private final class SharedBundleToken {}

public nonisolated enum KeyboardKitStrings {
    public static let baseBundle = Bundle(for: SharedBundleToken.self)
    private static let globalCode = Mutex<String?>(nil)
    @TaskLocal private static var taskCode: String??

    private static var currentCode: String? {
        taskCode ?? globalCode.withLock { $0 }
    }

    public static func setActiveLanguage(_ language: KeyboardLanguage?) {
        globalCode.withLock { $0 = language?.uiLocalizationCode }
    }

    public static func withActiveLanguage<T>(
        _ language: KeyboardLanguage?,
        operation: () throws -> T
    ) rethrows -> T {
        try $taskCode.withValue(.some(language?.uiLocalizationCode), operation: operation)
    }

    public static var locale: Locale {
        guard let code = currentCode else { return .current }
        return Locale(identifier: code)
    }

    public static func localizedBundle(for base: Bundle) -> Bundle {
        guard let code = currentCode,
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
