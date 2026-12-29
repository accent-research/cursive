@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Every numeric setting at, beyond and between its extremes, plus storage round trips.
@MainActor
struct KeyboardSettingsTests {
    /// A throwaway defaults suite, so tests never touch the real App Group.
    private func makeStore() throws -> UserDefaults {
        let name = "CursiveTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        store.removePersistentDomain(forName: name)
        return store
    }

    @Test func defaultsMatchRequirements() {
        let settings = KeyboardSettings.defaults
        #expect(settings.keyRepeatDelay == 0.2)
        #expect(settings.keyRepeatRate == 25)
        #expect(settings.wordDeleteEnabled)
        #expect(settings.wordDeleteDelay == 1.0)
        #expect(settings.wordDeleteStartRate == 5)
        #expect(settings.wordDeleteAcceleration == 5)
        #expect(settings.wordDeleteMaxRate == 15)
        #expect(settings.longPressDelay == 0.2)
        #expect(settings.spaceCursorSpeed == 1.0)
        #expect(settings.spaceCursorStep == 9)
        #expect(settings.typoUsesPerDay == 4)
        #expect(settings.predictionsEnabled)
        #expect(settings.typingSuggestionsEnabled)
        #expect(settings.autocorrectEnabled)
        #expect(settings.correctionStrength == .balanced)
        #expect(settings.offensiveWords == .slurs)
        #expect(OffensiveWordSetting.asUsual.title == "Unfiltered")
        #expect(settings.doubleSpacePeriodEnabled)
        #expect(settings.smartPunctuationEnabled)
        #expect(settings.trailFadeDuration == 0.35)
        #expect(settings.trailWidth == 12)
        #expect(settings.trailOpacity == 0.4)
        #expect(settings.liveSwipePreview)
        #expect(settings.swipeUpToCapitalize)
        #expect(settings.symbolHintsShown)
        #expect(!settings.stickyShift)
        #expect(!settings.stickyNumbers)
        #expect(!settings.lockWordLists)
        #expect(settings.tapDriftThreshold == 1.0)
        #expect(settings.hand == .right)
        #expect(settings.oneHandedWidth == 0.8)
    }

    @Test(arguments: KeyboardSettings.allNumericSpecs)
    func defaultIsInRangeAndOnGrid(spec: NumericSettingSpec) {
        #expect(spec.range.contains(spec.defaultValue))
        #expect(spec.normalize(spec.defaultValue) == spec.defaultValue)
    }

    @Test(arguments: KeyboardSettings.allNumericSpecs)
    func extremesAreKept(spec: NumericSettingSpec) {
        #expect(spec.normalize(spec.range.lowerBound) == spec.range.lowerBound)
        #expect(spec.normalize(spec.range.upperBound) == spec.range.upperBound)
    }

    @Test(arguments: KeyboardSettings.allNumericSpecs)
    func outOfRangeIsClamped(spec: NumericSettingSpec) {
        #expect(spec.normalize(spec.range.lowerBound - 1000) == spec.range.lowerBound)
        #expect(spec.normalize(spec.range.upperBound + 1000) == spec.range.upperBound)
        #expect(spec.normalize(-.infinity) == spec.defaultValue)
        #expect(spec.normalize(.infinity) == spec.defaultValue)
        #expect(spec.normalize(.nan) == spec.defaultValue)
    }

    @Test(arguments: KeyboardSettings.allNumericSpecs)
    func valuesSnapToResolution(spec: NumericSettingSpec) {
        // A value a hair off a grid point (what slider float drift produces) snaps back.
        let onGrid = spec.range.lowerBound + spec.resolution
        let normalized = spec.normalize(onGrid + spec.resolution * 0.1)
        #expect(abs(normalized - onGrid) < 1e-9)
    }

    @Test func propertySettersClamp() {
        var settings = KeyboardSettings()
        settings.keyRepeatDelay = 0
        settings.keyRepeatRate = 1000
        settings.wordDeleteDelay = -5
        settings.wordDeleteStartRate = 0
        settings.wordDeleteAcceleration = 999
        settings.wordDeleteMaxRate = 999
        settings.longPressDelay = 5
        settings.spaceCursorSpeed = 0
        settings.tapDriftThreshold = 10
        #expect(settings.keyRepeatDelay == 0.1)
        #expect(settings.keyRepeatRate == 40)
        #expect(settings.wordDeleteDelay == 0.2)
        #expect(settings.wordDeleteStartRate == 1)
        #expect(settings.wordDeleteAcceleration == 30)
        #expect(settings.wordDeleteMaxRate == 30)
        #expect(settings.longPressDelay == 1.0)
        #expect(settings.spaceCursorSpeed == 0.25)
        #expect(settings.tapDriftThreshold == 2.5)
        settings.tapDriftThreshold = 0.2
        #expect(settings.tapDriftThreshold == 1.0)
    }

    @Test func cursorStepAtExtremes() {
        var settings = KeyboardSettings()
        settings.spaceCursorSpeed = 0.25
        #expect(settings.spaceCursorStep == 36)
        settings.spaceCursorSpeed = 4
        #expect(settings.spaceCursorStep == 2.25)
    }

    @Test func emptyStoreLoadsDefaults() throws {
        #expect(try KeyboardSettings.load(from: makeStore()) == .defaults)
        #expect(KeyboardSettings.load(from: nil) == .defaults)
    }

    @Test(arguments: [true, false])
    func roundTripsAtExtremes(useMinimums: Bool) throws {
        func pick(_ spec: NumericSettingSpec) -> Double {
            useMinimums ? spec.range.lowerBound : spec.range.upperBound
        }
        var settings = KeyboardSettings()
        settings.keyRepeatDelay = pick(KeyboardSettings.keyRepeatDelaySpec)
        settings.keyRepeatRate = pick(KeyboardSettings.keyRepeatRateSpec)
        settings.wordDeleteEnabled = !useMinimums
        settings.predictionsEnabled = !useMinimums
        settings.typingSuggestionsEnabled = useMinimums
        settings.autocorrectEnabled = !useMinimums
        settings.correctionStrength = useMinimums ? .eager : .cautious
        settings.offensiveWords = useMinimums ? .asUsual : .slursAndProfanity
        settings.doubleSpacePeriodEnabled = useMinimums
        settings.smartPunctuationEnabled = !useMinimums
        settings.wordDeleteDelay = pick(KeyboardSettings.wordDeleteDelaySpec)
        settings.wordDeleteStartRate = pick(KeyboardSettings.wordDeleteStartRateSpec)
        settings.wordDeleteAcceleration = pick(KeyboardSettings.wordDeleteAccelerationSpec)
        settings.wordDeleteMaxRate = pick(KeyboardSettings.wordDeleteMaxRateSpec)
        settings.longPressDelay = pick(KeyboardSettings.longPressDelaySpec)
        settings.spaceCursorSpeed = pick(KeyboardSettings.spaceCursorSpeedSpec)
        settings.typoUsesPerDay = pick(KeyboardSettings.typoUsesPerDaySpec)
        settings.trailFadeDuration = pick(KeyboardSettings.trailFadeDurationSpec)
        settings.trailWidth = pick(KeyboardSettings.trailWidthSpec)
        settings.trailOpacity = pick(KeyboardSettings.trailOpacitySpec)
        settings.liveSwipePreview = useMinimums
        settings.swipeUpToCapitalize = !useMinimums
        settings.symbolHintsShown = useMinimums
        settings.stickyShift = !useMinimums
        settings.stickyNumbers = useMinimums
        settings.lockWordLists = !useMinimums
        settings.tapDriftThreshold = pick(KeyboardSettings.tapDriftThresholdSpec)
        settings.hand = useMinimums ? .left : .right
        settings.oneHandedWidth = pick(KeyboardSettings.oneHandedWidthSpec)
        settings.keyboardHeight = pick(KeyboardSettings.keyboardHeightSpec)
        settings.letterLayout = useMinimums ? .kasroz : .dvorak

        let store = try makeStore()
        settings.save(to: store)
        #expect(KeyboardSettings.load(from: store) == settings)
    }

    @Test func loadsLaunchArgumentStyleStrings() throws {
        let store = try makeStore()
        store.set("40", forKey: "keyRepeatRate")
        store.set("0.15", forKey: "longPressDelay")
        store.set("NO", forKey: "wordDeleteEnabled")
        store.set("garbage", forKey: "keyRepeatDelay")
        store.set("9999", forKey: "wordDeleteMaxRate")
        store.set("reckless", forKey: "correctionStrength")
        store.set("unfiltered", forKey: "offensiveWords")
        store.set("both", forKey: "hand")
        let settings = KeyboardSettings.load(from: store)
        #expect(settings.correctionStrength == .balanced)
        #expect(settings.offensiveWords == .asUsual)
        store.set("asUsual", forKey: "offensiveWords")
        #expect(KeyboardSettings.load(from: store).offensiveWords == .asUsual)
        store.set("unknown", forKey: "offensiveWords")
        #expect(KeyboardSettings.load(from: store).offensiveWords == .slurs)
        #expect(settings.hand == .right)
        #expect(settings.keyRepeatRate == 40)
        #expect(settings.longPressDelay == 0.15)
        #expect(!settings.wordDeleteEnabled)
        #expect(settings.keyRepeatDelay == KeyboardSettings.defaults.keyRepeatDelay)
        #expect(settings.wordDeleteMaxRate == 30)
    }

    @Test func sharedFileRoundTripsSettingsAndWipeRequest() throws {
        let store = try makeStore()
        var settings = KeyboardSettings()
        settings.predictionsEnabled = false
        settings.typingSuggestionsEnabled = false
        settings.autocorrectEnabled = false
        settings.correctionStrength = .eager
        settings.offensiveWords = .asUsual
        settings.doubleSpacePeriodEnabled = false
        settings.smartPunctuationEnabled = false
        settings.keyRepeatRate = 33
        settings.typoUsesPerDay = 7
        settings.trailWidth = 20
        settings.liveSwipePreview = false
        settings.swipeUpToCapitalize = false
        settings.symbolHintsShown = false
        settings.stickyShift = true
        settings.stickyNumbers = true
        settings.lockWordLists = true
        settings.tapDriftThreshold = 1.6
        settings.hand = .left
        settings.oneHandedWidth = 0.7
        settings.save(to: store)
        KeyboardSettings.requestLearnedDataWipe(at: Date(timeIntervalSince1970: 1_800_000_000), in: store)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID()).plist")
        defer { try? FileManager.default.removeItem(at: url) }
        KeyboardSettings.writeSharedFile(from: store, to: url)
        let values = try #require(KeyboardSettings.sharedFileValues(at: url))
        #expect(KeyboardSettings.load(values: values) == settings)
        #expect(KeyboardSettings.learnedDataWipeRequest(values: values) == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(KeyboardSettings.load(values: [:]) == .defaults)
    }

    /// Every key `save` writes reaches the keyboard: a setting missing from `storedKeys` would
    /// be saved by the app but never copied into the shared file.
    @Test func sharedFileCarriesEverySavedKey() throws {
        let store = try makeStore()
        KeyboardSettings.defaults.save(to: store)
        // A suite's dictionary also holds global defaults: subtract an empty suite's.
        let baseline = try Set(makeStore().dictionaryRepresentation().keys)
        let saved = Set(store.dictionaryRepresentation().keys).subtracting(baseline)
        #expect(!saved.isEmpty)
        #expect(
            saved.isSubset(of: Set(KeyboardSettings.storedKeys)),
            "missing: \(saved.subtracting(KeyboardSettings.storedKeys))"
        )
    }
}
