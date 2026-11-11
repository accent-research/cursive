import Foundation

/// The allowed range, default, and stored resolution of one numeric setting.
public nonisolated struct NumericSettingSpec: Sendable {
    public let key: String
    public let range: ClosedRange<Double>
    public let defaultValue: Double
    /// Values are rounded to this step, so slider steps don't drift and `== .defaults` works.
    public let resolution: Double

    public func normalize(_ value: Double) -> Double {
        guard value.isFinite else { return defaultValue }
        let rounded = (value / resolution).rounded() * resolution
        return min(max(rounded, range.lowerBound), range.upperBound)
    }
}

/// User settings shared through the App Group. Compiled into both targets.
///
/// Data flows one way: the container app writes, the keyboard only reads. With Full Access
/// off the keyboard can read the App Group but writes fail (see `docs/decisions.md`), so the
/// keyboard must never call `save(to:)`.
///
/// Ranges and defaults follow `docs/requirements.md` (Key repeat, Long press).
public nonisolated struct KeyboardSettings: Equatable, Sendable {
    public static let appGroupID = "group.net.willis936.cursive"

    // MARK: Specs

    /// Seconds a key is held before it starts repeating.
    public static let keyRepeatDelaySpec = NumericSettingSpec(
        key: "keyRepeatDelay", range: 0.1 ... 1.0, defaultValue: 0.2, resolution: 0.01
    )
    /// Characters deleted per second once repeating.
    public static let keyRepeatRateSpec = NumericSettingSpec(
        key: "keyRepeatRate", range: 5 ... 40, defaultValue: 25, resolution: 1
    )
    /// Seconds of repeating characters before backspace switches to whole words.
    public static let wordDeleteDelaySpec = NumericSettingSpec(
        key: "wordDeleteDelay", range: 0.2 ... 3.0, defaultValue: 1.0, resolution: 0.01
    )
    /// Words deleted per second when word mode starts.
    public static let wordDeleteStartRateSpec = NumericSettingSpec(
        key: "wordDeleteStartRate", range: 1 ... 20, defaultValue: 5, resolution: 1
    )
    /// How fast the word rate rises, in words per second, per second.
    public static let wordDeleteAccelerationSpec = NumericSettingSpec(
        key: "wordDeleteAcceleration", range: 0 ... 30, defaultValue: 5, resolution: 1
    )
    /// Fastest word rate. If set below the start rate, the start rate wins.
    public static let wordDeleteMaxRateSpec = NumericSettingSpec(
        key: "wordDeleteMaxRate", range: 1 ... 30, defaultValue: 15, resolution: 1
    )
    /// Seconds a key is held, without moving, before a pop-up opens or the space bar
    /// turns into a cursor pad.
    public static let longPressDelaySpec = NumericSettingSpec(
        key: "longPressDelay", range: 0.15 ... 1.0, defaultValue: 0.3, resolution: 0.01
    )
    /// Space-bar cursor speed as a multiple of the base speed (one character per 9 pt).
    public static let spaceCursorSpeedSpec = NumericSettingSpec(
        key: "spaceCursorSpeed", range: 0.25 ... 4.0, defaultValue: 1.0, resolution: 0.05
    )

    /// Uses within a day before a word that looks like a typo of a common word is learned
    /// (see `LearnedWords.nearMissUses`).
    public static let typoUsesPerDaySpec = NumericSettingSpec(
        key: "typoUsesPerDay", range: 2 ... 10, defaultValue: 4, resolution: 1
    )

    public static let allNumericSpecs = [
        keyRepeatDelaySpec, keyRepeatRateSpec, wordDeleteDelaySpec, wordDeleteStartRateSpec,
        wordDeleteAccelerationSpec, wordDeleteMaxRateSpec, longPressDelaySpec, spaceCursorSpeedSpec,
        typoUsesPerDaySpec,
    ]

    public enum BoolKey {
        public static let wordDeleteEnabled = "wordDeleteEnabled"
        public static let learningEnabled = "learningEnabled"
        public static let learnedDataInBackups = "learnedDataInBackups"
        public static let predictionsEnabled = "predictionsEnabled"
    }

    /// When the app last asked the keyboard to delete its learned data (seconds since 1970).
    /// Not part of the settings value, so "Reset to defaults" doesn't touch it.
    public static let learnedDataWipeRequestKey = "learnedDataWipeRequest"

    /// Finger travel per character at speed 1.0.
    public static let baseCursorStep: Double = 9

    public static let defaults = KeyboardSettings()

    public init() {}

    // MARK: Values

    public var keyRepeatDelay: TimeInterval = KeyboardSettings.keyRepeatDelaySpec.defaultValue {
        didSet { keyRepeatDelay = Self.keyRepeatDelaySpec.normalize(keyRepeatDelay) }
    }

    public var keyRepeatRate: Double = KeyboardSettings.keyRepeatRateSpec.defaultValue {
        didSet { keyRepeatRate = Self.keyRepeatRateSpec.normalize(keyRepeatRate) }
    }

    /// Holding backspace long enough switches from characters to whole words.
    public var wordDeleteEnabled = true

    /// The keyboard learns which words you use (see `docs/privacy.md`). Private mode in the
    /// keyboard pauses it; this turns it off.
    public var learningEnabled = true

    /// Leave learned data in iOS device backups (encrypted Finder/iCloud backups) so it can
    /// move to a new phone. Off: the keyboard excludes it from backups.
    public var learnedDataInBackups = false

    /// Next-word predictions in the empty suggestions bar. They're drawn from the words before
    /// the cursor, so they hint at what was typed; some people want them off for that reason.
    public var predictionsEnabled = true

    public var wordDeleteDelay: TimeInterval = KeyboardSettings.wordDeleteDelaySpec.defaultValue {
        didSet { wordDeleteDelay = Self.wordDeleteDelaySpec.normalize(wordDeleteDelay) }
    }

    public var wordDeleteStartRate: Double = KeyboardSettings.wordDeleteStartRateSpec.defaultValue {
        didSet { wordDeleteStartRate = Self.wordDeleteStartRateSpec.normalize(wordDeleteStartRate) }
    }

    public var wordDeleteAcceleration: Double = KeyboardSettings.wordDeleteAccelerationSpec.defaultValue {
        didSet { wordDeleteAcceleration = Self.wordDeleteAccelerationSpec.normalize(wordDeleteAcceleration) }
    }

    public var wordDeleteMaxRate: Double = KeyboardSettings.wordDeleteMaxRateSpec.defaultValue {
        didSet { wordDeleteMaxRate = Self.wordDeleteMaxRateSpec.normalize(wordDeleteMaxRate) }
    }

    public var longPressDelay: TimeInterval = KeyboardSettings.longPressDelaySpec.defaultValue {
        didSet { longPressDelay = Self.longPressDelaySpec.normalize(longPressDelay) }
    }

    public var spaceCursorSpeed: Double = KeyboardSettings.spaceCursorSpeedSpec.defaultValue {
        didSet { spaceCursorSpeed = Self.spaceCursorSpeedSpec.normalize(spaceCursorSpeed) }
    }

    public var typoUsesPerDay: Double = KeyboardSettings.typoUsesPerDaySpec.defaultValue {
        didSet { typoUsesPerDay = Self.typoUsesPerDaySpec.normalize(typoUsesPerDay) }
    }

    /// Finger travel on the space bar per character moved.
    public var spaceCursorStep: Double {
        Self.baseCursorStep / spaceCursorSpeed
    }

    // MARK: Storage

    /// The App Group's defaults suite, or nil if the App Group isn't available (e.g. unsigned build).
    public static func sharedDefaults() -> UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }

    /// Reads settings, falling back to the defaults for anything missing or invalid.
    /// Accepts numbers or numeric strings (launch arguments arrive as strings).
    public static func load(from store: UserDefaults? = sharedDefaults()) -> KeyboardSettings {
        var settings = KeyboardSettings()
        guard let store else { return settings }
        func number(_ spec: NumericSettingSpec) -> Double {
            spec.normalize(store.number(forKey: spec.key) ?? spec.defaultValue)
        }
        func flag(_ key: String, _ fallback: Bool) -> Bool {
            store.object(forKey: key) == nil ? fallback : store.bool(forKey: key)
        }
        settings.keyRepeatDelay = number(keyRepeatDelaySpec)
        settings.keyRepeatRate = number(keyRepeatRateSpec)
        settings.wordDeleteEnabled = flag(BoolKey.wordDeleteEnabled, true)
        settings.learningEnabled = flag(BoolKey.learningEnabled, true)
        settings.learnedDataInBackups = flag(BoolKey.learnedDataInBackups, false)
        settings.predictionsEnabled = flag(BoolKey.predictionsEnabled, true)
        settings.wordDeleteDelay = number(wordDeleteDelaySpec)
        settings.wordDeleteStartRate = number(wordDeleteStartRateSpec)
        settings.wordDeleteAcceleration = number(wordDeleteAccelerationSpec)
        settings.wordDeleteMaxRate = number(wordDeleteMaxRateSpec)
        settings.longPressDelay = number(longPressDelaySpec)
        settings.spaceCursorSpeed = number(spaceCursorSpeedSpec)
        settings.typoUsesPerDay = number(typoUsesPerDaySpec)
        return settings
    }

    /// Container app only. The keyboard can't write to the App Group without Full Access.
    public func save(to store: UserDefaults? = sharedDefaults()) {
        guard let store else { return }
        store.set(keyRepeatDelay, forKey: Self.keyRepeatDelaySpec.key)
        store.set(keyRepeatRate, forKey: Self.keyRepeatRateSpec.key)
        store.set(wordDeleteEnabled, forKey: BoolKey.wordDeleteEnabled)
        store.set(learningEnabled, forKey: BoolKey.learningEnabled)
        store.set(learnedDataInBackups, forKey: BoolKey.learnedDataInBackups)
        store.set(predictionsEnabled, forKey: BoolKey.predictionsEnabled)
        store.set(wordDeleteDelay, forKey: Self.wordDeleteDelaySpec.key)
        store.set(wordDeleteStartRate, forKey: Self.wordDeleteStartRateSpec.key)
        store.set(wordDeleteAcceleration, forKey: Self.wordDeleteAccelerationSpec.key)
        store.set(wordDeleteMaxRate, forKey: Self.wordDeleteMaxRateSpec.key)
        store.set(longPressDelay, forKey: Self.longPressDelaySpec.key)
        store.set(spaceCursorSpeed, forKey: Self.spaceCursorSpeedSpec.key)
        store.set(typoUsesPerDay, forKey: Self.typoUsesPerDaySpec.key)
    }
}

public extension KeyboardSettings {
    /// Container app: ask the keyboard to delete its learned data the next time it opens
    /// (the app can't reach the keyboard's container).
    static func requestLearnedDataWipe(at date: Date = Date(), in store: UserDefaults? = sharedDefaults()) {
        store?.set(date.timeIntervalSince1970, forKey: learnedDataWipeRequestKey)
    }

    /// Keyboard: the latest wipe request, if any.
    static func learnedDataWipeRequest(in store: UserDefaults? = sharedDefaults()) -> Date? {
        guard let seconds = store?.number(forKey: learnedDataWipeRequestKey), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}

private extension UserDefaults {
    /// A stored number, or a string that parses as one; nil if missing or unparseable.
    nonisolated func number(forKey key: String) -> Double? {
        switch object(forKey: key) {
        case let number as NSNumber: number.doubleValue
        case let string as String: Double(string)
        default: nil
        }
    }
}
