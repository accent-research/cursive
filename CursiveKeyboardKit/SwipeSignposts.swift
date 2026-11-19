import os

/// Performance markers for Instruments (os_signpost and matching log lines, subsystem `net.willis936.cursive`,
/// category `Swipe`): one interval per decoded swipe, with the time of each stage, the models
/// in use and the memory footprint as numbers. Never words or text.
///
/// Debug builds only: in Release (and so in every App Store build) the type compiles to empty
/// functions and nothing is emitted. Recording: `xcrun xctrace record --device <id>
/// --template 'Time Profiler' --attach CursiveKeyboard` (or the os_signpost instrument), see
/// `docs/training-plan.md` → device measurements.
public nonisolated enum SwipeSignposts {
    #if DEBUG
        static let signposter = OSSignposter(subsystem: "net.willis936.cursive", category: "Swipe")
        /// The same numbers as log lines: Instruments sometimes misses a keyboard extension's
        /// signposts (2026-11-13), while its log messages come through.
        static let logger = Logger(subsystem: "net.willis936.cursive", category: "SwipeTiming")
    #endif

    public struct Interval {
        #if DEBUG
            let state: OSSignpostIntervalState
        #endif
    }

    @inline(__always)
    public static func begin() -> Interval {
        #if DEBUG
            Interval(state: signposter.beginInterval("Swipe", id: signposter.makeSignpostID()))
        #else
            Interval()
        #endif
    }

    /// Ends the swipe's interval with its stage times (ms) and setup.
    @inline(__always)
    // Log messages must be single literals, so these lines run long.
    // swiftlint:disable line_length
    static func end(_ interval: Interval, timing: SwipeDecoderEngine.Timing, encoder: String, context: String) {
        #if DEBUG
            logger.notice(
                "swipe encoder=\(encoder, privacy: .public) context=\(context, privacy: .public) inference=\(timing.inference, format: .fixed(precision: 3)) search=\(timing.search, format: .fixed(precision: 3)) rerank=\(timing.context, format: .fixed(precision: 3)) total=\(timing.total, format: .fixed(precision: 3)) footprintMB=\(MemoryFootprint.megabytes(), format: .fixed(precision: 1))"
            )
            signposter.endInterval(
                "Swipe", interval.state,
                "encoder=\(encoder, privacy: .public) context=\(context, privacy: .public) preprocess=\(timing.preprocess, format: .fixed(precision: 3)) inference=\(timing.inference, format: .fixed(precision: 3)) search=\(timing.search, format: .fixed(precision: 3)) rerank=\(timing.context, format: .fixed(precision: 3)) total=\(timing.total, format: .fixed(precision: 3)) footprintMB=\(MemoryFootprint.megabytes(), format: .fixed(precision: 1))"
            )
        #endif
    }

    /// A one-off event, e.g. a model load: name and milliseconds.
    @inline(__always)
    public static func event(_ name: StaticString, milliseconds: Double) {
        #if DEBUG
            logger
                .notice(
                    "load \(name, privacy: .public) ms=\(milliseconds, format: .fixed(precision: 2)) footprintMB=\(MemoryFootprint.megabytes(), format: .fixed(precision: 1))"
                )
            signposter.emitEvent(
                name,
                "ms=\(milliseconds, format: .fixed(precision: 2)) footprintMB=\(MemoryFootprint.megabytes(), format: .fixed(precision: 1))"
            )
        #endif
    } // swiftlint:enable line_length
}
