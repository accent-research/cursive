import XCTest

/// App Store screenshots and preview videos made by `scripts/app-store-media.sh`: Cursive typing
/// in the app's Try it field across all supported App Store Connect locales. Skipped in ordinary
/// test runs (needs `CURSIVE_MEDIA`).
///
/// Swipes are real touches along curved paths through the letters, synthesised with XCTest's
/// event records (`XCPointerEventPath`); tap-only layouts (such as Thai Kedmanee) tap out
/// realistic human-cadence text instead of swiping.
@MainActor
final class AppStoreMediaUITests: XCTestCase {
    var app = XCUIApplication()
    var keyFrames: [String: CGRect] = [:]
    var landscapeHeight: CGFloat?

    var spec: LocaleMediaSpec {
        LocaleMediaSpec.forASCLocale(ProcessInfo.processInfo.environment["CURSIVE_MEDIA_LOCALE"] ?? "en-US")
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["CURSIVE_MEDIA"] != nil else {
            throw XCTSkip("Run by scripts/app-store-media.sh")
        }
    }

    /// iPad only, before the shots: Settings -> Multitasking & Gestures -> Full Screen Apps. A new
    /// iPad simulator has windowed apps, and a window turned to landscape slid off behind the
    /// keyboard (2026-11-19). Launches Settings in English so selectors work across locales.
    func testFullScreenApps() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launchArguments = ["-AppleLanguages", "(en)"]
        settings.launchQuietly()
        let row = settings.staticTexts["Multitasking & Gestures"].firstMatch
        if !row.waitForExistence(timeout: 5) {
            let search = settings.searchFields.firstMatch
            search.tap()
            search.typeText("Multitasking")
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Multitasking & Gestures in Settings")
        row.tap()
        let fullScreen = settings.descendants(matching: .any)["Full Screen Apps"].firstMatch
        XCTAssertTrue(fullScreen.waitForExistence(timeout: 5), "no Full Screen Apps choice")
        fullScreen.tap()
        Thread.sleep(forTimeInterval: 1)
        settings.terminate()
    }

    /// The still shots: live typing/swipe shot, themes, dictionary, privacy,
    /// and landscape full-width on wide screens.
    func testScreenshots() throws {
        try performSentence(shot: "1-swiping")
        page("3-themes", through: ["themeLink", "lightThemeLink", "theme-Solarized Dark"], scrollToTop: true)
        page(
            "4-dictionary", through: ["learningLink", "personalDictionaryLink", "builtInDictionaryLink"],
            settle: 3, arguments: ["-CursiveUITestSearch", spec.dictionarySearch]
        )
        let privacyScroll = app.windows.firstMatch.frame.height < 720 ? 305 : 260
        page("5-privacy", through: ["aboutLink"], scroll: privacyScroll)
        guard app.windows.firstMatch.frame.width >= 600 else { return }
        defer { XCUIDevice.shared.orientation = .portrait }
        try performSentence(shot: "6-landscape", landscape: true)
    }

    /// Dark Mode shot (and Split keyboard landscape dark on wide screens). The script sets
    /// simulator appearance dark first (`simctl ui appearance dark`).
    func testDarkScreenshots() throws {
        try performSentence(shot: "2-dark")
        guard app.windows.firstMatch.frame.width >= 600 else { return }
        defer { XCUIDevice.shared.orientation = .portrait }
        try performSentence(
            shot: "7-landscape-dark", landscape: true, extraArguments: ["-padKeyWidth", "split"]
        )
    }

    /// Optional Dark Mode settings pages exported solely for the website (`--site-dark`).
    /// Run while the simulator appearance is already `dark`.
    func testSiteDarkPages() throws {
        page("3-themes-dark", through: ["themeLink", "darkThemeLink", "theme-Solarized Dark"], scrollToTop: true)
        page(
            "4-dictionary-dark", through: ["learningLink", "personalDictionaryLink", "builtInDictionaryLink"],
            settle: 3, arguments: ["-CursiveUITestSearch", spec.dictionarySearch]
        )
        let privacyScroll = app.windows.firstMatch.frame.height < 720 ? 305 : 260
        page("5-privacy-dark", through: ["aboutLink"], scroll: privacyScroll)
    }

    private func performSentence(
        shot name: String, landscape: Bool = false, extraArguments: [String] = []
    ) throws {
        XCUIDevice.shared.orientation = .portrait
        landscapeHeight = nil
        try openTryIt(extra: extraArguments)
        if landscape {
            XCUIDevice.shared.orientation = .landscapeLeft
            Thread.sleep(forTimeInterval: 2.0)
            keyFrames = [:]
            landscapeHeight = app.windows.firstMatch.frame.height
        }
        switch spec.inputMode {
        case let .swipe(words, _, _, _):
            for word in words.dropLast() {
                swipe(word.keys, seed: HumanSwipePath.seed(for: word.keys, occurrence: 0))
            }
            if let last = words.last {
                let options = SwipeOptions(expectedTop1: last.expected)
                swipe(last.keys, seed: HumanSwipePath.seed(for: last.keys, occurrence: 0), options: options) {
                    self.shot(name)
                }
            }
        case let .tapOnly(prefix, _, _, _, _):
            tapText(prefix, charDelay: 0.09)
            Thread.sleep(forTimeInterval: 0.35)
            shot(name)
        case let .zhuyin(words, _, _, _):
            for word in words.dropLast() {
                tapComposedWord(word.keys, charDelay: 0.09)
                quickTap("key-space", pressDuration: 0.05, after: 0.14)
            }
            if let last = words.last {
                tapComposedWord(last.keys, charDelay: 0.09)
                waitForExpectedTop1(last.expected, arrivalTime: 0.15)
                shot(name)
            }
        case let .kanaFlick(words, _, _, _):
            for word in words.dropLast() {
                flickKanaWord(word.keys, charDelay: 0.11)
                quickTap("key-space", pressDuration: 0.05, after: 0.14)
            }
            if let last = words.last {
                flickKanaWord(last.keys, charDelay: 0.11)
                waitForExpectedTop1(last.expected, arrivalTime: 0.15)
                shot(name)
            }
        }
    }

    /// Relaunches the app, taps through the links, and takes a shot of the page reached.
    func page(
        _ name: String, through links: [String], settle: TimeInterval = 1.5,
        arguments: [String] = [], scroll: Int = 0, scrollToTop: Bool = false
    ) {
        launch(extra: ["-CursiveUITestNoFocus", "YES"] + arguments)
        var scrolledDown = false
        for link in links {
            let byIdentifier = app.descendants(matching: .any)[link].firstMatch
            let byText = app.staticTexts[link].firstMatch
            var scrolledForLink = false
            for _ in 0 ..< 6 {
                let idReady = byIdentifier.waitForExistence(timeout: 1.5) && byIdentifier.isHittable
                let textReady = byText.exists && byText.isHittable
                if idReady || textReady { break }
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)))
                scrolledForLink = true
            }
            scrolledDown = scrolledDown || scrolledForLink
            (byIdentifier.exists ? byIdentifier : byText).tap()
            Thread.sleep(forTimeInterval: 0.8)
        }
        if scrollToTop, scrolledDown {
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
            top.press(forDuration: 0.05, thenDragTo: bottom)
        }
        if scroll > 0 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            start.press(
                forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -CGFloat(scroll))),
                withVelocity: 300, thenHoldForDuration: 0.5
            )
        }
        Thread.sleep(forTimeInterval: settle)
        shot(name)
    }

    func launch(extra: [String] = []) {
        app.terminate()
        keyFrames = [:]
        app.launchArguments = [
            "-CursiveUITest", "YES",
            "-CursiveUITestResetThemes", "YES",
            "-CursiveUITestText", "",
            "-primaryLanguage", spec.languageID,
            "-letterLayout", spec.layoutID,
        ] + extra
        app.launchQuietly()
        _ = app.descendants(matching: .any)["tryItField"].firstMatch.waitForExistence(timeout: 5)
    }

    /// The preview video's actions; `scripts/app-store-media.sh` records the screen around them.
    func testVideo() throws {
        try openTryIt()
        let expected: String
        let startedAt: Date
        switch spec.inputMode {
        case let .swipe(_, _, sentences, expectedVideo):
            expected = expectedVideo
            startedAt = recordSwipeVideo(sentences)
        case let .tapOnly(_, _, _, videoText, expectedVideo):
            expected = expectedVideo
            startedAt = recordTapVideo(videoText)
        case let .zhuyin(_, _, sentences, expectedVideo):
            expected = expectedVideo
            startedAt = recordZhuyinVideo(sentences)
        case let .kanaFlick(_, _, sentences, expectedVideo):
            expected = expectedVideo
            startedAt = recordKanaFlickVideo(sentences)
        }
        let endedAt = Date()
        print("CURSIVE_MEDIA_END \(endedAt.timeIntervalSince1970)")
        let elapsed = endedAt.timeIntervalSince(startedAt)
        Thread.sleep(forTimeInterval: max(3.5, 18.0 - elapsed))
        let typed = app.descendants(matching: .any)["tryItField"].firstMatch.value as? String ?? ""
        XCTAssertEqual(typed.trimmingCharacters(in: .whitespaces), expected)
    }

    private func recordSwipeVideo(_ sentences: [LocaleMediaSpec.SwipeSentence]) -> Date {
        var letterKeys = Set<Character>()
        var needsNumbersLayer = false
        for sentence in sentences {
            for word in sentence.words {
                letterKeys.formUnion(word.keys)
            }
            if case .numbersPunctuation = sentence.terminator {
                needsNumbersLayer = true
            }
        }
        for letter in letterKeys {
            _ = centre("key-\(letter)")
        }
        _ = keySize()
        _ = centre("key-space")
        if needsNumbersLayer {
            _ = centre("key-layer-numbers")
        }
        var occurrences: [String: Int] = [:]
        let startedAt = Date()
        print("CURSIVE_MEDIA_START \(startedAt.timeIntervalSince1970)")
        Thread.sleep(forTimeInterval: 0.45)
        for (sentenceIndex, sentence) in sentences.enumerated() {
            let isLastSentence = sentenceIndex == sentences.count - 1
            var lastSeed: UInt64 = 0
            for (wordIndex, word) in sentence.words.enumerated() {
                let count = occurrences[word.keys, default: 0]
                occurrences[word.keys] = count + 1
                let seed = HumanSwipePath.seed(for: word.keys, occurrence: count)
                lastSeed = seed
                let isLastWord = wordIndex == sentence.words.count - 1
                let after = isLastWord
                    ? 0.12
                    : HumanSwipePath.wordPause(after: word.keys, endOfSentence: false, seed: seed)
                let options = SwipeOptions(parameters: .default, after: after, gesture: word.gesture)
                swipe(word.keys, seed: seed, options: options)
            }
            finishSentence(sentence.terminator, lastWord: sentence.words.last?.keys ?? "",
                           lastSeed: lastSeed, isLastSentence: isLastSentence)
        }
        return startedAt
    }

}

extension AppStoreMediaUITests {
    func openTryIt(extra: [String] = []) throws {
        launch(extra: extra)
        let space = app.descendants(matching: .any)["key-space"].firstMatch
        let anchor = app.descendants(matching: .any)["key-\(spec.anchorKey)"].firstMatch
        if !space.waitForExistence(timeout: 3) {
            let firstButton = app.buttons.firstMatch
            if firstButton.exists && firstButton.isHittable {
                let tryIt = app.descendants(matching: .any)["tryItField"].firstMatch
                if !tryIt.isHittable {
                    firstButton.tap()
                }
            }
        }
        guard (space.exists || space.waitForExistence(timeout: 27))
            && (anchor.exists || anchor.waitForExistence(timeout: 5))
        else {
            XCTFail(
                "Cursive's keyboard didn't come up for \(spec.ascLocale) "
                    + "(key-space=\(space.exists), key-\(spec.anchorKey)=\(anchor.exists))"
            )
            throw XCTSkip("no keyboard")
        }
        Thread.sleep(forTimeInterval: 1.0)
    }

    /// Refreshes only the Light Mode Themes screenshot (`--themes-only`).
    func testThemesOnly() {
        page("3-themes", through: ["themeLink", "lightThemeLink", "theme-Solarized Dark"], scrollToTop: true)
    }

    /// Refreshes only the Dark Mode Themes screenshot for the website (`--themes-only --site-dark`).
    func testSiteDarkThemesOnly() {
        page("3-themes-dark", through: ["themeLink", "darkThemeLink", "theme-Solarized Dark"], scrollToTop: true)
    }

    /// Refreshes only the Light Mode Privacy screenshot (`--privacy-only`).
    func testPrivacyOnly() {
        let privacyScroll = app.windows.firstMatch.frame.height < 720 ? 305 : 260
        page("5-privacy", through: ["aboutLink"], scroll: privacyScroll)
    }

    /// Refreshes only the Dark Mode Privacy screenshot for the website (`--privacy-only --site-dark`).
    func testSiteDarkPrivacyOnly() {
        let privacyScroll = app.windows.firstMatch.frame.height < 720 ? 305 : 260
        page("5-privacy-dark", through: ["aboutLink"], scroll: privacyScroll)
    }

    func keyFrame(_ identifier: String) -> CGRect {
        if let known = keyFrames[identifier] { return known }
        let rect = app.descendants(matching: .any)[identifier].firstMatch.frame
        keyFrames[identifier] = rect
        return rect
    }

    func centre(_ identifier: String) -> CGPoint {
        let rect = keyFrame(identifier)
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    func keySize() -> CGSize {
        let size = keyFrame("key-\(spec.anchorKey)").size
        return size.width > 1 && size.height > 1 ? size : CGSize(width: 38, height: 46)
    }

    func toPortrait(_ point: CGPoint) -> CGPoint {
        guard let landscapeHeight else { return point }
        return CGPoint(x: landscapeHeight - point.y, y: point.x)
    }

    func quickTap(
        _ identifier: String, pressDuration: TimeInterval = 0.06, after: TimeInterval = 0.1
    ) {
        let path = PointerPath(touchAt: toPortrait(centre(identifier)), offset: 0)
        path.liftUp(at: pressDuration)
        PointerPath.synthesize([path], name: "tap \(identifier)")
        Thread.sleep(forTimeInterval: after)
    }

    func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
