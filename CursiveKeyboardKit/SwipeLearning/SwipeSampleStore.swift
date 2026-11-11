import Foundation

/// Where "Learn from my swipes" keeps its data: the confirmed swipes (`SwipeSample`, JSON
/// Lines) and the tuning computed from them (`SwipeTuner.Result`). Replaces the old swipe
/// log, which was its unlabelled predecessor.
///
/// Everything stays in the keyboard's own container: the on/off setting in the extension's
/// standard `UserDefaults`, the files in Application Support/SwipeLearning, excluded from
/// backups. The container app can't see either, and nothing leaves the device. Off by
/// default. Callers must not record in private mode or sensitive fields. See `docs/privacy.md`.
public nonisolated struct SwipeSampleStore: @unchecked Sendable {
    public static let enabledKey = "learnFromSwipesEnabled"
    /// Samples kept (a few KB each). Past `capacity` + 10% the oldest are dropped.
    public static let capacity = 1000
    static let pruneThreshold = capacity + capacity / 10

    public let folder: URL
    public var samplesURL: URL {
        folder.appending(path: "samples.jsonl")
    }

    public var tuningURL: URL {
        folder.appending(path: "tuning.json")
    }

    private let defaults: UserDefaults
    /// The old swipe log (removed 2026-11-11); deleted on first use of this store.
    private let legacyLogFolder: URL

    /// `directory` and `defaults` are for tests; the keyboard uses its own container.
    public init(directory: URL? = nil, defaults: UserDefaults = .standard) {
        let base = directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = base.appending(path: "SwipeLearning")
        legacyLogFolder = base.appending(path: "SwipeLog")
        self.defaults = defaults
    }

    public var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    /// Deletes what the old swipe log left behind (shapes recorded while "Log my swipes"
    /// was on): it had no labels, so it's no use for learning, and nothing else shows it.
    public func removeLegacySwipeLog() {
        defaults.removeObject(forKey: "swipeLoggingEnabled")
        if FileManager.default.fileExists(atPath: legacyLogFolder.path) {
            try? FileManager.default.removeItem(at: legacyLogFolder)
        }
    }

    /// Appends a sample, dropping the oldest once the store is well over capacity, and
    /// returns how many are stored. Pass `count` (stored before this one) if known, to save
    /// reading the file. Errors are swallowed: learning must never get in the way of typing.
    @discardableResult
    public func append(_ sample: SwipeSample, count: Int? = nil) -> Int {
        let before = count ?? lineCount()
        guard var line = try? Self.encoder.encode(sample) else { return before }
        line.append(0x0A)
        do {
            if !FileManager.default.fileExists(atPath: samplesURL.path) {
                try createFolder()
                try write(Data(), to: samplesURL)
            }
            let handle = try FileHandle(forWritingTo: samplesURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
            try handle.close()
        } catch {
            return before
        }
        guard before + 1 > Self.pruneThreshold else { return before + 1 }
        do {
            let kept = samples().suffix(Self.capacity)
            let data = kept.compactMap { try? Self.encoder.encode($0) }.reduce(into: Data()) {
                $0.append($1)
                $0.append(0x0A)
            }
            try write(data, to: samplesURL)
            return kept.count
        } catch {
            return lineCount()
        }
    }

    /// Every sample, oldest first. Lines that don't parse are skipped.
    public func samples() -> [SwipeSample] {
        guard let data = try? Data(contentsOf: samplesURL) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? Self.decoder.decode(SwipeSample.self, from: $0) }
    }

    /// Samples stored (counts lines without parsing them).
    public func lineCount() -> Int {
        guard let data = try? Data(contentsOf: samplesURL) else { return 0 }
        return data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    public func tuning() -> SwipeTuner.Result? {
        guard let data = try? Data(contentsOf: tuningURL) else { return nil }
        return try? Self.decoder.decode(SwipeTuner.Result.self, from: data)
    }

    public func saveTuning(_ result: SwipeTuner.Result) {
        guard let data = try? Self.encoder.encode(result) else { return }
        try? createFolder()
        try? write(data, to: tuningURL)
    }

    /// Deletes the samples and the tuning.
    public func deleteAll() {
        try? FileManager.default.removeItem(at: folder)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func createFolder() throws {
        var url = folder
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
