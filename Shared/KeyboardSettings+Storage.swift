import Foundation

public extension KeyboardSettings {
    // MARK: Storage

    /// The App Group's defaults suite, or nil if the App Group isn't available (e.g. unsigned build).
    static func sharedDefaults() -> UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }

    /// Reads settings, falling back to the defaults for anything missing or invalid.
    /// Accepts numbers or numeric strings (launch arguments arrive as strings).
    static func load(from store: UserDefaults? = sharedDefaults()) -> KeyboardSettings {
        guard let store else { return KeyboardSettings() }
        return load { store.object(forKey: $0) }
    }

    static func hasStoredPrimaryLanguage(in store: UserDefaults? = sharedDefaults()) -> Bool {
        guard let raw = store?.string(forKey: KeyboardLanguage.primaryKey) else { return false }
        return KeyboardLanguage(rawValue: raw) != nil
    }

    /// Active UI language before or after first-launch pack bootstrap: uses stored
    /// `primaryLanguage` once persisted, or `KeyboardLanguage.bestMatch` on a brand-new
    /// install so the UI renders in the user's system language immediately on frame 1.
    static func effectiveUILanguage(
        settings: KeyboardSettings,
        in store: UserDefaults? = sharedDefaults(),
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> KeyboardLanguage {
        hasStoredPrimaryLanguage(in: store)
            ? settings.primaryLanguage
            : KeyboardLanguage.bestMatch(for: preferredLanguages)
    }

    /// Reads settings from stored values (e.g. the shared settings file).
    static func load(values: [String: Any]) -> KeyboardSettings {
        load { values[$0] }
    }

    internal static func load(_ value: (String) -> Any?) -> KeyboardSettings {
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
        settings.lockWordLists = flag(BoolKey.lockWordLists, false)
        settings.predictionsEnabled = flag(BoolKey.predictionsEnabled, true)
        settings.typingSuggestionsEnabled = flag(BoolKey.typingSuggestionsEnabled, true)
        settings.autocorrectEnabled = flag(BoolKey.autocorrectEnabled, true)
        settings.correctionStrength = (value(CorrectionStrength.key) as? String)
            .flatMap(CorrectionStrength.init(rawValue:)) ?? CorrectionStrength.defaultValue
        settings.offensiveWords = (value(OffensiveWordSetting.key) as? String)
            .flatMap(OffensiveWordSetting.init(storedValue:)) ?? OffensiveWordSetting.defaultValue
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
        settings.swipeUpToCapitalize = flag(BoolKey.swipeUpToCapitalize, true)
        settings.symbolHintsShown = flag(BoolKey.symbolHintsShown, true)
        settings.stickyShift = flag(BoolKey.stickyShift, false)
        settings.stickyNumbers = flag(BoolKey.stickyNumbers, false)
        settings.tapDriftThreshold = number(tapDriftThresholdSpec)
        settings.trailFadeDuration = number(trailFadeDurationSpec)
        settings.trailWidth = number(trailWidthSpec)
        settings.trailOpacity = number(trailOpacitySpec)
        loadLayoutSettings(&settings, value)
        return settings
    }

    private static func loadLayoutSettings(_ settings: inout KeyboardSettings, _ value: (String) -> Any?) {
        settings.hand = (value(Hand.key) as? String).flatMap(Hand.init(rawValue:)) ?? Hand.defaultValue
        settings.primaryLanguage = (value(KeyboardLanguage.primaryKey) as? String)
            .flatMap(KeyboardLanguage.init(rawValue:)) ?? KeyboardLanguage.defaultValue
        let storedEnabled = (value(KeyboardLanguage.enabledKey) as? [String])?
            .compactMap(KeyboardLanguage.init(rawValue:)) ?? []
        settings.enabledLanguages = normalizedEnabledLanguages(storedEnabled, primary: settings.primaryLanguage)
        if let rawLayouts = value(KeyboardLanguage.layoutsKey) as? [String: String] {
            var validated: [KeyboardLanguage: LetterLayout] = [:]
            for (langRaw, layoutRaw) in rawLayouts {
                guard let lang = KeyboardLanguage(rawValue: langRaw),
                      let layout = LetterLayout(rawValue: layoutRaw),
                      lang.allowedLayouts.contains(layout)
                else { continue }
                validated[lang] = layout
            }
            settings.languageLayouts = validated
        }
        settings.letterLayout = (value(LetterLayout.key) as? String).flatMap(LetterLayout.init(rawValue:))
            ?? settings.primaryLanguage.defaultLayout
        settings.uppercaseKeys = boolValue(value(BoolKey.uppercaseKeys)) ?? false
        settings.keyHapticsEnabled = boolValue(value(BoolKey.keyHapticsEnabled)) ?? false
        settings.twoThumbSwiping = boolValue(value(BoolKey.twoThumbSwiping))
        settings.wideScreenKeys = (value(WideScreenKeys.key) as? String).flatMap(WideScreenKeys.init(rawValue:))
            ?? WideScreenKeys.defaultValue
        settings.wideScreenPortraitKeys = (value(WideScreenKeys.portraitKey) as? String)
            .flatMap(WideScreenKeys.init(rawValue:)) ?? WideScreenKeys.portraitDefaultValue
        settings.padKeyWidth = (value(PadKeyWidth.key) as? String).flatMap(PadKeyWidth.init(rawValue:))
            ?? PadKeyWidth.defaultValue
        settings.oneHandedWidth = oneHandedWidthSpec.normalize(
            numberValue(value(oneHandedWidthSpec.key)) ?? oneHandedWidthSpec.defaultValue
        )
        settings.keyboardHeight = keyboardHeightSpec.normalize(
            numberValue(value(keyboardHeightSpec.key)) ?? keyboardHeightSpec.defaultValue
        )
    }

    /// A stored number, or a string that parses as one; nil if missing or unparseable.
    internal static func numberValue(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber: number.doubleValue
        case let string as String: Double(string)
        default: nil
        }
    }

    /// A stored flag, or a string like "YES"/"1"/"true" (launch arguments arrive as strings).
    internal static func boolValue(_ value: Any?) -> Bool? {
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
    func save(to store: UserDefaults? = sharedDefaults()) {
        guard let store else { return }
        store.set(keyRepeatDelay, forKey: Self.keyRepeatDelaySpec.key)
        store.set(keyRepeatRate, forKey: Self.keyRepeatRateSpec.key)
        store.set(wordDeleteEnabled, forKey: BoolKey.wordDeleteEnabled)
        store.set(learningEnabled, forKey: BoolKey.learningEnabled)
        store.set(learnedDataInBackups, forKey: BoolKey.learnedDataInBackups)
        store.set(learnPhrases, forKey: BoolKey.learnPhrases)
        store.set(lockWordLists, forKey: BoolKey.lockWordLists)
        store.set(predictionsEnabled, forKey: BoolKey.predictionsEnabled)
        store.set(typingSuggestionsEnabled, forKey: BoolKey.typingSuggestionsEnabled)
        store.set(autocorrectEnabled, forKey: BoolKey.autocorrectEnabled)
        store.set(correctionStrength.rawValue, forKey: CorrectionStrength.key)
        store.set(offensiveWords.rawValue, forKey: OffensiveWordSetting.key)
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
        store.set(swipeUpToCapitalize, forKey: BoolKey.swipeUpToCapitalize)
        store.set(symbolHintsShown, forKey: BoolKey.symbolHintsShown)
        store.set(stickyShift, forKey: BoolKey.stickyShift)
        store.set(stickyNumbers, forKey: BoolKey.stickyNumbers)
        store.set(tapDriftThreshold, forKey: Self.tapDriftThresholdSpec.key)
        store.set(trailFadeDuration, forKey: Self.trailFadeDurationSpec.key)
        store.set(trailWidth, forKey: Self.trailWidthSpec.key)
        store.set(trailOpacity, forKey: Self.trailOpacitySpec.key)
        saveLayoutSettings(to: store)
    }

    private func saveLayoutSettings(to store: UserDefaults) {
        store.set(hand.rawValue, forKey: Hand.key)
        store.set(primaryLanguage.rawValue, forKey: KeyboardLanguage.primaryKey)
        store.set(
            Self.normalizedEnabledLanguages(enabledLanguages, primary: primaryLanguage).map(\.rawValue),
            forKey: KeyboardLanguage.enabledKey
        )
        let encodedLayouts = Dictionary(uniqueKeysWithValues: languageLayouts.compactMap { pair -> (String, String)? in
            guard pair.key.allowedLayouts.contains(pair.value) else { return nil }
            return (pair.key.rawValue, pair.value.rawValue)
        })
        store.set(encodedLayouts, forKey: KeyboardLanguage.layoutsKey)
        store.set(letterLayout.rawValue, forKey: LetterLayout.key)
        store.set(padKeyWidth.rawValue, forKey: PadKeyWidth.key)
        store.set(wideScreenKeys.rawValue, forKey: WideScreenKeys.key)
        store.set(wideScreenPortraitKeys.rawValue, forKey: WideScreenKeys.portraitKey)
        store.set(uppercaseKeys, forKey: BoolKey.uppercaseKeys)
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
            BoolKey.lockWordLists,
            BoolKey.predictionsEnabled, BoolKey.typingSuggestionsEnabled, BoolKey.autocorrectEnabled,
            CorrectionStrength.key, OffensiveWordSetting.key, BoolKey.doubleSpacePeriodEnabled,
            BoolKey.smartPunctuationEnabled,
            BoolKey.liveSwipePreview, BoolKey.swipeUpToCapitalize,
            BoolKey.symbolHintsShown, BoolKey.uppercaseKeys, BoolKey.stickyShift, BoolKey.stickyNumbers,
            Hand.key, KeyboardLanguage.primaryKey, KeyboardLanguage.enabledKey, KeyboardLanguage.layoutsKey,
            LetterLayout.key,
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
