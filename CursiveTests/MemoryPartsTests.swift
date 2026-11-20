@testable import CursiveKeyboardKit
import Foundation
import Testing

#if DEBUG
    /// The footprint's parts in the swipe log (debug builds only; user, 2026-11-20: the
    /// phone's log showed ~10–15 MB more than a trace of the same keyboard).
    struct MemoryPartsTests {
        @Test func thePartsAddUpToAPlausibleFootprint() throws {
            let parts = MemoryParts.now()
            #expect(parts.footprintMB > 1)
            #expect(parts.peakMB >= parts.footprintMB - 0.1)
            #expect(parts.internalMB > 0)
            #expect(parts.dirtyMB > 0)
            #expect(parts.dirtyByTag["malloc", default: 0] > 0)
            #expect(parts.walkMs >= 0)
            // Round trip, as stored in the swipe log.
            let data = try JSONEncoder().encode(parts)
            #expect(try JSONDecoder().decode(MemoryParts.self, from: data) == parts)
        }

        @Test func theWalkIsTakenAtMostOnceAMinute() {
            #expect(MemoryParts.isDue(now: 100, last: nil), "the first swipe after launch")
            #expect(!MemoryParts.isDue(now: 130, last: 100))
            #expect(MemoryParts.isDue(now: 161, last: 100))
        }

        @Test func theDeviceRecordCarriesTheParts() throws {
            var device = SwipeCollection.Device.now()
            device.memory = MemoryParts.now()
            let data = try JSONEncoder().encode(device)
            #expect(try JSONDecoder().decode(SwipeCollection.Device.self, from: data).memory == device.memory)
        }
    }
#endif
