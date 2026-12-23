import Foundation

private final class SharedBundleToken {}

public nonisolated enum KeyboardKitStrings {
    public static let bundle = Bundle(for: SharedBundleToken.self)
}
