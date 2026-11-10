import Foundation

/// Opt-in, on-device log of the user's own swipes, kept as a personal test set for the
/// decoder (`docs/design-notes.md` → swipe engine plan).
///
/// Everything stays in the keyboard's own container: the on/off setting lives in the
/// extension's standard `UserDefaults` and the log in its Application Support folder. The
/// container app can't see either, nothing is backed up, and nothing leaves the device.
/// Off by default. Callers must not log from sensitive fields (see private mode in
/// `docs/requirements.md`).
public nonisolated struct SwipeLog {
    /// One line of the log (JSON Lines: one entry per line).
    public struct Entry: Codable, Equatable, Sendable {
        public var date: Date
        public var path: SwipePath
        /// What the decoder offered, best first.
        public var candidates: [String]

        public init(date: Date, path: SwipePath, candidates: [String]) {
            self.date = date
            self.path = path
            self.candidates = candidates
        }
    }

    public static let enabledKey = "swipeLoggingEnabled"
    /// The log stops growing at this size; clear it to record more.
    public static let maxBytes = 5_000_000

    public let fileURL: URL
    private let defaults: UserDefaults

    /// `directory` and `defaults` are for tests; the keyboard uses its own container.
    public init(directory: URL? = nil, defaults: UserDefaults = .standard) {
        let base = directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        fileURL = base.appending(path: "SwipeLog/swipes.jsonl")
        self.defaults = defaults
    }

    public var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    /// Appends an entry. Errors are swallowed: logging must never get in the way of typing.
    public func append(_ entry: Entry) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        let manager = FileManager.default
        do {
            if !manager.fileExists(atPath: fileURL.path) {
                try createFile()
            }
            let size = (try? manager.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0
            guard size + line.count <= Self.maxBytes else { return }
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } catch {
            return
        }
    }

    /// Every entry in the log, oldest first. Lines that don't parse are skipped.
    public func entries() -> [Entry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(Entry.self, from: $0) }
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func createFile() throws {
        let manager = FileManager.default
        var folder = fileURL.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        guard manager.createFile(
            atPath: fileURL.path,
            contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
