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
            let base = LocaleMediaSpec.unshiftedBase(for: scalar, layoutID: spec.layoutID) ?? scalar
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
            } else if let base = LocaleMediaSpec.unshiftedBase(for: scalar, layoutID: spec.layoutID) {
                quickTap("key-shift", pressDuration: 0.045, after: 0.07)
                quickTap("key-\(base)", pressDuration: 0.05, after: charDelay)
            } else {
                quickTap("key-\(scalar)", pressDuration: 0.05, after: charDelay)
            }
        }
    }

    func tapComposedWord(_ text: String, charDelay: TimeInterval) {
        for scalar in text.unicodeScalars {
            quickTap("key-\(scalar)", pressDuration: 0.05, after: charDelay)
        }
    }

    func recordZhuyinVideo(_ sentences: [LocaleMediaSpec.ComposedSentence]) -> Date {
        var neededKeys = Set<String>(["key-space"])
        var needsNumbers = false
        for sentence in sentences {
            for word in sentence.words {
                for scalar in word.keys.unicodeScalars {
                    neededKeys.insert("key-\(scalar)")
                }
            }
            if case .numbersPunctuation = sentence.terminator {
                needsNumbers = true
            }
        }
        if needsNumbers {
            neededKeys.insert("key-layer-numbers")
        }
        for id in neededKeys {
            _ = centre(id)
        }
        let keyCount = sentences.flatMap(\.words).reduce(0) { $0 + $1.keys.unicodeScalars.count + 1 }
        let charDelay = min(0.26, max(0.14, 13.5 / Double(max(1, keyCount))))
        let startedAt = Date()
        print("CURSIVE_MEDIA_START \(startedAt.timeIntervalSince1970)")
        Thread.sleep(forTimeInterval: 0.45)
        for (sentenceIndex, sentence) in sentences.enumerated() {
            let isLast = sentenceIndex == sentences.count - 1
            for word in sentence.words {
                tapComposedWord(word.keys, charDelay: charDelay)
                quickTap("key-space", pressDuration: 0.05, after: 0.16)
            }
            finishSentence(sentence.terminator, lastWord: "", lastSeed: 0, isLastSentence: isLast)
        }
        return startedAt
    }

    func flickKanaWord(_ text: String, charDelay: TimeInterval) {
        for char in text {
            guard let step = LocaleMediaSpec.kanaFlickStep(for: char) else { continue }
            performKanaFlick(step, delay: charDelay)
        }
    }

    func performKanaFlick(_ step: LocaleMediaSpec.KanaFlickStep, delay: TimeInterval) {
        let afterBase = step.dakutenTaps > 0 ? 0.08 : delay
        if step.direction == .center {
            quickTap("key-\(step.baseKey)", pressDuration: 0.05, after: afterBase)
        } else {
            let start = centre("key-\(step.baseKey)")
            let offset: CGVector = switch step.direction {
            case .center: .zero
            case .left: CGVector(dx: -34, dy: 0)
            case .up: CGVector(dx: 0, dy: -34)
            case .right: CGVector(dx: 34, dy: 0)
            case .down: CGVector(dx: 0, dy: 34)
            }
            let end = CGPoint(x: start.x + offset.dx, y: start.y + offset.dy)
            let path = PointerPath(touchAt: toPortrait(start), offset: 0)
            path.move(to: toPortrait(end), at: 0.06)
            path.liftUp(at: 0.08)
            PointerPath.synthesize([path], name: "flick \(step.baseKey)")
            Thread.sleep(forTimeInterval: afterBase)
        }
        for idx in 0 ..< step.dakutenTaps {
            let isLastTap = idx == step.dakutenTaps - 1
            quickTap("key-゛", pressDuration: 0.05, after: isLastTap ? delay : 0.08)
        }
    }

    func recordKanaFlickVideo(_ sentences: [LocaleMediaSpec.ComposedSentence]) -> Date {
        var neededKeys = Set<String>(["key-space", "key-゛", "key-、"])
        for sentence in sentences {
            for word in sentence.words {
                for char in word.keys {
                    if let step = LocaleMediaSpec.kanaFlickStep(for: char) {
                        neededKeys.insert("key-\(step.baseKey)")
                    }
                }
            }
        }
        for id in neededKeys {
            _ = centre(id)
        }
        let stepCount = sentences.flatMap(\.words).reduce(0) { total, word in
            total + word.keys.reduce(0) { $0 + 1 + (LocaleMediaSpec.kanaFlickStep(for: $1)?.dakutenTaps ?? 0) } + 1
        }
        let charDelay = min(0.28, max(0.15, 13.5 / Double(max(1, stepCount))))
        let startedAt = Date()
        print("CURSIVE_MEDIA_START \(startedAt.timeIntervalSince1970)")
        Thread.sleep(forTimeInterval: 0.45)
        for (sentenceIndex, sentence) in sentences.enumerated() {
            let isLast = sentenceIndex == sentences.count - 1
            for word in sentence.words {
                flickKanaWord(word.keys, charDelay: charDelay)
                quickTap("key-space", pressDuration: 0.05, after: 0.16)
            }
            if case let .numbersPunctuation(symbol) = sentence.terminator,
               let punctChar = symbol.first,
               let step = LocaleMediaSpec.kanaFlickStep(for: punctChar)
            {
                performKanaFlick(step, delay: isLast ? 0.45 : 0.22)
            } else {
                finishSentence(sentence.terminator, lastWord: "", lastSeed: 0, isLastSentence: isLast)
            }
        }
        return startedAt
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

    func waitForExpectedTop1(_ expected: String?, arrivalTime: TimeInterval) {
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
