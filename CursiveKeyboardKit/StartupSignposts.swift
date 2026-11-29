import Darwin
import Foundation
import os

/// Log lines for the keyboard's start-up (subsystem `net.willis936.cursive`, category `Startup`):
/// each step with the milliseconds since the keyboard process started, so a cold start (a new
/// process) and a warm one (a new controller in the same process) can be told apart and timed.
/// Never text or words. Debug builds only, like `SwipeSignposts`: in Release the calls compile to
/// nothing, unless built with `STARTUP_TIMING` to time a Release build
/// (`SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) STARTUP_TIMING'`; never for TestFlight) (user, 2026-11-29: "Why is there such a long delay to bring the keyboard up?").
///
/// Watch on a simulator: `xcrun simctl spawn <device> log stream --level info --predicate
/// 'subsystem == "net.willis936.cursive" AND category == "Startup"'`.
public nonisolated enum StartupSignposts {
    #if DEBUG || STARTUP_TIMING
        static let logger = Logger(subsystem: "net.willis936.cursive", category: "Startup")

        /// When this process started, from the kernel (wall-clock seconds).
        static let processStart: Double = {
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date().timeIntervalSince1970 }
            let start = info.kp_proc.p_un.__p_starttime
            return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        }()
    #endif

    /// Logs `step` with the time since the process started.
    @inline(__always)
    public static func mark(_ step: StaticString) {
        #if DEBUG || STARTUP_TIMING
            let millis = (Date().timeIntervalSince1970 - processStart) * 1000
            logger.info(
                "startup \(step, privacy: .public) process+\(millis, format: .fixed(precision: 1), privacy: .public) ms"
            )
        #endif
    }
}
