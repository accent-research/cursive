@testable import CursiveKeyboardKit
import Foundation
import Testing

struct URLCleanerTests {
    private static let https = "https" + "://"
    private static let http = "http" + "://"

    @Test func stripsTrackingParamsAndPreservesFunctionalQueryAndFragment() throws {
        let url = Self.https + "example.com/watch?v=abc%20123&utm_source=news&utm_medium=email&fbclid=xyz&si=99#t=42"
        let result = try #require(URLCleaner.cleanTrailingURL(in: "Check " + url))
        #expect(result.cleaned == Self.https + "example.com/watch?v=abc%20123#t=42")
        #expect(result.removedCount == 4)
        #expect(result.original == url)
        #expect(result.replacement == result.cleaned)
        #expect(result.deleteCount == url.count)
    }

    @Test func dropsQuestionMarkWhenOnlyTrackingParamsExist() throws {
        let url = Self.http + "example.com/post?gclid=123&igsh=abc&_hsenc=def&hsa_acc=1"
        let result = try #require(URLCleaner.cleanTrailingURL(in: url))
        #expect(result.cleaned == Self.http + "example.com/post")
        #expect(result.removedCount == 4)
    }

    @Test func preservesSurroundingPunctuationAndSingleTrailingSpace() throws {
        let url = Self.https + "example.com/a?id=7&utm_campaign=fall&mtm_kwd=test"
        let input = "See (" + url + "). "
        let result = try #require(URLCleaner.cleanTrailingURL(in: input))
        #expect(result.original == url + "). ")
        #expect(result.replacement == Self.https + "example.com/a?id=7). ")
        #expect(result.deleteCount == (url + "). ").count)
        #expect(result.removedCount == 2)
    }

    @Test func ignoresCleanURLsNonHTTPSchemesAndExcessTrailingWhitespace() {
        #expect(URLCleaner.cleanTrailingURL(in: Self.https + "example.com/page?q=cursive") == nil)
        #expect(URLCleaner.cleanTrailingURL(in: Self.https + "example.com/page") == nil)
        #expect(URLCleaner.cleanTrailingURL(in: "ftp" + "://example.com/a?utm_source=x") == nil)
        #expect(URLCleaner.cleanTrailingURL(in: "hello world") == nil)
        #expect(URLCleaner.cleanTrailingURL(in: "") == nil)
        #expect(URLCleaner.cleanTrailingURL(in: Self.https + "example.com/?fbclid=1   ") == nil)
    }
}
