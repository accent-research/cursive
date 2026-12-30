@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@Suite(.serialized) @MainActor
struct URLBarTests {
    private static let https = "https" + "://"
    private static let http = "http" + "://"

    private func withHarness(
        text: String = "",
        configure: (FakeTextField) -> Void = { _ in },
        body: (KeyboardHarness) throws -> Void
    ) throws {
        let harness = try KeyboardHarness(text: text)
        configure(harness.field)
        harness.controller.textDidChange(nil)
        harness.controller.flushBarWork()
        defer {
            harness.close()
        }
        try body(harness)
    }

    @Test(arguments: [UIKeyboardType.webSearch, .URL, .emailAddress])
    func typedAndSwipedPeriodsDoNotInsertSpacesInAddressFields(_ keyboardType: UIKeyboardType) throws {
        try withHarness(configure: { $0.keyboardType = keyboardType }, body: { keyboard in
            keyboard.type("github.com")
            #expect(keyboard.text == "github.com")
            keyboard.send()
            keyboard.swipe("github")
            keyboard.type(".")
            keyboard.swipe("com")
            #expect(keyboard.text == "github.com")
        })
    }

    @Test func urlContentTypeAndBrowserOmniboxSuppressPeriodSpacesButKeepSearchSpaces() throws {
        try withHarness(configure: { $0.textContentType = .URL }, body: { keyboard in
            #expect(keyboard.controller.isSensitiveField)
            keyboard.swipe("github")
            keyboard.type(".")
            keyboard.swipe("com")
            #expect(keyboard.text == "github.com")
        })

        try withHarness(
            configure: { field in
                field.keyboardType = .default
                field.returnKeyType = .go
                field.autocapitalizationType = .none
            },
            body: { keyboard in
                keyboard.swipe("github")
                keyboard.type(".")
                keyboard.swipe("com")
                #expect(keyboard.text == "github.com")
                keyboard.send()
                keyboard.swipe("hello")
                keyboard.swipe("world")
                #expect(keyboard.text == "hello world")
            }
        )

        try withHarness(configure: { $0.keyboardType = .webSearch }, body: { keyboard in
            keyboard.swipe("hello")
            keyboard.swipe("world")
            #expect(keyboard.text == "hello world")
        })
    }

    @Test func inlineURLTokensSuppressPeriodSpacesAndSentenceCapsInProse() throws {
        try withHarness(configure: { $0.autocapitalizationType = .sentences }, body: { keyboard in
            keyboard.type("Check " + Self.https + "github.")
            keyboard.swipe("com")
            #expect(keyboard.text == "Check " + Self.https + "github.com")
            keyboard.send()
            keyboard.type("Visit www.github.")
            keyboard.swipe("com")
            #expect(keyboard.text == "Visit www.github.com")
            keyboard.send()
            keyboard.type("hello.")
            keyboard.swipe("world")
            #expect(keyboard.text == "Hello. World")
        })
    }

    @Test func urlContextBarOffersPrefixAndTLDChipsInAddressFields() throws {
        let configurations: [(FakeTextField) -> Void] = [
            { field in field.keyboardType = .URL },
            { field in field.keyboardType = .webSearch },
            { field in field.textContentType = .URL },
            { field in
                field.keyboardType = .default
                field.returnKeyType = .go
                field.autocapitalizationType = .none
            },
        ]
        for configure in configurations {
            try withHarness(configure: configure, body: { keyboard in
                let bar = keyboard.controller.suggestionBar
                #expect(bar.shownTitles == [Self.http, Self.https, "www."])
                #expect(bar.tapAction(at: 1))
                keyboard.controller.flushBarWork()
                #expect(keyboard.text == Self.https)
                #expect(bar.shownTitles == [nil, "www.", nil])

                keyboard.send()
                keyboard.type("ht")
                #expect(bar.shownTitles == [Self.http, Self.https, nil])
                #expect(bar.tapAction(at: 1))
                keyboard.controller.flushBarWork()
                #expect(keyboard.text == Self.https)

                keyboard.send()
                keyboard.type("ww")
                #expect(bar.shownTitles == [nil, "www.", ".com"])
                #expect(bar.tapAction(at: 1))
                keyboard.controller.flushBarWork()
                #expect(keyboard.text == "www.")
            })
        }
    }

    @Test func urlContextBarHandlesDomainsTrailingDotsCompletedTLDsAndSearchSpaces() throws {
        try withHarness(configure: { $0.keyboardType = .webSearch }, body: { keyboard in
            let bar = keyboard.controller.suggestionBar
            keyboard.type("github")
            #expect(bar.shownTitles == [".org", ".com", ".net"])
            keyboard.type(".")
            #expect(bar.shownTitles == [".org", ".com", ".net"])
            #expect(bar.tapAction(at: 1))
            keyboard.controller.flushBarWork()
            #expect(keyboard.text == "github.com")
            #expect(bar.shownTitles == [nil, nil, nil])

            keyboard.send()
            keyboard.type("hello ")
            #expect(bar.shownTitles == [nil, nil, nil])
        })
    }

    @Test func inlineSchemeHelperAppearsOnlyInOrdinaryFields() throws {
        try withHarness(configure: { $0.autocapitalizationType = .sentences }, body: { keyboard in
            let bar = keyboard.controller.suggestionBar
            keyboard.type("Check https:")
            #expect(bar.shownTitles == [Self.http, Self.https, nil])
            #expect(bar.tapAction(at: 1))
            keyboard.controller.flushBarWork()
            #expect(keyboard.text == "Check " + Self.https)
        })

        let blocked: [(FakeTextField) -> Void] = [
            { field in field.autocorrectionType = .no },
            { field in field.isSecureTextEntry = true },
            { field in field.keyboardType = .emailAddress },
            { field in field.textContentType = .username },
        ]
        for configure in blocked {
            try withHarness(configure: configure, body: { keyboard in
                keyboard.type("https:")
                #expect(keyboard.controller.suggestionBar.shownTitles == [nil, nil, nil])
            })
        }
    }

    @Test func cleanLinkChipStripsTrackingParamsAndUndoesWithOneBackspace() throws {
        let dirty = Self.https + "example.com/article?id=42&utm_source=social&fbclid=abc#top"
        let clean = Self.https + "example.com/article?id=42#top"

        for keyboardType in [UIKeyboardType.default, .URL] {
            try withHarness(text: dirty, configure: { $0.keyboardType = keyboardType }, body: { keyboard in
                let bar = keyboard.controller.suggestionBar
                #expect(bar.shownTitles == [nil, "Clean link", nil])
                #expect(bar.tapAction(at: 1))
                keyboard.controller.flushBarWork()
                #expect(keyboard.text == clean)
                #expect(bar.shownTitles != [nil, "Clean link", nil])

                keyboard.tap(.backspace)
                #expect(keyboard.text == dirty)
            })
        }

        try withHarness(text: dirty, configure: { $0.isSecureTextEntry = true }, body: { keyboard in
            #expect(keyboard.controller.suggestionBar.shownTitles == [nil, nil, nil])
        })
    }

    @Test func cleanLinkChipCanonicalizesPathTrackedAmazonURLAndUndoes() throws {
        let dirty = Self.https + "www.amazon.com/Some-Product/dp/B08N5WRWNW/ref=sr_1_3"
        let clean = Self.https + "www.amazon.com/dp/B08N5WRWNW"
        try withHarness(text: dirty, body: { keyboard in
            let bar = keyboard.controller.suggestionBar
            #expect(bar.shownTitles == [nil, "Clean link", nil])
            #expect(bar.tapAction(at: 1))
            keyboard.controller.flushBarWork()
            #expect(keyboard.text == clean)
            #expect(bar.shownTitles != [nil, "Clean link", nil])

            keyboard.tap(.backspace)
            #expect(keyboard.text == dirty)
        })
    }
}
