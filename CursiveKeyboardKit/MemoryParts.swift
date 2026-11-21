#if DEBUG
    import Darwin
    import Foundation

    /// Where the memory footprint goes, for the swipe log of development builds (user,
    /// 2026-11-20: the phone's log showed ~10–15 MB more than an Instruments trace of the same
    /// keyboard; `decisions.md`). Debug builds only: none of this is compiled into Release, so
    /// no App Store build has it. Numbers only, in MB.
    public struct MemoryParts: Codable, Equatable, Sendable {
        /// What iOS compares with the extension's limit, and its highest so far.
        public var footprintMB: Double
        public var peakMB: Double
        /// Anonymous memory in use, compressed memory, file-backed pages, reusable (freed
        /// malloc pages), purgeable memory that counts.
        public var internalMB: Double
        public var compressedMB: Double
        public var externalMB: Double
        public var reusableMB: Double
        public var purgeableMB: Double
        /// Memory the kernel charges to graphics, media and neural work (with what's compressed).
        public var graphicsMB: Double
        public var mediaMB: Double
        public var neuralMB: Double
        /// Private dirty plus swapped pages by VM tag, from walking the address space:
        /// "malloc" (all malloc zones), "untagged" (mostly libraries' writable data) and
        /// "tag<N>" for the rest (`mach/vm_statistics.h`: 21 IOKit, 30 stack, ...). Tags under
        /// 0.25 MB are summed in "other".
        public var dirtyByTag: [String: Double]
        public var dirtyMB: Double
        /// What the walk cost.
        public var walkMs: Double

        /// The walk is taken at most once a minute (it visits every region): from the first
        /// swipe after the keyboard starts, recorded with the swipe after it, then now and again.
        static let interval: TimeInterval = 60
        nonisolated(unsafe) static var lastSample: TimeInterval?

        /// The walk takes ~45 ms on the phone (2026-11-20), too long for the main thread between
        /// swipes: it runs on a background queue, and its result goes with the next swipe.
        nonisolated(unsafe) private static var pending: MemoryParts?
        private static let lock = NSLock()

        /// The last walk's result, if not yet recorded; starts a new walk when one is due.
        public static func sampleIfDue(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> MemoryParts? {
            let taken = lock.withLock {
                defer { pending = nil }
                return pending
            }
            if isDue(now: now, last: lastSample) {
                lastSample = now
                DispatchQueue.global(qos: .utility).async {
                    let parts = Self.now()
                    lock.withLock { pending = parts }
                }
            }
            return taken
        }

        static func isDue(now: TimeInterval, last: TimeInterval?) -> Bool {
            last.map { now - $0 >= interval } ?? true
        }

        public static func now() -> MemoryParts {
            let start = ProcessInfo.processInfo.systemUptime
            let info = vmInfo()
            let (byTag, dirty) = dirtyPagesByTag()
            let mb = { (bytes: Double) in (bytes / 1_048_576 * 10).rounded() / 10 }
            let int = { (value: Int64) in mb(Double(max(0, value))) }
            let tags = byTag.reduce(into: [String: Double]()) { result, entry in
                let size = mb(entry.value)
                if size >= 0.25 {
                    result[entry.key] = size
                } else {
                    result["other", default: 0] += size
                }
            }.mapValues { ($0 * 10).rounded() / 10 }
            return MemoryParts(
                footprintMB: mb(Double(info.phys_footprint)), peakMB: int(info.ledger_phys_footprint_peak),
                internalMB: mb(Double(info.internal)), compressedMB: mb(Double(info.compressed)),
                externalMB: mb(Double(info.external)), reusableMB: mb(Double(info.reusable)),
                purgeableMB: int(info.ledger_purgeable_nonvolatile + info.ledger_purgeable_novolatile_compressed),
                graphicsMB: int(info.ledger_tag_graphics_footprint + info.ledger_tag_graphics_footprint_compressed),
                mediaMB: int(info.ledger_tag_media_footprint + info.ledger_tag_media_footprint_compressed),
                neuralMB: int(info.ledger_tag_neural_footprint + info.ledger_tag_neural_footprint_compressed),
                dirtyByTag: tags, dirtyMB: mb(dirty),
                walkMs: ((ProcessInfo.processInfo.systemUptime - start) * 10000).rounded() / 10
            )
        }

        private static func vmInfo() -> task_vm_info_data_t {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return info
        }

        /// Private dirty and swapped bytes per tag name, and their total.
        private static func dirtyPagesByTag() -> ([String: Double], Double) {
            var byTag: [String: Double] = [:]
            var total = 0.0
            var address: vm_address_t = 0
            var size: vm_size_t = 0
            var depth: natural_t = 0
            let page = Double(getpagesize())
            let countSize = MemoryLayout<vm_region_submap_info_data_64_t>.size / MemoryLayout<natural_t>.size
            for _ in 0 ..< 100_000 {
                var info = vm_region_submap_info_data_64_t()
                var count = mach_msg_type_number_t(countSize)
                let result = withUnsafeMutablePointer(to: &info) { pointer in
                    pointer.withMemoryRebound(to: integer_t.self, capacity: countSize) {
                        vm_region_recurse_64(mach_task_self_, &address, &size, &depth, $0, &count)
                    }
                }
                guard result == KERN_SUCCESS else { break }
                if info.is_submap != 0 {
                    depth += 1
                    continue
                }
                let mode = Int32(info.share_mode)
                if mode == SM_PRIVATE || mode == SM_COW || mode == SM_PRIVATE_ALIASED {
                    let bytes = Double(info.pages_dirtied + info.pages_swapped_out) * page
                    if bytes > 0 {
                        byTag[name(ofTag: info.user_tag), default: 0] += bytes
                        total += bytes
                    }
                }
                address += size
            }
            return (byTag, total)
        }

        private static func name(ofTag tag: UInt32) -> String {
            switch tag {
            case 0: "untagged"
            case 1 ... 13: "malloc"
            default: "tag\(tag)"
            }
        }
    }
#endif
