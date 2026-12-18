@testable import Cursive
import Foundation
import Testing

@MainActor
struct ExternalLinksTests {
    @Test func appStoreReviewAndDictionarySourceLinksAreValidHTTPSURLs() throws {
        let review = try #require(ExternalLinks.appStoreReview)
        #expect(review.scheme == "https")
        #expect(review.host() == "apps.apple.com")
        #expect(review.absoluteString.contains("6834829912"))
        #expect(review.absoluteString.contains("action=write-review"))

        let dictionaryLinks = [
            ExternalLinks.frequencyWords,
            ExternalLinks.heliBoardDictionaries,
            ExternalLinks.leipzigCorpora,
            ExternalLinks.kaikki,
            ExternalLinks.scowl,
            ExternalLinks.hunspellDictionaries,
        ]
        for candidate in dictionaryLinks {
            let url = try #require(candidate)
            #expect(url.scheme == "https")
        }
    }

    @Test func aboutViewBuildsWithRateSection() {
        _ = AboutView()
    }
}
