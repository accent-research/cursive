@testable import CursiveKeyboardKit
import Testing
import UIKit

/// The bottom rows of web-address, email and web-search fields (user, 2026-11-28: "Is there
/// another keyboard layout that should be supported for web address entry that has a period
/// accessible on the right?").
extension KeyboardLayoutTests {
    private func bottom(_ keys: FieldKeys, globe: Bool = false, mirrored: Bool = false,
                        dismissKey: Bool = false, layer: KeyboardLayer = .letters) -> [KeySpec] {
        KeyboardLayout.rows(
            for: layer, showGlobe: globe, mirrored: mirrored, dismissKey: dismissKey, fieldKeys: keys
        ).last ?? []
    }

    @Test func webAddressesGetDotSlashAndDotCom() {
        let row = bottom(.url)
        #expect(row.map(\.action) == [
            .switchLayer(.numbers), .emoji, .character("."), .character("/"), .character(".com"), .returnKey,
        ])
        #expect(!row.contains { $0.action == .space })
    }

    @Test func emailGetsAtAndDotRightOfTheSpaceBar() {
        #expect(bottom(.email).map(\.action) == [
            .switchLayer(.numbers), .emoji, .space, .character("@"), .character("."), .returnKey,
        ])
    }

    @Test func webSearchGetsADotRightOfTheSpaceBar() {
        #expect(bottom(.webSearch, globe: true).map(\.action) == [
            .switchLayer(.numbers), .nextKeyboard, .emoji, .space, .character("."), .returnKey,
        ])
    }

    /// Apple's keyboard, measured in letter-key widths (iPhone 18 Pro Max simulator, iOS 27.2,
    /// 2026-11-29; user: "The spacebar and period spacing feels very off in the web browser address
    /// field", then "It should just look and feel like the first party keyboard"). Every field row
    /// keeps the emoji key; Cursive had dropped it and sized `.` and return differently.
    @Test func fieldRowsMatchApplesKeyWidths() {
        func widths(_ keys: FieldKeys) -> [CGFloat] {
            bottom(keys).map { ($0.width * 100).rounded() / 100 }
        }
        #expect(widths(.webSearch) == [1.25, 1.25, 4.75, 1, 1.75])
        #expect(widths(.email) == [1.25, 1.25, 2.5, 1.25, 1.25, 2.5])
        #expect(widths(.url) == [1.25, 1.25, 1.67, 1.67, 1.67, 2.5])
    }

    /// Where the globe and the iPad's hide key leave too little room, the emoji key gives way
    /// rather than squeezing the field's keys below a key and a quarter.
    @Test func crowdedFieldRowsDropTheEmojiKey() {
        #expect(!bottom(.email, globe: true, dismissKey: true).contains { $0.action == .emoji })
        #expect(!bottom(.url, globe: true, dismissKey: true).contains { $0.action == .emoji })
        #expect(bottom(.webSearch, globe: true, dismissKey: true).contains { $0.action == .emoji })
    }

    @Test func fieldRowsFillTheWidth() {
        for keys in [FieldKeys.url, .email, .webSearch] {
            for globe in [false, true] {
                for dismissKey in [false, true] {
                    let row = bottom(keys, globe: globe, dismissKey: dismissKey)
                    #expect(abs(row.reduce(0) { $0 + $1.width } - 10) < 0.001, "\(keys) \(globe) \(dismissKey)")
                    #expect(row.allSatisfy { $0.width >= 1 }, "\(keys) \(globe) \(dismissKey)")
                }
            }
        }
    }

    @Test func leftHandMirrorsTheFieldRow() {
        #expect(bottom(.email, mirrored: true).map(\.action) == [
            .returnKey, .character("."), .character("@"), .space, .emoji, .switchLayer(.numbers),
        ])
    }

    /// Only the letters: 123 and #+= keep their usual bottom row.
    @Test func otherLayersKeepTheirBottomRow() {
        #expect(bottom(.url, layer: .numbers) == bottom(.standard, layer: .numbers))
        #expect(bottom(.standard).contains { $0.action == .emoji })
    }

    @Test func dotComOffersOtherEndings() {
        #expect(KeyboardLayout.popupCharacters(for: ".com", layer: .letters) == [".org", ".net", ".edu", ".us"])
    }
}
