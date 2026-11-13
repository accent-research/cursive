import Foundation

/// Where "Adapt to my swiping" keeps its data: the confirmed swipes (`SwipeSample`, JSON
/// Lines) and the tuning computed from them (`SwipeTuner.Result`). Replaces the old swipe
/// log, which was its unlabelled predecessor.
///
/// The files stay in the keyboard's own container (Application Support/SwipeLearning,
/// excluded from backups), which the container app can't see; nothing leaves the device.
/// The on/off switch is the app's "Adapt to my swiping" (`KeyboardSettings.swipeTuningEnabled`).
///
/// One store per letter layout (2026-11-13): a layout's swipes, tuning and calibration only
/// fit that layout. QWERTY's files are in the SwipeLearning folder itself (where they were
/// before layouts), each other layout's in a subfolder named after it; each has its own
/// `capacity`.
/// Callers must not record in private mode or sensitive fields. See `docs/privacy.md`.
public nonisolated struct SwipeSampleStore: @unchecked Sendable {
    /// Samples kept (a few KB each). Past `capacity` + 10% the oldest are dropped.
    public static let capacity = 1000
    static let pruneThreshold = capacity + capacity / 10

    public let folder: URL
    /// The SwipeLearning folder: QWERTY's files, and every other layout's subfolder.
    public let root: URL
    public let layout: LetterLayout
    private let base: URL
    public var samplesURL: URL {
        folder.appending(path: "samples.jsonl")
    }

    public var tuningURL: URL {
        folder.appending(path: "tuning.json")
    }

    /// Step 2: touch calibration (`SwipePersonalizer.Outcome`).
    public var adaptationURL: URL {
        folder.appending(path: "adaptation.json")
    }

    private let defaults: UserDefaults
    /// The old swipe log (removed 2026-11-11); deleted on first use of this store.
    private let legacyLogFolder: URL

    /// `directory` and `defaults` are for tests; the keyboard uses its own container.
    public init(directory: URL? = nil, defaults: UserDefaults = .standard, layout: LetterLayout = .qwerty) {
        let base = directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.base = base
        self.layout = layout
        root = base.appending(path: "SwipeLearning")
        folder = layout == .qwerty ? root : root.appending(path: layout.rawValue)
        legacyLogFolder = base.appending(path: "SwipeLog")
        self.defaults = defaults
    }

    /// The same place's store for another layout.
    public func forLayout(_ layout: LetterLayout) -> SwipeSampleStore {
        SwipeSampleStore(directory: base, defaults: defaults, layout: layout)
    }

    /// Swipes kept for each layout that has any.
    public func countsByLayout() -> [LetterLayout: Int] {
        var counts: [LetterLayout: Int] = [:]
        for layout in LetterLayout.allCases {
            let count = forLayout(layout).lineCount()
            if count > 0 {
                counts[layout] = count
            }
        }
        return counts
    }

    /// Deletes what the old swipe log left behind (shapes recorded while "Log my swipes"
    /// was on): it had no labels, so it's no use for learning, and nothing else shows it.
    /// Also drops the keyboard-side switch this feature had for a day (2026-11-11).
    public func removeLegacySwipeLog() {
        defaults.removeObject(forKey: "swipeLoggingEnabled")
        defaults.removeObject(forKey: "learnFromSwipesEnabled")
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
        return Self.decodeLines(data)
    }

    /// Samples from JSON Lines data; lines that don't parse are skipped.
    public static func decodeLines(_ data: Data) -> [SwipeSample] {
        data.split(separator: 0x0A).compactMap { try? decoder.decode(SwipeSample.self, from: $0) }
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

    public func adaptation() -> SwipePersonalizer.Outcome? {
        guard let data = try? Data(contentsOf: adaptationURL) else { return nil }
        return try? Self.decoder.decode(SwipePersonalizer.Outcome.self, from: data)
    }

    public func saveAdaptation(_ outcome: SwipePersonalizer.Outcome) {
        guard let data = try? Self.encoder.encode(outcome) else { return }
        try? createFolder()
        try? write(data, to: adaptationURL)
    }

    /// Deletes this layout's samples, tuning and adaptation (QWERTY's leave the other
    /// layouts' subfolders alone).
    public func deleteAll() {
        if layout == .qwerty {
            for url in [samplesURL, tuningURL, adaptationURL] {
                try? FileManager.default.removeItem(at: url)
            }
        } else {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Deletes every layout's swipes and tuning.
    public func deleteAllLayouts() {
        try? FileManager.default.removeItem(at: root)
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
