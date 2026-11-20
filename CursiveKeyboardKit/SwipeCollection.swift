import CoreGraphics
import Foundation

/// TEMPORARY: swipe collection for the 0.3 test builds (user, 2026-11-18: "Make sure it can log
/// what you need, including performance feedback"; to be removed in 0.3.1, when the keyboard
/// deletes the folder like `removeSwipeLearningData` does). Development builds only: the
/// keyboard never turns it on in a Release build, so TestFlight and App Store builds never
/// store swipes. See `docs/privacy.md` → "Swipe collection (development builds)".
///
/// One JSON object per line in `Application Support/SwipeCollection/swipes.jsonl`, inside the
/// keyboard's own container (excluded from backups, file protection until first unlock).
/// Copied off the phone with `devicectl device copy from` for analysis in `training/`.
/// Records are `Swipe` (what was swiped, how it was read, what it cost) and `Outcome` (what
/// the user did with the word afterwards), linked by `id`. Writes happen on a background queue.
public final nonisolated class SwipeCollection: @unchecked Sendable {
    public static let enabledKey = "swipeCollectionEnabled"
    static let countKey = "swipeCollectionCount"
    static let nextIDKey = "swipeCollectionNextID"
    static let startKey = "swipeCollectionStart"
    public static let folderName = "SwipeCollection"
    /// Collection stops (and the panel says so) once the file reaches this size: about 10,000
    /// swipes.
    public static let maxBytes = 48 << 20
    /// Context words kept before each swipe (user, 2026-11-18: "Word pair storage okay").
    public static let contextWords = 2

    public let fileURL: URL
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "net.willis936.cursive.swipe-collection", qos: .utility)
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    public init(
        base: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        defaults: UserDefaults = .standard
    ) {
        fileURL = base.appending(path: Self.folderName).appending(path: "swipes.jsonl")
        self.defaults = defaults
    }

    /// The panel's switch (keyboard-local defaults).
    public var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    /// Swipes stored so far.
    public var swipeCount: Int {
        defaults.integer(forKey: Self.countKey)
    }

    public var isFull: Bool {
        let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return size >= Self.maxBytes
    }

    /// Seconds since collection started (the first stored swipe), so records can be ordered
    /// and split into sessions without storing the date and time.
    public func elapsed(now: Date = Date()) -> Double {
        let start = defaults.double(forKey: Self.startKey)
        guard start > 0 else {
            defaults.set(now.timeIntervalSince1970, forKey: Self.startKey)
            return 0
        }
        return (now.timeIntervalSince1970 - start).rounded(toPlaces: 3)
    }

    /// A new swipe's id. Counted in memory and written to the defaults on the write queue:
    /// the write on every swipe sometimes held the main thread (item 19, 2026-11-19).
    public func nextID() -> Int {
        let id = (lastID ?? defaults.integer(forKey: Self.nextIDKey)) + 1
        lastID = id
        let defaults = defaults
        queue.async { defaults.set(id, forKey: Self.nextIDKey) }
        return id
    }

    private var lastID: Int?

    public func append(_ swipe: Swipe) {
        defaults.set(swipeCount + 1, forKey: Self.countKey)
        write(swipe)
    }

    public func append(_ outcome: Outcome) {
        write(outcome)
    }

    public func append(_ event: TouchEvent) {
        write(event)
    }

    /// Deletes everything collected, and the counters.
    public func delete() {
        lastID = nil
        queue.sync {}
        for key in [Self.countKey, Self.nextIDKey, Self.startKey] {
            defaults.removeObject(forKey: key)
        }
        let folder = fileURL.deletingLastPathComponent()
        queue.sync { try? FileManager.default.removeItem(at: folder) }
    }

    /// Waits for pending writes (tests).
    public func flush() {
        queue.sync {}
    }

    /// Encoded on the write queue, not the caller's (the main thread): a swipe's JSON took the
    /// keyboard's time in development builds (2026-11-19).
    private func write(_ record: some Encodable & Sendable) {
        let url = fileURL
        queue.async { [self] in
            guard var line = try? encoder.encode(record) else { return }
            line.append(0x0A)
            let manager = FileManager.default
            if !manager.fileExists(atPath: url.path) {
                var folder = url.deletingLastPathComponent()
                try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? folder.setResourceValues(values)
                manager.createFile(
                    atPath: url.path, contents: nil,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
                )
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }
}

// MARK: - Records

public extension SwipeCollection {
    /// One swipe as the keyboard read it.
    struct Swipe: Codable, Equatable, Sendable {
        public var type = "swipe"
        public var id: Int
        /// Seconds since collection started.
        public var t: Double
        /// App version and build.
        public var build: String
        /// Letter layout (`LetterLayout.rawValue`), and how the keys were shown.
        public var layout: String
        public var split: Bool
        public var twoThumbs: Bool
        /// The key area in points.
        public var width: Double
        public var height: Double
        /// Letter keys: label and frame (x, y, w, h), normalised like the path.
        public var keys: [Key]
        /// The path the decoder read: x, y (0…1 of the key area), t (s since the finger landed).
        public var points: [[Double]]
        /// Up to `contextWords` words before the swipe in its sentence, oldest first.
        public var context: [String]
        /// The swipe starts a sentence (no words before it).
        public var sentenceStart: Bool
        /// The swipe right before, when its word is the word before this one (for pairs).
        public var previous: Int?
        /// asIs, capitalized or upper.
        public var casing: String
        /// The search's candidates with their score parts, best first.
        public var candidates: [Candidate]
        /// The context weight α the candidates were ranked with.
        public var alpha: Double
        /// What the bar showed (after words turned off in the app), and what went in.
        public var shown: [String]
        public var inserted: String
        /// Retried after deleting the same word (`noteReswipe`): the runner-up went in.
        public var passedOver: Bool
        public var timing: Timing
        public var device: Device

        public init(
            id: Int, t: Double, build: String, layout: String, split: Bool, twoThumbs: Bool,
            width: Double, height: Double, keys: [Key], points: [[Double]], context: [String],
            sentenceStart: Bool, previous: Int?, casing: String, candidates: [Candidate], alpha: Double,
            shown: [String], inserted: String, passedOver: Bool, timing: Timing, device: Device
        ) {
            self.id = id
            self.t = t
            self.build = build
            self.layout = layout
            self.split = split
            self.twoThumbs = twoThumbs
            self.width = width
            self.height = height
            self.keys = keys
            self.points = points
            self.context = context
            self.sentenceStart = sentenceStart
            self.previous = previous
            self.casing = casing
            self.candidates = candidates
            self.alpha = alpha
            self.shown = shown
            self.inserted = inserted
            self.passedOver = passedOver
            self.timing = timing
            self.device = device
        }
    }

    struct Key: Codable, Equatable, Sendable {
        public var label: String
        public var frame: [Double]

        public init(_ key: SwipeKey) {
            label = key.label
            frame = [key.frame.minX, key.frame.minY, key.frame.width, key.frame.height]
                .map { Double($0).rounded(toPlaces: 5) }
        }
    }

    /// A candidate's score parts: score = base + alpha · lm, base = the search's score
    /// (CTC, frequency, length) plus learned boosts and demotions.
    struct Candidate: Codable, Equatable, Sendable {
        public var word: String
        public var frequency: Int
        public var keyLength: Int
        public var ctc: Double
        public var base: Double
        /// The template term, included in `base` (nil: a letter without a key).
        public var template: Double?
        /// `ContextScore.swipeScore` of the context model's log probability (nil: no context model).
        /// Named for its JSON key, which `cursive_train.collected` reads.
        public var lm: Double? // swiftlint:disable:this identifier_name
        public var score: Double

        public init(
            word: String, frequency: Int, keyLength: Int, ctc: Double, base: Double, template: Double? = nil,
            lm: Double?, score: Double // swiftlint:disable:this identifier_name
        ) {
            self.template = template.map { $0.rounded(toPlaces: 4) }
            self.word = word
            self.frequency = frequency
            self.keyLength = keyLength
            self.ctc = ctc.rounded(toPlaces: 4)
            self.base = base.rounded(toPlaces: 4)
            self.lm = lm.map { $0.rounded(toPlaces: 4) }
            self.score = score.rounded(toPlaces: 4)
        }
    }

    /// Milliseconds, and the live previews and touch delivery during the swipe.
    struct Timing: Codable, Equatable, Sendable {
        public var preprocess: Double
        public var inference: Double
        public var search: Double
        public var context: Double
        /// From the finger lifting to the word being in the text and the bar updated.
        public var liftToText: Double
        public var previews: Int
        public var previewTotal: Double
        public var previewMax: Double
        /// Touch samples in the path, and the longest gap between touch deliveries to the
        /// keyboard while swiping, with how many gaps exceeded 25 ms (three frames at
        /// 120 Hz): the main thread was busy, so the trail stuttered.
        public var touchSamples: Int
        public var deliveryMaxGap: Double
        public var deliveryLongGaps: Int
        /// Where `liftToText` went, in ms: wait, decode, toMain, insert, after (see
        /// `KeyboardViewController.liftStages`). `liftToText` is their sum.
        public var stages: [String: Double]?

        public init(
            preprocess: Double, inference: Double, search: Double, context: Double, liftToText: Double,
            previews: Int, previewTotal: Double, previewMax: Double,
            touchSamples: Int, deliveryMaxGap: Double, deliveryLongGaps: Int, stages: [String: Double]? = nil
        ) {
            self.stages = stages
            self.preprocess = preprocess.rounded(toPlaces: 3)
            self.inference = inference.rounded(toPlaces: 3)
            self.search = search.rounded(toPlaces: 3)
            self.context = context.rounded(toPlaces: 3)
            self.liftToText = liftToText.rounded(toPlaces: 3)
            self.previews = previews
            self.previewTotal = previewTotal.rounded(toPlaces: 3)
            self.previewMax = previewMax.rounded(toPlaces: 3)
            self.touchSamples = touchSamples
            self.deliveryMaxGap = deliveryMaxGap.rounded(toPlaces: 3)
            self.deliveryLongGaps = deliveryLongGaps
        }
    }

    /// Memory and heat when the swipe was read.
    struct Device: Codable, Equatable, Sendable {
        public var footprintMB: Double
        public var availableMB: Double
        /// `ProcessInfo.ThermalState.rawValue`: 0 nominal … 3 critical.
        public var thermal: Int
        public var lowPower: Bool
        #if DEBUG
            /// The footprint's parts, at most once a minute (`MemoryParts`; never in Release).
            public var memory: MemoryParts?
        #endif

        public init(footprintMB: Double, availableMB: Double, thermal: Int, lowPower: Bool) {
            self.footprintMB = footprintMB.rounded(toPlaces: 1)
            self.availableMB = availableMB.rounded(toPlaces: 1)
            self.thermal = thermal
            self.lowPower = lowPower
        }

        public static func now() -> Device {
            var device = Device(
                footprintMB: MemoryFootprint.megabytes(), availableMB: MemoryFootprint.availableMegabytes(),
                thermal: ProcessInfo.processInfo.thermalState.rawValue,
                lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled
            )
            #if DEBUG
                device.memory = MemoryParts.sampleIfDue()
            #endif
            return device
        }
    }

    /// A touch iOS cancelled, or one whose end never reached the keyboard (user report,
    /// 2026-11-19: swipes that did nothing). No positions or words: how long, how far, and
    /// the class names of the gesture recognizers involved.
    struct TouchEvent: Codable, Equatable, Sendable {
        public var type = "touch"
        public var t: Double
        /// "cancelled" or "stale".
        public var kind: String
        public var duration: Double
        public var distance: Double?
        public var swiping: Bool?
        public var recognizers: [String]?

        public init(
            t: Double, kind: String, duration: Double, distance: Double? = nil, swiping: Bool? = nil,
            recognizers: [String]? = nil
        ) {
            self.t = t
            self.kind = kind
            self.duration = duration
            self.distance = distance
            self.swiping = swiping
            self.recognizers = recognizers
        }
    }

    /// What happened to a swiped word.
    struct Outcome: Codable, Equatable, Sendable {
        public var type = "outcome"
        public var id: Int
        public var t: Double
        public var kind: OutcomeKind
        public var word: String?
        public var offered: Bool?

        public init(id: Int, t: Double, kind: OutcomeKind, word: String? = nil, offered: Bool? = nil) {
            self.id = id
            self.t = t
            self.kind = kind
            self.word = word
            self.offered = offered
        }
    }

    enum OutcomeKind: String, Codable, Sendable {
        /// Replaced by an alternative from the bar (`word`).
        case pick
        /// Deleted with one backspace right after the swipe.
        case delete
        /// Typed over (`word`: what replaced it; `offered`: the swipe had offered it).
        case correct
        /// Kept: the next word was finished with this one unchanged (`word`).
        case kept
        /// Changed by the next swipe (pair decoding) to `word`.
        case revised
        /// That change was undone (backspace right after).
        case unrevised
    }
}

extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (self * scale).rounded() / scale
    }
}
