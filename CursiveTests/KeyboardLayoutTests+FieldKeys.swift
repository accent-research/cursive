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
            .switchLayer(.numbers), .character("."), .character("/"), .character(".com"), .returnKey,
        ])
        #expect(!row.contains { $0.action == .space })
    }

    @Test func emailGetsAtAndDotRightOfTheSpaceBar() {
        #expect(bottom(.email).map(\.action) == [
            .switchLayer(.numbers), .space, .character("@"), .character("."), .returnKey,
        ])
    }

    @Test func webSearchGetsADotRightOfTheSpaceBar() {
        #expect(bottom(.webSearch, globe: true).map(\.action) == [
            .switchLayer(.numbers), .nextKeyboard, .space, .character("."), .returnKey,
        ])
    }

    @Test func fieldRowsFillTheWidth() {
        for keys in [FieldKeys.url, .email, .webSearch] {
            for globe in [false, true] {
                for dismissKey in [false, true] {
                    let row = bottom(keys, globe: globe, dismissKey: dismissKey)
                    #expect(abs(row.reduce(0) { $0 + $1.width } - 10) < 0.001, "\(keys) \(globe) \(dismissKey)")
                    #expect(row.allSatisfy { $0.width >= 1.25 }, "\(keys) \(globe) \(dismissKey)")
                }
            }
        }
    }

    @Test func leftHandMirrorsTheFieldRow() {
        #expect(bottom(.email, mirrored: true).map(\.action) == [
            .returnKey, .character("."), .character("@"), .space, .switchLayer(.numbers),
        ])
    }

    /// Only the letters: 123 and #+= keep their space bar and emoji key.
    @Test func otherLayersKeepTheirBottomRow() {
        #expect(bottom(.url, layer: .numbers) == bottom(.standard, layer: .numbers))
        #expect(bottom(.standard).contains { $0.action == .emoji })
    }

    @Test func dotComOffersOtherEndings() {
        #expect(KeyboardLayout.popupCharacters(for: ".com", layer: .letters) == [".org", ".net", ".edu", ".us"])
    }
}
