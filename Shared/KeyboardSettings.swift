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
        case .cautious: String(localized: "Cautious", bundle: KeyboardKitStrings.bundle)
        case .balanced: String(localized: "Balanced", bundle: KeyboardKitStrings.bundle)
        case .eager: String(localized: "Eager", bundle: KeyboardKitStrings.bundle)
        }
    }
}

/// Learning → Offensive words (user, 2026-11-20; default changed to `.slurs` 2026-12-19):
/// suggest slurs (default), or slurs and profanity, less; or `Unfiltered` for normal scoring.
/// Never removed: still swiped when meant clearly, and a word the user uses is suggested normally
/// again.
public nonisolated enum OffensiveWordSetting: String, CaseIterable, Sendable {
    case asUsual
    case slurs
    case slursAndProfanity

    public static let key = "offensiveWords"
    public static let defaultValue = OffensiveWordSetting.slurs

    public init?(storedValue: String) {
        if storedValue.lowercased() == "unfiltered" {
            self = .asUsual
        } else {
            self.init(rawValue: storedValue)
        }
    }

    public var title: String {
        switch self {
        case .asUsual: String(localized: "Unfiltered", bundle: KeyboardKitStrings.bundle)
        case .slurs: String(localized: "Slurs less", bundle: KeyboardKitStrings.bundle)
        case .slursAndProfanity: String(localized: "Slurs and profanity less", bundle: KeyboardKitStrings.bundle)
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
        case .right: String(localized: "Right", bundle: KeyboardKitStrings.bundle)
        case .left: String(localized: "Left", bundle: KeyboardKitStrings.bundle)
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
        case .fullWidth: String(localized: "Full width", bundle: KeyboardKitStrings.bundle)
        case .compact: String(localized: "Compact", bundle: KeyboardKitStrings.bundle)
        case .split: String(localized: "Split", bundle: KeyboardKitStrings.bundle)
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
        case .split: String(localized: "Split", bundle: KeyboardKitStrings.bundle)
        case .fullWidth: String(localized: "Full width", bundle: KeyboardKitStrings.bundle)
        }
    }
}

/// The letter layout (user, 2026-11-13). QWERTY-shaped layouts (rows of about 10, 10 and 7
/// or 9 keys) use the usual geometry; KASROZ and ClearFlow are FUTO's 4-6-6-6-4 grid, five
/// letter rows, on a taller keyboard. The swipe model takes key positions as input, so
/// every layout works without retraining (`docs/training-plan.md` → KASROZ).
public nonisolated enum LetterLayout: String, CaseIterable, Sendable {
    case qwerty
    case qwertySpanish
    case qwertyTurkish
    case turkishF
    case qwertyNordicAao
    case qwertyNorwegian
    case qwertyDanish
    case qwertz
    case qwertzUmlaut
    case azerty
    case bepo
    case neo2
    case dvorak
    case dvorakGerman
    case dvorakSpanish
    case nativo
    case colemak
    case colemakDH
    case workman
    case kasroz
    case clearflow
    // Cyrillic (1.2.1)
    case jcuken, jcukenFull, kazakhCyrillic, ukrainianJcuken, belarusianJcuken
    case bulgarianPhonetic, bulgarianBDS, serbianCyrillic, macedonianCyrillic, mongolianCyrillic
    // Non-Latin LTR (1.2.1)
    case greek, armenian, georgian, georgianFull
    // RTL (1.2.1)
    case hebrew, arabic, persian, urdu
    // Korean (1.2.1)
    case korean2Beolsik
    // Traditional Chinese Zhuyin / Bopomofo
    case zhuyin
    // Japanese 12-key Kana flick/multi-tap
    case japaneseKana
    // Hindi Devanagari InScript
    case devanagariInScript
    // Thai Kedmanee
    case thaiKedmanee
    // Regional Latin (1.2.1)
    case qwertyEstonian, icelandic, azerbaijani, uzbekLatin

    public static let key = "letterLayout"
    public static let defaultValue = LetterLayout.qwerty

    /// FUTO's five-row grid rather than QWERTY's three rows.
    public var isGrid: Bool {
        self == .kasroz || self == .clearflow
    }

    /// Non-grid layouts with four letter rows (plus the bottom spacebar row = 5 total rows).
    public var hasFourLetterRows: Bool {
        switch self {
        case .kazakhCyrillic, .armenian, .georgianFull, .urdu, .zhuyin, .japaneseKana, .devanagariInScript,
             .thaiKedmanee: true
        default: false
        }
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

    /// Require Face ID, Touch ID, or device passcode before viewing, searching, or exporting
    /// learned words in the keyboard's panel or the personal dictionary in the app. Off by default.
    public var lockWordLists = false

    /// Next-word predictions in the empty suggestions bar. They're drawn from the words before
    /// the cursor, so they hint at what was typed; some people want them off for that reason.
    public var predictionsEnabled = true

    /// Completions and corrections of the word being typed with taps, in the bar.
    public var typingSuggestionsEnabled = true

    /// Replaces a tapped word the dictionary doesn't know with a clear correction when it's
    /// finished (space or punctuation). The original is offered in the bar; backspace undoes.
    public var autocorrectEnabled = true

    /// How sure a correction must be before it's made automatically.
    public var correctionStrength = CorrectionStrength.defaultValue
    public var offensiveWords = OffensiveWordSetting.defaultValue

    /// Two spaces after a word become ". " (the system keyboard's "." shortcut).
    public var doubleSpacePeriodEnabled = true

    /// "--" → "—", "..." → "…" and curly quotes, like the system keyboard's Smart Punctuation.
    /// Fields that turn smart dashes or quotes off are respected.
    public var smartPunctuationEnabled = true

    /// Each letter shows the symbol its long press offers, small in a corner.
    public var symbolHintsShown = true

    /// Always draw letter key caps in uppercase A–Z even when unshifted (typing still follows Shift).
    public var uppercaseKeys = false

    /// A second tap on Shift locks Caps Lock at any speed, without a quick double-tap timer.
    public var stickyShift = false

    /// Tapping 123 enters numbers for a single character and returns to letters automatically;
    /// holding 123 locks the numbers layer.
    public var stickyNumbers = false

    /// Multiplier on swipe-start key width and hold/space-drag drift slop (1.0–2.5).
    public var tapDriftThreshold: Double = KeyboardSettings.tapDriftThresholdSpec.defaultValue {
        didSet { tapDriftThreshold = Self.tapDriftThresholdSpec.normalize(tapDriftThreshold) }
    }

    /// The letter layout (kept in sync with `primaryLanguage`).
    public var letterLayout = LetterLayout.defaultValue

    /// Active primary language chosen in the container app.
    public var primaryLanguage = KeyboardLanguage.defaultValue

    /// Languages enabled for quick switching in the keyboard's top-bar menu.
    public var enabledLanguages: [KeyboardLanguage] = [KeyboardLanguage.defaultValue]

    /// Per-language layout preferences (validated against each language's `allowedLayouts`).
    public var languageLayouts: [KeyboardLanguage: LetterLayout] = [:]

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

    /// Sliding from a word's first letter up above the keys into the suggestions bar and back
    /// onto the keys capitalizes its first letter (or types that capital letter alone on lift).
    public var swipeUpToCapitalize = true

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
}
