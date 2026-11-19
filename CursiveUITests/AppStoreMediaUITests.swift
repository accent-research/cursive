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

    /// The still shots: a swipe under way (trail and live preview), the bar after it, the
    /// sentence typed.
    func testScreenshots() throws {
        try openTryIt()
        swipe("cursive")
        swipe("is")
        swipe("your")
        // Mid-swipe: the trail behind the thumb and the live preview in the bar.
        swipe("keyboard", shotAt: 0.85) { self.shot("1-swiping") }
        Thread.sleep(forTimeInterval: 0.6)
        shot("2-sentence")
        // The app's own pages.
        page("3-themes", through: ["themeLink", "Light Mode"])
        page(
            "4-dictionary",
            through: ["learningLink", "personalDictionaryLink", "builtInDictionaryLink"],
            settle: 3,
            arguments: ["-CursiveUITestSearch", "swipe"]
        )
        page("5-privacy", through: ["aboutLink"], scroll: 260)
    }

    /// Relaunches the app, taps through the links, and takes a shot of the page reached.
    /// `links` are identifiers, or the visible text of a row; `scroll` drags the last page up
    /// that many points.
    private func page(
        _ name: String,
        through links: [String],
        settle: TimeInterval = 1.5,
        arguments: [String] = [],
        scroll: Int = 0
    ) {
        launch(extra: arguments)
        for link in links {
            let byIdentifier = app.descendants(matching: .any)[link].firstMatch
            let byText = app.staticTexts[link].firstMatch
            for _ in 0 ..< 3 where !byIdentifier.waitForExistence(timeout: 2) && !byText.exists {
                app.swipeUp()
            }
            (byIdentifier.exists ? byIdentifier : byText).tap()
            Thread.sleep(forTimeInterval: 0.8)
        }
        if scroll > 0 {
            // A measured drag (a swipe flings too far): the page moves up `scroll` points.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            start.press(
                forDuration: 0.1,
                thenDragTo: start.withOffset(CGVector(dx: 0, dy: -CGFloat(scroll))),
                withVelocity: 300,
                thenHoldForDuration: 0.5
            )
        }
        Thread.sleep(forTimeInterval: settle)
        shot(name)
    }

    /// The app, freshly launched in test mode. On the iPad the keys are split (the shots show
    /// two-thumb typing there).
    private func launch(extra: [String] = []) {
        app.terminate()
        var arguments = ["-CursiveUITest", "YES", "-CursiveUITestText", ""] + extra
        if UIDevice.current.userInterfaceIdiom == .pad {
            arguments += ["-padKeyWidth", "split"]
        }
        app.launchArguments = arguments
        app.launch()
        _ = app.descendants(matching: .any)["tryItField"].firstMatch.waitForExistence(timeout: 5)
    }

    /// The preview video's actions; the script records the screen around them.
    func testVideo() throws {
        try openTryIt()
        // The script cuts the recording from here.
        print("CURSIVE_MEDIA_START \(Date().timeIntervalSince1970)")
        Thread.sleep(forTimeInterval: 1.0)
        for word in ["cursive", "swipe", "is", "your", "keyboard"] {
            swipe(word)
            Thread.sleep(forTimeInterval: 0.5)
        }
        print("CURSIVE_MEDIA_END \(Date().timeIntervalSince1970)")
        Thread.sleep(forTimeInterval: 2.0)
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
        guard key.waitForExistence(timeout: 10) else {
            throw XCTSkip("Cursive isn't the keyboard on this simulator (run prepare-ui-test-simulator.sh)")
        }
        Thread.sleep(forTimeInterval: 1.0)
    }

    private func centre(_ identifier: String) -> CGPoint {
        let frame = app.descendants(matching: .any)[identifier].firstMatch.frame
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func tap(_ identifier: String) {
        let element = app.descendants(matching: .any)[identifier].firstMatch
        if element.exists {
            element.tap()
        }
    }

    /// Kept as a test attachment (the runner can't write to the Mac); the script exports it.
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: - Swipes

    /// Swipes `word` through its letters' key centres on a smooth curve at a thumb's pace.
    /// With `whileSwiping`, that runs when the word is `shotAt` of the way through (for a shot
    /// with the trail and preview showing).
    private func swipe(_ word: String, shotAt: Double = 0, whileSwiping: (() -> Void)? = nil) {
        var points = word.map { centre("key-\($0)") }
        // A doubled letter ("ll") is a small loop on the key, as a thumb does it.
        var expanded: [CGPoint] = []
        for (index, point) in points.enumerated() {
            if index > 0, point == points[index - 1] {
                expanded.append(CGPoint(x: point.x + 6, y: point.y - 6))
            }
            expanded.append(point)
        }
        points = expanded
        let samples = Self.curve(through: points, spacing: 10)
        let speed: CGFloat = 450 // points per second, a thumb at an easy pace
        let gap = splitGap()
        var path = PointerPath(touchAt: samples[0], offset: 0)
        var time: TimeInterval = 0.06
        for (previous, point) in zip(samples, samples.dropFirst()) {
            // One finger crosses the split iPad's gap in no time, as if the other thumb went
            // on: the keyboard reads every point in the gap as the keys' middle, and a finger
            // crawling across it read "cursive" as "cottage" (2026-11-19). Two simulated thumbs
            // didn't work: XCTest lands every finger of a gesture at its start, so the second
            // thumb's landing can't wait for its letter (stray letters typed).
            let inGap = gap.map { $0.contains(previous.x) && $0.contains(point.x) } ?? false
            time += inGap ? 0.001 : Double(hypot(point.x - previous.x, point.y - previous.y) / speed)
            // A thumb slows down at each letter: a short dwell there ("swipe" read as "swore").
            if points.contains(where: { hypot($0.x - point.x, $0.y - point.y) < 6 }) {
                time += 0.05
            }
            path.move(to: point, at: time)
        }
        path.liftUp(at: time + 0.02)
        if let whileSwiping {
            // The touch plays out on another thread while this one takes the shot mid-hold.
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) let held = path
            Thread.detachNewThread {
                PointerPath.synthesize([held], name: "swipe \(word)")
                done.signal()
            }
            Thread.sleep(forTimeInterval: time * shotAt)
            whileSwiping()
            done.wait()
        } else {
            PointerPath.synthesize([path], name: "swipe \(word)")
        }
        Thread.sleep(forTimeInterval: 0.3)
    }

    /// The split keyboard's gap between its halves (screen x), or nil when the keys aren't split.
    private func splitGap() -> ClosedRange<CGFloat>? {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return nil }
        let frame = { (key: String) in self.app.descendants(matching: .any)["key-\(key)"].firstMatch.frame }
        let leftEnd = ["t", "g", "v"].map { frame($0).maxX }.max() ?? 0
        let rightStart = ["y", "h", "b"].map { frame($0).minX }.min() ?? 0
        return rightStart > leftEnd + 20 ? leftEnd ... rightStart : nil
    }

    /// Straight lines between the points, sampled about every `spacing` points, with the
    /// corners rounded a little (a Catmull-Rom curve overshot sharp turns: "swipe" read as "store").
    static func curve(through points: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        guard points.count > 1 else { return points }
        var result = [points[0]]
        for index in 0 ..< points.count - 1 {
            let a = points[index], b = points[index + 1]
            let steps = max(2, Int(hypot(b.x - a.x, b.y - a.y) / spacing))
            for step in 1 ... steps {
                let t = CGFloat(step) / CGFloat(steps)
                result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        // Light smoothing: each inner point moves a third of the way to its neighbours' middle.
        guard result.count > 2 else { return result }
        var smoothed = result
        for index in 1 ..< result.count - 1 {
            let mid = CGPoint(
                x: (result[index - 1].x + result[index + 1].x) / 2,
                y: (result[index - 1].y + result[index + 1].y) / 2
            )
            smoothed[index] = CGPoint(
                x: result[index].x + (mid.x - result[index].x) / 3,
                y: result[index].y + (mid.y - result[index].y) / 3
            )
        }
        return smoothed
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
