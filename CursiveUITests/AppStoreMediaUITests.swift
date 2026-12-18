import XCTest

/// App Store screenshots and the preview video (user, 2026-11-15), made by
/// `scripts/app-store-media.sh`: Cursive typing in the app's Try it field (user, 2026-11-15; the
/// shots are made again for every release, docs/app-store.md). Skipped in ordinary test runs (it
/// needs `CURSIVE_MEDIA`).
///
/// Swipes are real touches along curved paths through the letters, synthesised with XCTest's
/// event records (`XCPointerEventPath`); the public API only drags in straight lines.
@MainActor
final class AppStoreMediaUITests: XCTestCase {
    private var app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["CURSIVE_MEDIA"] != nil else {
            throw XCTSkip("Run by scripts/app-store-media.sh")
        }
    }

    /// iPad only, before the shots: Settings → Multitasking & Gestures → Full Screen Apps. A new
    /// iPad simulator has windowed apps, and a window turned to landscape slid off behind the
    /// keyboard (2026-11-19).
    func testFullScreenApps() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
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

    /// The still shots: a swipe under way (trail and live preview), the bar after it, the
    /// sentence typed.
    func testScreenshots() throws {
        try openTryIt()
        swipe("cursive", seed: HumanSwipePath.seed(for: "cursive", occurrence: 0))
        swipe("is", seed: HumanSwipePath.seed(for: "is", occurrence: 0))
        swipe("your", seed: HumanSwipePath.seed(for: "your", occurrence: 0))
        // Mid-swipe: the trail behind the thumb and the live preview in the bar.
        swipe("keyboard", seed: HumanSwipePath.seed(for: "keyboard", occurrence: 0)) { self.shot("1-swiping") }
        Thread.sleep(forTimeInterval: 0.6)
        shot("3-sentence")
        // The app's own pages.
        page("4-themes", through: ["themeLink", "Light Mode"])
        page(
            "5-dictionary", through: ["learningLink", "personalDictionaryLink", "builtInDictionaryLink"],
            settle: 3, arguments: ["-CursiveUITestSearch", "swipe"]
        )
        let privacyScroll = app.windows.firstMatch.frame.height < 720 ? 305 : 260
        page("6-privacy", through: ["aboutLink"], scroll: privacyScroll)
        // Landscape too on the wide screens, the iPad and the iPhone Duo open (user, 2026-11-19),
        // after the portrait shots.
        guard app.windows.firstMatch.frame.width >= 600 else { return }
        defer { XCUIDevice.shared.orientation = .portrait }
        try swipeSentence(shot: "7-landscape", landscape: true)
    }

    /// Dark Mode (user, 2026-11-19: the App Store has no separate dark-mode set, so one shot in
    /// the set): the same swipe with the iPhone dark, second in the list, and in landscape on the
    /// wide screens. The script turns the simulator dark first (`simctl ui appearance dark`):
    /// `XCUIDevice.shared.appearance` stopped taking effect (2026-11-24, every dark shot came out
    /// light).
    func testDarkScreenshots() throws {
        try swipeSentence(shot: "2-dark")
        guard app.windows.firstMatch.frame.width >= 600 else { return }
        defer { XCUIDevice.shared.orientation = .portrait }
        try swipeSentence(shot: "8-landscape-dark", landscape: true)
    }

    /// "Cursive is your keyboard" from a fresh launch, with the shot taken during the last swipe.
    /// Landscape turns the device after launching: launched in landscape, iPadOS opened the app
    /// as a window over the wallpaper. The script turns the landscape shots upright.
    private func swipeSentence(shot name: String, landscape: Bool = false) throws {
        XCUIDevice.shared.orientation = .portrait
        landscapeHeight = nil
        try openTryIt()
        if landscape {
            XCUIDevice.shared.orientation = .landscapeLeft
            Thread.sleep(forTimeInterval: 1.5)
            keyFrames = [:]
            landscapeHeight = app.windows.firstMatch.frame.height
        }
        swipe("cursive", seed: HumanSwipePath.seed(for: "cursive", occurrence: 0))
        swipe("is", seed: HumanSwipePath.seed(for: "is", occurrence: 0))
        swipe("your", seed: HumanSwipePath.seed(for: "your", occurrence: 0))
        swipe("keyboard", seed: HumanSwipePath.seed(for: "keyboard", occurrence: 0)) { self.shot(name) }
    }

    /// Relaunches the app, taps through the links, and takes a shot of the page reached.
    /// `links` are identifiers, or the visible text of a row; `scroll` drags the last page up
    /// that many points.
    private func page(
        _ name: String, through links: [String], settle: TimeInterval = 1.5,
        arguments: [String] = [], scroll: Int = 0
    ) {
        launch(extra: arguments)
        for link in links {
            let byIdentifier = app.descendants(matching: .any)[link].firstMatch
            let byText = app.staticTexts[link].firstMatch
            // Scrolled into view by drags high on the page, clear of the keyboard (a swipe up
            // over the keyboard swipes a word; the 6.3" iPhone needs more than one drag).
            for _ in 0 ..< 6 where !byIdentifier.waitForExistence(timeout: 2) && !byText.exists {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -300)))
            }
            (byIdentifier.exists ? byIdentifier : byText).tap()
            Thread.sleep(forTimeInterval: 0.8)
        }
        if scroll > 0 {
            // A measured drag (a swipe flings too far): the page moves up `scroll` points.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            start.press(
                forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -CGFloat(scroll))),
                withVelocity: 300, thenHoldForDuration: 0.5
            )
        }
        Thread.sleep(forTimeInterval: settle)
        shot(name)
    }

    /// The app, freshly launched in test mode. The iPad's keys are full width, not split (user,
    /// 2026-11-19: the split keys looked odd in the shots, and one finger can't swipe across
    /// the gap the way two thumbs do).
    private func launch(extra: [String] = []) {
        app.terminate()
        keyFrames = [:]
        app.launchArguments = ["-CursiveUITest", "YES", "-CursiveUITestText", ""] + extra
        app.launchQuietly()
        _ = app.descendants(matching: .any)["tryItField"].firstMatch.waitForExistence(timeout: 5)
    }

    /// The preview video's actions; the script records the screen around them.
    func testVideo() throws {
        try openTryIt()
        // The text (user, 2026-11-19): "Cursive swipe is your keyboard. No telemetry. No
        // censorship." Each period by a double space, as a person types it; the capitals come
        // from the keyboard's own automatic capitals.
        let sentences = [["cursive", "swipe", "is", "your", "keyboard"], ["no", "telemetry"], ["no", "censorship"]]
        // Warm key frames before printing CURSIVE_MEDIA_START so accessibility queries do not add
        // dead air to the start of the video.
        for letter in Set(sentences.joined().joined()) {
            _ = centre("key-\(letter)")
        }
        _ = keySize()
        _ = centre("key-space")
        var occurrences: [String: Int] = [:]
        let startedAt = Date()
        // The script cuts the recording from here.
        print("CURSIVE_MEDIA_START \(startedAt.timeIntervalSince1970)")
        Thread.sleep(forTimeInterval: 0.45)
        for (sentenceIndex, words) in sentences.enumerated() {
            let isLastSentence = sentenceIndex == sentences.count - 1
            var lastSentenceSeed: UInt64 = 0
            for (wordIndex, word) in words.enumerated() {
                let count = occurrences[word, default: 0]
                occurrences[word] = count + 1
                let seed = HumanSwipePath.seed(for: word, occurrence: count)
                lastSentenceSeed = seed
                let isLastWord = wordIndex == words.count - 1
                let after = isLastWord
                    ? 0.12
                    : HumanSwipePath.wordPause(after: word, endOfSentence: false, seed: seed)
                swipe(word, parameters: .default, seed: seed, after: after)
            }
            let spaceTiming = HumanSwipePath.doubleSpaceTiming(seed: lastSentenceSeed)
            quickTap("key-space", pressDuration: spaceTiming.press1, after: spaceTiming.gap)
            if isLastSentence {
                quickTap("key-space", pressDuration: spaceTiming.press2, after: 0.45)
            } else {
                let sentencePause = HumanSwipePath.wordPause(
                    after: words.last ?? "", endOfSentence: true, seed: lastSentenceSeed
                )
                quickTap("key-space", pressDuration: spaceTiming.press2, after: sentencePause)
            }
        }
        let endedAt = Date()
        print("CURSIVE_MEDIA_END \(endedAt.timeIntervalSince1970)")
        // Keep the app open past the trimmed clip's end so SpringBoard never enters the recording.
        let elapsed = endedAt.timeIntervalSince(startedAt)
        Thread.sleep(forTimeInterval: max(3.5, 18.0 - elapsed))
        // A misread word fails the run, and the script records it again (the iPad once typed
        // "No treasury"; 2026-11-19).
        let typed = app.descendants(matching: .any)["tryItField"].firstMatch.value as? String ?? ""
        let expected = "Cursive swipe is your keyboard. No telemetry. No censorship."
        XCTAssertEqual(typed.trimmingCharacters(in: .whitespaces), expected)
    }

    // MARK: - Messages

    /// The app with the cursor in Try it and Cursive up.
    private func openTryIt() throws {
        launch()
        let onboarding = app.buttons["Continue"]
        if onboarding.exists {
            onboarding.tap()
        }
        let key = app.descendants(matching: .any)["key-q"].firstMatch
        if !key.waitForExistence(timeout: 3), onboarding.exists {
            onboarding.tap()
        }
        // A failure, not a skip: a skipped run counts as passed, so the script kept no shots
        // and didn't retry (a slow first launch after the simulator restarts; 2026-11-19).
        guard key.exists || key.waitForExistence(timeout: 27) else {
            XCTFail("Cursive's keyboard didn't come up (is it the keyboard? prepare-ui-test-simulator.sh)")
            throw XCTSkip("no keyboard")
        }
        Thread.sleep(forTimeInterval: 1.0)
    }

    /// Key frames, looked up once per launch: each XCTest query takes a good part of a second,
    /// which slowed the preview's words (it ran past App Preview's 30 s; 2026-11-19).
    private var keyFrames: [String: CGRect] = [:]

    private func keyFrame(_ identifier: String) -> CGRect {
        if let known = keyFrames[identifier] { return known }
        let rect = app.descendants(matching: .any)[identifier].firstMatch.frame
        keyFrames[identifier] = rect
        return rect
    }

    private func centre(_ identifier: String) -> CGPoint {
        let rect = keyFrame(identifier)
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    private func keySize() -> CGSize {
        let size = keyFrame("key-g").size
        return size.width > 1 && size.height > 1 ? size : CGSize(width: 38, height: 46)
    }

    /// Set while the device is turned left: the screen's height then, for `toPortrait`.
    private var landscapeHeight: CGFloat?

    /// Synthesized touches take portrait screen points; element frames in landscape are in
    /// landscape points (2026-11-19: touches in any other orientation never arrived).
    private func toPortrait(_ point: CGPoint) -> CGPoint {
        guard let landscapeHeight else { return point }
        return CGPoint(x: landscapeHeight - point.y, y: point.x)
    }

    /// A tap as a synthesized touch, without XCTest's slow element tap.
    private func quickTap(
        _ identifier: String, pressDuration: TimeInterval = 0.06, after: TimeInterval = 0.1
    ) {
        let path = PointerPath(touchAt: toPortrait(centre(identifier)), offset: 0)
        path.liftUp(at: pressDuration)
        PointerPath.synthesize([path], name: "tap \(identifier)")
        Thread.sleep(forTimeInterval: after)
    }

    /// Kept as a test attachment (the runner can't write to the Mac); the script exports it.
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

// MARK: - Swipes

extension AppStoreMediaUITests {
    /// Swipes `word` along a calibrated human trajectory (`HumanSwipePath`). With `whileSwiping`,
    /// holds with a micro-glide near the final key so the trail and live preview show.
    private func swipe(
        _ word: String,
        parameters: HumanSwipeParameters = .screenshot,
        seed: UInt64,
        after: TimeInterval = 0.25,
        shotAt: Double = 0,
        whileSwiping: (() -> Void)? = nil
    ) {
        let centres = word.map { centre("key-\($0)") }
        let samples = HumanSwipePath.generate(
            through: centres, keySize: keySize(), seed: seed, parameters: parameters
        )
        let portraitSamples = samples.map { HumanSwipeSample(point: toPortrait($0.point), time: $0.time) }
        guard let firstSample = portraitSamples.first else { return }

        let path = PointerPath(touchAt: firstSample.point, offset: firstSample.time)
        var time = firstSample.time
        for sample in portraitSamples.dropFirst() {
            path.move(to: sample.point, at: sample.time)
            time = sample.time
        }
        let arrivalTime = time
        if whileSwiping != nil, let lastPoint = portraitSamples.last?.point {
            // Brief settle glide across the final key so live preview finishes decoding while
            // the finger is still down and the amber swipe trail remains visible.
            for step in 1 ... 14 {
                time += 0.05
                let offset = CGFloat(step % 2 == 0 ? 1 : -1) * 1.5
                path.move(to: CGPoint(x: lastPoint.x + offset, y: lastPoint.y), at: time)
            }
        }
        path.liftUp(at: time + parameters.liftUpSettle)
        if let whileSwiping {
            // The touch plays out on another thread while this one takes the shot mid-hold.
            let done = DispatchSemaphore(value: 0)
            let held = path
            Thread.detachNewThread {
                PointerPath.synthesize([held], name: "swipe \(word)")
                done.signal()
            }
            let waitTime = shotAt > 0 ? arrivalTime * shotAt : (arrivalTime * 1.20 + 0.08)
            Thread.sleep(forTimeInterval: waitTime)
            whileSwiping()
            done.wait()
        } else {
            PointerPath.synthesize([path], name: "swipe \(word)")
        }
        Thread.sleep(forTimeInterval: after)
    }
}

/// XCTest's touch-path synthesis (`XCPointerEventPath`, `XCSynthesizedEventRecord`), reached
/// through the Objective-C runtime: not public API, used only here, in a test that isn't
/// shipped. Points are in screen coordinates, portrait.
private struct PointerPath: @unchecked Sendable {
    private let path: NSObject

    init(touchAt point: CGPoint, offset: TimeInterval) {
        let sel = NSSelectorFromString("initForTouchAtPoint:offset:")
        guard let cls = NSClassFromString("XCPointerEventPath") as? NSObject.Type,
              let allocated = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let imp = class_getMethodImplementation(cls, sel)
        else { preconditionFailure("XCTest's XCPointerEventPath is missing") }
        typealias Init = @convention(c) (AnyObject, Selector, CGPoint, Double) -> NSObject
        path = unsafeBitCast(imp, to: Init.self)(allocated, sel, point, offset)
    }

    func move(to point: CGPoint, at offset: TimeInterval) {
        let sel = NSSelectorFromString("moveToPoint:atOffset:")
        typealias Move = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
        unsafeBitCast(path.method(for: sel), to: Move.self)(path, sel, point, offset)
    }

    func liftUp(at offset: TimeInterval) {
        let sel = NSSelectorFromString("liftUpAtOffset:")
        typealias Lift = @convention(c) (AnyObject, Selector, Double) -> Void
        unsafeBitCast(path.method(for: sel), to: Lift.self)(path, sel, offset)
    }

    /// Plays the paths together, as one gesture (several fingers).
    static func synthesize(_ paths: [PointerPath], name: String) {
        let initSel = NSSelectorFromString("initWithName:interfaceOrientation:")
        guard let cls = NSClassFromString("XCSynthesizedEventRecord") as? NSObject.Type,
              let allocated = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let imp = class_getMethodImplementation(cls, initSel)
        else { preconditionFailure("XCTest's XCSynthesizedEventRecord is missing") }
        typealias Init = @convention(c) (AnyObject, Selector, NSString, Int) -> NSObject
        let record = unsafeBitCast(imp, to: Init.self)(
            allocated, initSel, name as NSString, UIInterfaceOrientation.portrait.rawValue
        )
        for path in paths {
            record.perform(NSSelectorFromString("addPointerEventPath:"), with: path.path)
        }
        let synth = NSSelectorFromString("synthesizeWithError:")
        typealias Synthesize = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool
        var error: NSError?
        _ = unsafeBitCast(record.method(for: synth), to: Synthesize.self)(record, synth, &error)
        if let error {
            print("Touch synthesis failed: \(error)")
        }
    }
}
