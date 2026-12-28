import XCTest

/// Touch-synthesis and sentence-completion helpers for `AppStoreMediaUITests`.
extension AppStoreMediaUITests {
    func finishSentence(
        _ terminator: LocaleMediaSpec.SentenceTerminator,
        lastWord: String,
        lastSeed: UInt64,
        isLastSentence: Bool
    ) {
        switch terminator {
        case .doubleSpace:
            let spaceTiming = HumanSwipePath.doubleSpaceTiming(seed: lastSeed)
            quickTap("key-space", pressDuration: spaceTiming.press1, after: spaceTiming.gap)
            let after = isLastSentence
                ? 0.45
                : HumanSwipePath.wordPause(after: lastWord, endOfSentence: true, seed: lastSeed)
            quickTap("key-space", pressDuration: spaceTiming.press2, after: after)
        case let .numbersPunctuation(symbol):
            quickTap("key-layer-numbers", after: 0.18)
            let symID = "key-\(symbol)"
            let symRect = app.descendants(matching: .any)[symID].firstMatch.frame
            let symPath = PointerPath(touchAt: toPortrait(CGPoint(x: symRect.midX, y: symRect.midY)), offset: 0)
            symPath.liftUp(at: 0.06)
            PointerPath.synthesize([symPath], name: "tap \(symID)")
            Thread.sleep(forTimeInterval: 0.18)
            if !isLastSentence {
                let anchor = app.descendants(matching: .any)["key-\(spec.anchorKey)"].firstMatch
                if !anchor.exists {
                    let letters = app.descendants(matching: .any)["key-layer-letters"].firstMatch.frame
                    let back = PointerPath(
                        touchAt: toPortrait(CGPoint(x: letters.midX, y: letters.midY)), offset: 0
                    )
                    back.liftUp(at: 0.06)
                    PointerPath.synthesize([back], name: "tap key-layer-letters")
                    Thread.sleep(forTimeInterval: 0.16)
                }
            } else {
                Thread.sleep(forTimeInterval: 0.45)
            }
        }
    }

    func recordTapVideo(_ text: String) -> Date {
        var neededKeys = Set<String>(["key-space", "key-shift"])
        for scalar in text.unicodeScalars where scalar != " " {
            let base = LocaleMediaSpec.thaiUnshiftedBase[scalar] ?? scalar
            neededKeys.insert("key-\(base)")
        }
        for id in neededKeys {
            _ = centre(id)
        }
        let startedAt = Date()
        print("CURSIVE_MEDIA_START \(startedAt.timeIntervalSince1970)")
        Thread.sleep(forTimeInterval: 0.45)
        let scalarCount = max(1, text.unicodeScalars.count)
        let targetDelay = min(0.26, max(0.14, 14.5 / Double(scalarCount)))
        tapText(text, charDelay: targetDelay)
        Thread.sleep(forTimeInterval: 0.45)
        return startedAt
    }

    func tapText(_ text: String, charDelay: TimeInterval) {
        for scalar in text.unicodeScalars {
            if scalar == " " {
                quickTap("key-space", pressDuration: 0.05, after: charDelay)
            } else if let base = LocaleMediaSpec.thaiUnshiftedBase[scalar] {
                quickTap("key-shift", pressDuration: 0.045, after: 0.07)
                quickTap("key-\(base)", pressDuration: 0.05, after: charDelay)
            } else {
                quickTap("key-\(scalar)", pressDuration: 0.05, after: charDelay)
            }
        }
    }

    struct SwipeOptions {
        var parameters: HumanSwipeParameters = .screenshot
        var after: TimeInterval = 0.25
        var gesture: SwipeGestureKind = .normal
        var expectedTop1: String?
    }

    func swipe(
        _ word: String,
        seed: UInt64,
        options: SwipeOptions = .init(),
        whileSwiping: (() -> Void)? = nil
    ) {
        let centres = word.map { centre("key-\($0)") }
        let excursion: SwipeExcursionGeometry? = if options.gesture != .normal {
            barExcursionGeometry()
        } else {
            nil
        }
        let samples = HumanSwipePath.generate(
            through: centres, keySize: keySize(), seed: seed,
            parameters: options.parameters, gesture: options.gesture, excursion: excursion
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
            for step in 1 ... 34 {
                time += 0.05
                let offset = CGFloat(step % 2 == 0 ? 1 : -1) * 1.5
                path.move(to: CGPoint(x: lastPoint.x + offset, y: lastPoint.y), at: time)
            }
        }
        path.liftUp(at: time + options.parameters.liftUpSettle)
        if let whileSwiping {
            let done = DispatchSemaphore(value: 0)
            let held = path
            Thread.detachNewThread {
                PointerPath.synthesize([held], name: "swipe \(word)")
                done.signal()
            }
            waitForExpectedTop1(options.expectedTop1, arrivalTime: arrivalTime)
            whileSwiping()
            done.wait()
        } else {
            PointerPath.synthesize([path], name: "swipe \(word)")
        }
        Thread.sleep(forTimeInterval: options.after)
    }

    private func barExcursionGeometry() -> SwipeExcursionGeometry {
        let bar = app.descendants(matching: .any)["suggestionScroll"].firstMatch.frame
        return SwipeExcursionGeometry(
            barMinY: bar.minY, barMaxY: bar.maxY,
            boardMinX: bar.minX, boardMaxX: bar.maxX
        )
    }

    private func waitForExpectedTop1(_ expected: String?, arrivalTime: TimeInterval) {
        guard let expected, !expected.isEmpty else {
            Thread.sleep(forTimeInterval: arrivalTime * 1.20 + 0.08)
            return
        }
        Thread.sleep(forTimeInterval: arrivalTime * 0.95)
        let deadline = Date().addingTimeInterval(2.2)
        let centerSlot = app.descendants(matching: .any)["suggestion1"].firstMatch
        let needle = expected.trimmingCharacters(in: .whitespacesAndNewlines)
        while Date() < deadline {
            let label = centerSlot.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty,
               label.localizedCaseInsensitiveCompare(needle) == .orderedSame
               || label.localizedCaseInsensitiveContains(needle)
            {
                Thread.sleep(forTimeInterval: 0.05)
                return
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        print("CURSIVE_MEDIA_TOP1_TIMEOUT expected=\(needle) actual=\(centerSlot.label)")
    }
}

/// XCTest's touch-path synthesis (`XCPointerEventPath`, `XCSynthesizedEventRecord`), reached
/// through the Objective-C runtime: not public API, used only here, in a test that isn't
/// shipped. Points are in screen coordinates, portrait.
struct PointerPath: @unchecked Sendable {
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
