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
        // Divide by the steps per unit rather than multiply by the step: 7 / 20 is exactly
        // the double for 0.35, while 7 * 0.05 is 0.35000000000000003.
        let stepsPerUnit = (1 / resolution).rounded()
        let rounded = (value * stepsPerUnit).rounded() / stepsPerUnit
        return min(max(rounded, range.lowerBound), range.upperBound)
    }
}

/// How readily "Correct typos automatically" replaces a word (thresholds in `Autocorrection`).
public nonisolated enum CorrectionStrength: String, CaseIterable, Sendable {
    /// Only clear typos of common words.
    case cautious
    /// Also close calls, at more risk to slang and names.
    case balanced
    /// Nearly any unknown word with a likely fix, like the system keyboard; leans on undo.
    case eager

    public static let key = "correctionStrength"
    public static let defaultValue = CorrectionStrength.balanced

    public var title: String {
        switch self {
        case .cautious: "Cautious"
        case .balanced: "Balanced"
        case .eager: "Eager"
        }
    }
}

/// Which hand the keyboard favours: which side its controls go and where the one-handed
/// keyboard sits (user, 2026-11-13).
public nonisolated enum Hand: String, CaseIterable, Sendable {
    case right
    case left

    public static let key = "hand"
    public static let defaultValue = Hand.right

    public var title: String {
        switch self {
        case .right: "Right"
        case .left: "Left"
        }
    }

    public var other: Hand {
        self == .right ? .left : .right
    }
}

/// How wide the keys spread on the iPad's full-size keyboard (user, 2026-11-13): across the
/// whole screen with tab, caps lock and a hide-keyboard key like the system keyboard, or a
/// centred block about as wide as a big iPhone's keys, shorter to swipe across.
public nonisolated enum PadKeyWidth: String, CaseIterable, Sendable {
    case fullWidth
    case compact
    /// The iPhone's rows split into two halves at the screen's edges, for thumbs (user,
    /// 2026-11-14; Apple's own split keyboard only exists on iPads with a Home button).
    case split

    public static let key = "padKeyWidth"
    public static let defaultValue = PadKeyWidth.fullWidth

    public var title: String {
        switch self {
        case .fullWidth: "Full width"
        case .compact: "Compact"
        case .split: "Split"
        }
    }
}

/// Keys on a wide iPhone screen: the iPhone Duo unfolded (user, 2026-11-14 for landscape,
/// 2026-11-16 for portrait). Split puts half at each edge for two thumbs, like the iPad's
/// Split; Full width stretches the iPhone's rows across. Each orientation has its own choice.
public nonisolated enum WideScreenKeys: String, CaseIterable, Sendable {
    case split
    case fullWidth

    /// Landscape: split by default.
    public static let key = "wideScreenKeys"
    public static let defaultValue = WideScreenKeys.split
    /// Portrait (669 pt wide, too wide for one thumb): full width by default, like Apple's
    /// keyboard.
    public static let portraitKey = "wideScreenPortraitKeys"
    public static let portraitDefaultValue = WideScreenKeys.fullWidth

    public var title: String {
        switch self {
        case .split: "Split"
        case .fullWidth: "Full width"
        }
    }
}

/// The letter layout (user, 2026-11-13). QWERTY-shaped layouts (rows of about 10, 10 and 7
/// or 9 keys) use the usual geometry; KASROZ and ClearFlow are FUTO's 4-6-6-6-4 grid, five
/// letter rows, on a taller keyboard. The swipe model takes key positions as input, so
/// every layout works without retraining (`docs/training-plan.md` → KASROZ).
public nonisolated enum LetterLayout: String, CaseIterable, Sendable {
    case qwerty
    case dvorak
    case colemak
    case colemakDH
    case workman
    case kasroz
    case clearflow

    public static let key = "letterLayout"
    public static let defaultValue = LetterLayout.qwerty

    public var title: String {
        switch self {
        case .qwerty: "QWERTY"
        case .dvorak: "Dvorak"
        case .colemak: "Colemak"
        case .colemakDH: "Colemak-DH"
        case .workman: "Workman"
        case .kasroz: "KASROZ"
        case .clearflow: "ClearFlow"
        }
    }

    /// FUTO's five-row grid rather than QWERTY's three rows.
    public var isGrid: Bool {
        self == .kasroz || self == .clearflow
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
        key: "longPressDelay", range: 0.15 ... 1.0, defaultValue: 0.2, resolution: 0.01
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

    /// Seconds a point of the swipe trail stays visible.
    public static let trailFadeDurationSpec = NumericSettingSpec(
        key: "trailFadeDuration", range: 0.1 ... 1.5, defaultValue: 0.35, resolution: 0.05
    )
    /// The swipe trail's width at the finger, in points (it narrows to nothing as it fades).
    public static let trailWidthSpec = NumericSettingSpec(
        key: "trailWidth", range: 2 ... 24, defaultValue: 12, resolution: 1
    )
    /// The swipe trail's opacity (0–1).
    public static let trailOpacitySpec = NumericSettingSpec(
        key: "trailOpacity", range: 0.2 ... 1.0, defaultValue: 0.4, resolution: 0.05
    )

    /// The keyboard's height, as a fraction of its usual height for the device, orientation
    /// and layout (user, 2026-11-13). Scales the key rows; the suggestions bar stays as is.
    public static let keyboardHeightSpec = NumericSettingSpec(
        key: "keyboardHeight", range: 0.8 ... 1.25, defaultValue: 1.0, resolution: 0.05
    )

    /// The one-handed keyboard's width, as a fraction of the full width. At most 90 %: at 95 %
    /// the strip beside the keys was too narrow for its buttons (user, 2026-11-13).
    public static let oneHandedWidthSpec = NumericSettingSpec(
        key: "oneHandedWidth", range: 0.65 ... 0.9, defaultValue: 0.8, resolution: 0.05
    )

    public static let allNumericSpecs = [
        keyRepeatDelaySpec, keyRepeatRateSpec, wordDeleteDelaySpec, wordDeleteStartRateSpec,
        wordDeleteAccelerationSpec, wordDeleteMaxRateSpec, longPressDelaySpec, spaceCursorSpeedSpec,
        typoUsesPerDaySpec, trailFadeDurationSpec, trailWidthSpec, trailOpacitySpec, oneHandedWidthSpec,
        keyboardHeightSpec,
    ]

    public enum BoolKey {
        public static let wordDeleteEnabled = "wordDeleteEnabled"
        public static let learningEnabled = "learningEnabled"
        public static let learnedDataInBackups = "learnedDataInBackups"
        public static let learnPhrases = "learnPhrases"
        public static let predictionsEnabled = "predictionsEnabled"
        public static let typingSuggestionsEnabled = "typingSuggestionsEnabled"
        public static let autocorrectEnabled = "autocorrectEnabled"
        public static let doubleSpacePeriodEnabled = "doubleSpacePeriodEnabled"
        public static let smartPunctuationEnabled = "smartPunctuationEnabled"
        public static let liveSwipePreview = "liveSwipePreview"
        public static let symbolHintsShown = "symbolHintsShown"
        public static let keyHapticsEnabled = "keyHapticsEnabled"
        /// Absent: the screen's default (`usesTwoThumbs`).
        public static let twoThumbSwiping = "twoThumbSwiping"
    }

    /// When the app last asked the keyboard to delete its learned data (seconds since 1970).
    /// Not part of the settings value, so "Reset to defaults" doesn't touch it.
    public static let learnedDataWipeRequestKey = "learnedDataWipeRequest"

    /// The app's themes (`ThemeLibrary`, JSON). Also apart from the settings value, so
    /// "Reset to defaults" keeps the user's themes.
    public static let themesKey = "themes"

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

    /// Learn word pairs as well as words (`LearnedPhrases`), for predictions and ranking.
    /// Off by default: pairs keep more of what was typed than single words (user, 2026-11-14).
    public var learnPhrases = false

    /// Next-word predictions in the empty suggestions bar. They're drawn from the words before
    /// the cursor, so they hint at what was typed; some people want them off for that reason.
    public var predictionsEnabled = true

    /// Completions and corrections of the word being typed with taps, in the bar.
    public var typingSuggestionsEnabled = true

    /// Replaces a tapped word the dictionary doesn't know with a clear correction when it's
    /// finished (space or punctuation). The original is offered in the bar; backspace undoes.
    public var autocorrectEnabled = false

    /// How sure a correction must be before it's made automatically.
    public var correctionStrength = CorrectionStrength.defaultValue

    /// Two spaces after a word become ". " (the system keyboard's "." shortcut).
    public var doubleSpacePeriodEnabled = true

    /// "--" → "—", "..." → "…" and curly quotes, like the system keyboard's Smart Punctuation.
    /// Fields that turn smart dashes or quotes off are respected.
    public var smartPunctuationEnabled = true

    /// Each letter shows the symbol its long press offers, small in a corner.
    public var symbolHintsShown = true

    /// The letter layout.
    public var letterLayout = LetterLayout.defaultValue

    /// The keyboard's height (fraction of its usual height).
    public var keyboardHeight: Double = KeyboardSettings.keyboardHeightSpec.defaultValue {
        didSet { keyboardHeight = Self.keyboardHeightSpec.normalize(keyboardHeight) }
    }

    /// The hand the keyboard favours: mirrors its controls for the left hand, and is the side
    /// the one-handed keyboard starts on.
    public var hand = Hand.defaultValue

    /// On the iPad: keys across the screen, or a centred block.
    public var padKeyWidth = PadKeyWidth.defaultValue
    /// The iPhone Duo unfolded: split or full width, in landscape and in portrait.
    public var wideScreenKeys = WideScreenKeys.defaultValue
    public var wideScreenPortraitKeys = WideScreenKeys.portraitDefaultValue

    /// Two-thumb words on unsplit layouts (Keys → Two-thumb swiping; user, 2026-11-16): a
    /// thumb landing on a letter while a word is under way joins it. Nil until the user sets
    /// it: then on only on the iPhone Duo's outer screen (`isDuoOuterScreen`), a little wider
    /// than other iPhones, where people may type with both hands. Split layouts always have
    /// two thumbs.
    public var twoThumbSwiping: Bool?

    /// Whether unsplit layouts take two-thumb words on this screen.
    public func usesTwoThumbs(isDuoOuterScreen: Bool) -> Bool {
        twoThumbSwiping ?? isDuoOuterScreen
    }

    /// The iPhone Duo folded: its outer screen, 466 × 678 pt in either orientation. Like the
    /// inner screen (`KeyboardViewController.wideScreenMinimum`), it's told by a screen size
    /// no other iPhone has (the others are 360 × 780 to 440 × 956), on an iPhone.
    public static let duoOuterScreen = CGSize(width: 466, height: 678)

    public static func isDuoOuterScreen(isPhone: Bool, screen: CGSize) -> Bool {
        isPhone && abs(min(screen.width, screen.height) - duoOuterScreen.width) < 1
            && abs(max(screen.width, screen.height) - duoOuterScreen.height) < 1
    }

    /// A tap felt when a finger lands on a key (user, 2026-11-14). Without Full Access the
    /// haptic APIs (`UIImpactFeedbackGenerator` and friends, and Core Haptics) do nothing
    /// (device, 2026-11-09 and 2026-11-14), but system sound 1519 ("peek") taps the Taptic
    /// Engine. It has a fixed strength, the lightest of the system sounds that tap; the ID isn't
    /// documented by Apple, and it ignores the iPhone's own Keyboard Feedback → Haptic setting,
    /// which third-party keyboards can't read, hence this switch. Off by default.
    public var keyHapticsEnabled = false
    public static let keyTapSoundID: UInt32 = 1519

    /// The one-handed keyboard's width (fraction of the full width). One-handed itself is
    /// switched in the keyboard, which keeps that choice in its own container.
    public var oneHandedWidth: Double = KeyboardSettings.oneHandedWidthSpec.defaultValue {
        didSet { oneHandedWidth = Self.oneHandedWidthSpec.normalize(oneHandedWidth) }
    }

    /// Dots on the swipe trail at each touch sample iOS reported (how finely a swipe is
    /// tracked). Off by default.
    /// While swiping, the bar shows what the swipe would give if released now (user,
    /// 2026-11-14). On by default; off for anyone who finds it cluttered.
    public var liveSwipePreview = true

    public var trailFadeDuration: TimeInterval = KeyboardSettings.trailFadeDurationSpec.defaultValue {
        didSet { trailFadeDuration = Self.trailFadeDurationSpec.normalize(trailFadeDuration) }
    }

    public var trailWidth: Double = KeyboardSettings.trailWidthSpec.defaultValue {
        didSet { trailWidth = Self.trailWidthSpec.normalize(trailWidth) }
    }

    public var trailOpacity: Double = KeyboardSettings.trailOpacitySpec.defaultValue {
        didSet { trailOpacity = Self.trailOpacitySpec.normalize(trailOpacity) }
    }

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
        guard let store else { return KeyboardSettings() }
        return load { store.object(forKey: $0) }
    }

    /// Reads settings from stored values (e.g. the shared settings file).
    public static func load(values: [String: Any]) -> KeyboardSettings {
        load { values[$0] }
    }

    private static func load(_ value: (String) -> Any?) -> KeyboardSettings {
        var settings = KeyboardSettings()
        func number(_ spec: NumericSettingSpec) -> Double {
            spec.normalize(numberValue(value(spec.key)) ?? spec.defaultValue)
        }
        func flag(_ key: String, _ fallback: Bool) -> Bool {
            boolValue(value(key)) ?? fallback
        }
        settings.keyRepeatDelay = number(keyRepeatDelaySpec)
        settings.keyRepeatRate = number(keyRepeatRateSpec)
        settings.wordDeleteEnabled = flag(BoolKey.wordDeleteEnabled, true)
        settings.learningEnabled = flag(BoolKey.learningEnabled, true)
        settings.learnedDataInBackups = flag(BoolKey.learnedDataInBackups, false)
        settings.learnPhrases = flag(BoolKey.learnPhrases, false)
        settings.predictionsEnabled = flag(BoolKey.predictionsEnabled, true)
        settings.typingSuggestionsEnabled = flag(BoolKey.typingSuggestionsEnabled, true)
        settings.autocorrectEnabled = flag(BoolKey.autocorrectEnabled, false)
        settings.correctionStrength = (value(CorrectionStrength.key) as? String)
            .flatMap(CorrectionStrength.init(rawValue:)) ?? CorrectionStrength.defaultValue
        settings.doubleSpacePeriodEnabled = flag(BoolKey.doubleSpacePeriodEnabled, true)
        settings.smartPunctuationEnabled = flag(BoolKey.smartPunctuationEnabled, true)
        settings.wordDeleteDelay = number(wordDeleteDelaySpec)
        settings.wordDeleteStartRate = number(wordDeleteStartRateSpec)
        settings.wordDeleteAcceleration = number(wordDeleteAccelerationSpec)
        settings.wordDeleteMaxRate = number(wordDeleteMaxRateSpec)
        settings.longPressDelay = number(longPressDelaySpec)
        settings.spaceCursorSpeed = number(spaceCursorSpeedSpec)
        settings.typoUsesPerDay = number(typoUsesPerDaySpec)
        settings.liveSwipePreview = flag(BoolKey.liveSwipePreview, true)
        settings.symbolHintsShown = flag(BoolKey.symbolHintsShown, true)
        settings.trailFadeDuration = number(trailFadeDurationSpec)
        settings.trailWidth = number(trailWidthSpec)
        settings.trailOpacity = number(trailOpacitySpec)
        settings.hand = (value(Hand.key) as? String).flatMap(Hand.init(rawValue:)) ?? Hand.defaultValue
        settings.letterLayout = (value(LetterLayout.key) as? String).flatMap(LetterLayout.init(rawValue:))
            ?? LetterLayout.defaultValue
        settings.keyHapticsEnabled = flag(BoolKey.keyHapticsEnabled, false)
        settings.twoThumbSwiping = boolValue(value(BoolKey.twoThumbSwiping))
        settings.wideScreenKeys = (value(WideScreenKeys.key) as? String).flatMap(WideScreenKeys.init(rawValue:))
            ?? WideScreenKeys.defaultValue
        settings.wideScreenPortraitKeys = (value(WideScreenKeys.portraitKey) as? String)
            .flatMap(WideScreenKeys.init(rawValue:)) ?? WideScreenKeys.portraitDefaultValue
        settings.padKeyWidth = (value(PadKeyWidth.key) as? String).flatMap(PadKeyWidth.init(rawValue:))
            ?? PadKeyWidth.defaultValue
        settings.oneHandedWidth = number(oneHandedWidthSpec)
        settings.keyboardHeight = number(keyboardHeightSpec)
        return settings
    }

    /// A stored number, or a string that parses as one; nil if missing or unparseable.
    static func numberValue(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber: number.doubleValue
        case let string as String: Double(string)
        default: nil
        }
    }

    /// A stored flag, or a string like "YES"/"1"/"true" (launch arguments arrive as strings).
    static func boolValue(_ value: Any?) -> Bool? {
        switch value {
        case let number as NSNumber: number.boolValue
        case let string as String:
            switch string.lowercased() {
            case "yes", "true", "1": true
            case "no", "false", "0": false
            default: nil
            }
        default: nil
        }
    }

    /// Container app only. The keyboard can't write to the App Group without Full Access.
    public func save(to store: UserDefaults? = sharedDefaults()) {
        guard let store else { return }
        store.set(keyRepeatDelay, forKey: Self.keyRepeatDelaySpec.key)
        store.set(keyRepeatRate, forKey: Self.keyRepeatRateSpec.key)
        store.set(wordDeleteEnabled, forKey: BoolKey.wordDeleteEnabled)
        store.set(learningEnabled, forKey: BoolKey.learningEnabled)
        store.set(learnedDataInBackups, forKey: BoolKey.learnedDataInBackups)
        store.set(learnPhrases, forKey: BoolKey.learnPhrases)
        store.set(predictionsEnabled, forKey: BoolKey.predictionsEnabled)
        store.set(typingSuggestionsEnabled, forKey: BoolKey.typingSuggestionsEnabled)
        store.set(autocorrectEnabled, forKey: BoolKey.autocorrectEnabled)
        store.set(correctionStrength.rawValue, forKey: CorrectionStrength.key)
        store.set(doubleSpacePeriodEnabled, forKey: BoolKey.doubleSpacePeriodEnabled)
        store.set(smartPunctuationEnabled, forKey: BoolKey.smartPunctuationEnabled)
        store.set(wordDeleteDelay, forKey: Self.wordDeleteDelaySpec.key)
        store.set(wordDeleteStartRate, forKey: Self.wordDeleteStartRateSpec.key)
        store.set(wordDeleteAcceleration, forKey: Self.wordDeleteAccelerationSpec.key)
        store.set(wordDeleteMaxRate, forKey: Self.wordDeleteMaxRateSpec.key)
        store.set(longPressDelay, forKey: Self.longPressDelaySpec.key)
        store.set(spaceCursorSpeed, forKey: Self.spaceCursorSpeedSpec.key)
        store.set(typoUsesPerDay, forKey: Self.typoUsesPerDaySpec.key)
        store.set(liveSwipePreview, forKey: BoolKey.liveSwipePreview)
        store.set(symbolHintsShown, forKey: BoolKey.symbolHintsShown)
        store.set(trailFadeDuration, forKey: Self.trailFadeDurationSpec.key)
        store.set(trailWidth, forKey: Self.trailWidthSpec.key)
        store.set(trailOpacity, forKey: Self.trailOpacitySpec.key)
        store.set(hand.rawValue, forKey: Hand.key)
        store.set(letterLayout.rawValue, forKey: LetterLayout.key)
        store.set(padKeyWidth.rawValue, forKey: PadKeyWidth.key)
        store.set(wideScreenKeys.rawValue, forKey: WideScreenKeys.key)
        store.set(wideScreenPortraitKeys.rawValue, forKey: WideScreenKeys.portraitKey)
        store.set(keyHapticsEnabled, forKey: BoolKey.keyHapticsEnabled)
        // Unset until the user chooses: the screen decides (`usesTwoThumbs`).
        if let twoThumbSwiping {
            store.set(twoThumbSwiping, forKey: BoolKey.twoThumbSwiping)
        } else {
            store.removeObject(forKey: BoolKey.twoThumbSwiping)
        }
        store.set(oneHandedWidth, forKey: Self.oneHandedWidthSpec.key)
        store.set(keyboardHeight, forKey: Self.keyboardHeightSpec.key)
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
        wipeRequest(numberValue(store?.object(forKey: learnedDataWipeRequestKey)))
    }

    static func learnedDataWipeRequest(values: [String: Any]) -> Date? {
        wipeRequest(numberValue(values[learnedDataWipeRequestKey]))
    }

    private static func wipeRequest(_ seconds: Double?) -> Date? {
        guard let seconds, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}

/// The settings file in the App Group, which the keyboard reads instead of the defaults
/// suite: a keyboard process that stays alive can keep serving stale App Group defaults
/// (a changed setting only arrived after switching keyboards; see `docs/decisions.md`),
/// while a file read is always current. The app writes both.
public extension KeyboardSettings {
    static let sharedFileName = "settings.plist"

    static func sharedFileURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appending(path: sharedFileName)
    }

    /// Every stored key: the settings plus the wipe request and the themes.
    static var storedKeys: [String] {
        allNumericSpecs.map(\.key) + [
            BoolKey.wordDeleteEnabled, BoolKey.learningEnabled, BoolKey.learnedDataInBackups, BoolKey.learnPhrases,
            BoolKey.predictionsEnabled, BoolKey.typingSuggestionsEnabled, BoolKey.autocorrectEnabled,
            CorrectionStrength.key, BoolKey.doubleSpacePeriodEnabled, BoolKey.smartPunctuationEnabled,
            BoolKey.liveSwipePreview,
            BoolKey.symbolHintsShown, Hand.key, LetterLayout.key,
            PadKeyWidth.key, WideScreenKeys.key, WideScreenKeys.portraitKey, BoolKey.keyHapticsEnabled,
            BoolKey.twoThumbSwiping, learnedDataWipeRequestKey, themesKey,
        ]
    }

    /// Container app: copies the defaults suite's values to the shared file. Call after every
    /// change (settings or a wipe request).
    static func writeSharedFile(from store: UserDefaults? = sharedDefaults(), to url: URL? = sharedFileURL()) {
        guard let store, let url else { return }
        var values: [String: Any] = [:]
        for key in storedKeys {
            values[key] = store.object(forKey: key)
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Keyboard: the shared file's values, read fresh; nil if the app hasn't written it yet.
    static func sharedFileValues(at url: URL? = sharedFileURL()) -> [String: Any]? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// When the app last wrote the shared file (cheap to check on every key press).
    static func sharedFileModificationDate(at url: URL? = sharedFileURL()) -> Date? {
        guard let url else { return nil }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Keyboard: current settings, from the shared file if there is one.
    static func loadShared() -> KeyboardSettings {
        sharedFileValues().map(load(values:)) ?? load()
    }

    /// Keyboard: the latest wipe request, from the shared file if there is one.
    static func sharedLearnedDataWipeRequest() -> Date? {
        sharedFileValues().map(learnedDataWipeRequest(values:)) ?? learnedDataWipeRequest()
    }
}
