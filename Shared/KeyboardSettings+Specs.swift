import Foundation

public extension KeyboardSettings {
    // MARK: Specs

    /// Seconds a key is held before it starts repeating.
    static let keyRepeatDelaySpec = NumericSettingSpec(
        key: "keyRepeatDelay", range: 0.1 ... 1.0, defaultValue: 0.2, resolution: 0.01
    )
    /// Characters deleted per second once repeating.
    static let keyRepeatRateSpec = NumericSettingSpec(
        key: "keyRepeatRate", range: 5 ... 40, defaultValue: 25, resolution: 1
    )
    /// Seconds of repeating characters before backspace switches to whole words.
    static let wordDeleteDelaySpec = NumericSettingSpec(
        key: "wordDeleteDelay", range: 0.2 ... 3.0, defaultValue: 1.0, resolution: 0.01
    )
    /// Words deleted per second when word mode starts.
    static let wordDeleteStartRateSpec = NumericSettingSpec(
        key: "wordDeleteStartRate", range: 1 ... 20, defaultValue: 5, resolution: 1
    )
    /// How fast the word rate rises, in words per second, per second.
    static let wordDeleteAccelerationSpec = NumericSettingSpec(
        key: "wordDeleteAcceleration", range: 0 ... 30, defaultValue: 5, resolution: 1
    )
    /// Fastest word rate. If set below the start rate, the start rate wins.
    static let wordDeleteMaxRateSpec = NumericSettingSpec(
        key: "wordDeleteMaxRate", range: 1 ... 30, defaultValue: 15, resolution: 1
    )
    /// Seconds a key is held, without moving, before a pop-up opens or the space bar
    /// turns into a cursor pad.
    static let longPressDelaySpec = NumericSettingSpec(
        key: "longPressDelay", range: 0.15 ... 1.0, defaultValue: 0.2, resolution: 0.01
    )
    /// Space-bar cursor speed as a multiple of the base speed (one character per 9 pt).
    static let spaceCursorSpeedSpec = NumericSettingSpec(
        key: "spaceCursorSpeed", range: 0.25 ... 4.0, defaultValue: 1.0, resolution: 0.05
    )

    /// Uses within a day before a word that looks like a typo of a common word is learned
    /// (see `LearnedWords.nearMissUses`).
    static let typoUsesPerDaySpec = NumericSettingSpec(
        key: "typoUsesPerDay", range: 2 ... 10, defaultValue: 4, resolution: 1
    )

    /// Seconds a point of the swipe trail stays visible.
    static let trailFadeDurationSpec = NumericSettingSpec(
        key: "trailFadeDuration", range: 0.1 ... 1.5, defaultValue: 0.35, resolution: 0.05
    )
    /// The swipe trail's width at the finger, in points (it narrows to nothing as it fades).
    static let trailWidthSpec = NumericSettingSpec(
        key: "trailWidth", range: 2 ... 24, defaultValue: 12, resolution: 1
    )
    /// The swipe trail's opacity (0–1).
    static let trailOpacitySpec = NumericSettingSpec(
        key: "trailOpacity", range: 0.2 ... 1.0, defaultValue: 0.4, resolution: 0.05
    )

    /// The keyboard's height, as a fraction of its usual height for the device, orientation
    /// and layout (user, 2026-11-13). Scales the key rows; the suggestions bar stays as is.
    static let keyboardHeightSpec = NumericSettingSpec(
        key: "keyboardHeight", range: 0.8 ... 1.25, defaultValue: 1.0, resolution: 0.05
    )

    /// The one-handed keyboard's width, as a fraction of the full width. At most 90 %: at 95 %
    /// the strip beside the keys was too narrow for its buttons (user, 2026-11-13).
    static let oneHandedWidthSpec = NumericSettingSpec(
        key: "oneHandedWidth", range: 0.65 ... 0.9, defaultValue: 0.8, resolution: 0.05
    )

    /// Swipe-start distance in key widths (and multiplier on hold/space-drag slop) so tremor
    /// drift during taps stays a tap (`docs/roadmap.md` §5.2.5).
    static let tapDriftThresholdSpec = NumericSettingSpec(
        key: "tapDriftThreshold", range: 1.0 ... 2.5, defaultValue: 1.0, resolution: 0.1
    )

    static let allNumericSpecs = [
        keyRepeatDelaySpec, keyRepeatRateSpec, wordDeleteDelaySpec, wordDeleteStartRateSpec,
        wordDeleteAccelerationSpec, wordDeleteMaxRateSpec, longPressDelaySpec, spaceCursorSpeedSpec,
        typoUsesPerDaySpec, trailFadeDurationSpec, trailWidthSpec, trailOpacitySpec, oneHandedWidthSpec,
        keyboardHeightSpec, tapDriftThresholdSpec,
    ]

    enum BoolKey {
        public static let wordDeleteEnabled = "wordDeleteEnabled"
        public static let learningEnabled = "learningEnabled"
        public static let learnedDataInBackups = "learnedDataInBackups"
        public static let learnPhrases = "learnPhrases"
        public static let lockWordLists = "lockWordLists"
        public static let predictionsEnabled = "predictionsEnabled"
        public static let typingSuggestionsEnabled = "typingSuggestionsEnabled"
        public static let autocorrectEnabled = "autocorrectEnabled"
        public static let doubleSpacePeriodEnabled = "doubleSpacePeriodEnabled"
        public static let smartPunctuationEnabled = "smartPunctuationEnabled"
        public static let liveSwipePreview = "liveSwipePreview"
        public static let swipeUpToCapitalize = "swipeUpToCapitalize"
        public static let symbolHintsShown = "symbolHintsShown"
        /// Always draw letter key caps in uppercase A–Z even when unshifted.
        public static let uppercaseKeys = "uppercaseKeys"
        public static let keyHapticsEnabled = "keyHapticsEnabled"
        /// Second tap on Shift locks Caps Lock at any speed (`docs/roadmap.md` §5.2.5).
        public static let stickyShift = "stickyShift"
        /// Tapping 123 switches to numbers for one character before returning to letters; holding locks.
        public static let stickyNumbers = "stickyNumbers"
        /// Absent: the screen's default (`usesTwoThumbs`).
        public static let twoThumbSwiping = "twoThumbSwiping"
    }

    /// When the app last asked the keyboard to delete its learned data (seconds since 1970).
    /// Not part of the settings value, so "Reset to defaults" doesn't touch it.
    static let learnedDataWipeRequestKey = "learnedDataWipeRequest"

    /// The app's themes (`ThemeLibrary`, JSON). Also apart from the settings value, so
    /// "Reset to defaults" keeps the user's themes.
    static let themesKey = "themes"

    /// Finger travel per character at speed 1.0.
    static let baseCursorStep: Double = 9

    static let defaults = KeyboardSettings()
}
