import Foundation

/// Non-trait iOS display accessibility flags synced one-way from the container app into the
/// App Group (`system-accessibility.json`) so a `RequestsOpenAccess = NO` keyboard extension
/// stays in sync with system Settings without relying on XPC-blocked `UIAccessibility` globals.
public nonisolated struct SystemAccessibility: Codable, Equatable, Sendable {
    public var reduceMotion: Bool
    public var differentiateWithoutColor: Bool
    public var buttonShapes: Bool
    public var reduceTransparency: Bool
    public var darkerSystemColors: Bool

    public static let fileName = "system-accessibility.json"
    public static var defaultURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: KeyboardSettings.appGroupID)?
            .appending(path: fileName)
    }

    public init(
        reduceMotion: Bool = false,
        differentiateWithoutColor: Bool = false,
        buttonShapes: Bool = false,
        reduceTransparency: Bool = false,
        darkerSystemColors: Bool = false
    ) {
        self.reduceMotion = reduceMotion
        self.differentiateWithoutColor = differentiateWithoutColor
        self.buttonShapes = buttonShapes
        self.reduceTransparency = reduceTransparency
        self.darkerSystemColors = darkerSystemColors
    }

    /// Reads the last written snapshot from `url`, returning `nil` if missing or invalid.
    public static func read(from url: URL? = defaultURL) -> SystemAccessibility? {
        guard let url,
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(SystemAccessibility.self, from: data)
        else { return nil }
        return snapshot
    }

    /// File modification timestamp used to skip re-reading unchanged snapshots.
    public static func modified(at url: URL? = defaultURL) -> Date? {
        guard let url else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Atomically writes `snapshot` to `url` only when it differs from what is already on disk.
    @discardableResult
    public static func writeIfChanged(_ snapshot: SystemAccessibility, to url: URL? = defaultURL) -> Bool {
        guard let url else { return false }
        if read(from: url) == snapshot {
            return false
        }
        guard let data = try? JSONEncoder().encode(snapshot) else { return false }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
