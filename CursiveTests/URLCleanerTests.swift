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
        #expect(URLCleaner.cleanTrailingURL(in: result.cleaned) == nil)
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

    @Test func cleansYouTubeLinksAndPreservesFunctionalParameters() throws {
        let watch = Self.https
            + "www.youtube.com/watch?v=dQw4w9WgXcQ&si=9xK2mPq&pp=ygU&feature=shared&t=142s&list=PL1&index=2"
        let watchClean = try #require(URLCleaner.cleanURL(watch))
        #expect(watchClean.cleaned == Self.https + "www.youtube.com/watch?v=dQw4w9WgXcQ&t=142s&list=PL1&index=2")
        #expect(URLCleaner.cleanURL(watchClean.cleaned) == nil)

        let short = Self.https + "youtu.be/dQw4w9WgXcQ?si=9xK2mPq&t=42"
        let shortClean = try #require(URLCleaner.cleanURL(short))
        #expect(shortClean.cleaned == Self.https + "youtu.be/dQw4w9WgXcQ?t=42")
        #expect(URLCleaner.cleanURL(shortClean.cleaned) == nil)

        let shorts = Self.https + "m.youtube.com/shorts/abc123?si=track&ab_channel=Test"
        let shortsClean = try #require(URLCleaner.cleanURL(shorts))
        #expect(shortsClean.cleaned == Self.https + "m.youtube.com/shorts/abc123")

        let search = Self.https + "www.youtube.com/results?search_query=cursive&si=abc"
        let searchClean = try #require(URLCleaner.cleanURL(search))
        #expect(searchClean.cleaned == Self.https + "www.youtube.com/results?search_query=cursive")

        let customFeature = Self.https + "www.youtube.com/watch?v=abc&feature=custom"
        #expect(URLCleaner.cleanURL(customFeature) == nil)
    }

    @Test func canonicalizesAmazonRetailProductsAndLeavesNonRetailUntouched() throws {
        let full = Self.https
            + "www.amazon.com/Long-SEO-Name/dp/B08N5WRWNW/ref=sr_1_3"
            + "?crid=123&dib=abc&dib_tag=se&keywords=keyboard&qid=1&sr=8-3&psc=1&th=1&tag=aff-20"
        let fullClean = try #require(URLCleaner.cleanURL(full))
        #expect(fullClean.cleaned == Self.https + "www.amazon.com/dp/B08N5WRWNW")
        #expect(URLCleaner.cleanURL(fullClean.cleaned) == nil)

        let pathOnly = Self.https + "www.amazon.com/Slug/dp/B08N5WRWNW/ref=cm_sw_r"
        let pathOnlyClean = try #require(URLCleaner.cleanURL(pathOnly))
        #expect(pathOnlyClean.cleaned == Self.https + "www.amazon.com/dp/B08N5WRWNW")
        #expect(pathOnlyClean.removedCount == 1)

        let gpProduct = Self.https + "www.amazon.co.uk/gp/product/b08n5wrwnw/ref=ppx_yo_dt_b?ie=UTF8&psc=1"
        #expect(try #require(URLCleaner.cleanURL(gpProduct)).cleaned == Self.https + "www.amazon.co.uk/dp/B08N5WRWNW")

        let gpMobile = Self.https + "m.amazon.de/gp/aw/d/B08N5WRWNW/ref=ox_sc_act"
        #expect(try #require(URLCleaner.cleanURL(gpMobile)).cleaned == Self.https + "m.amazon.de/dp/B08N5WRWNW")

        let smile = Self.https + "smile.amazon.co.jp/Product/dp/B08N5WRWNW?smid=AN1VRQENFRJN5"
        #expect(try #require(URLCleaner.cleanURL(smile)).cleaned == Self.https + "smile.amazon.co.jp/dp/B08N5WRWNW")

        let search = Self.https + "www.amazon.com/s?k=cursive+keyboard&crid=1&qid=2&ref=nb_sb"
        let searchClean = try #require(URLCleaner.cleanURL(search))
        #expect(searchClean.cleaned == Self.https + "www.amazon.com/s?k=cursive+keyboard")

        let wishlist = Self.https + "www.amazon.com/hz/wishlist/ls/123/ref=nav_wishlist_lists_1"
        let wishlistClean = try #require(URLCleaner.cleanURL(wishlist))
        #expect(wishlistClean.cleaned == Self.https + "www.amazon.com/hz/wishlist/ls/123")

        #expect(URLCleaner.cleanURL(Self.https + "www.amazon.com/dp/B08N5WRWNW") == nil)
        #expect(URLCleaner.cleanURL(Self.https + "aws.amazon.com/dp/B08N5WRWNW/ref=sr_1_3?tag=foo") == nil)
        #expect(URLCleaner.cleanURL(Self.https + "developer.amazon.com/docs/app?qid=123") == nil)
    }

    @Test func appliesDomainScopedRulesWithoutClobberingOtherHosts() throws {
        let xURL = Self.https + "x.com/user/status/123?s=20&t=abc123"
        #expect(try #require(URLCleaner.cleanURL(xURL)).cleaned == Self.https + "x.com/user/status/123")
        #expect(URLCleaner.cleanURL(Self.https + "example.com/search?s=cursive&t=42") == nil)

        let igURL = Self.https + "www.instagram.com/p/abc/?igsh=xyz&img_index=2"
        #expect(try #require(URLCleaner.cleanURL(igURL)).cleaned == Self.https + "www.instagram.com/p/abc/?img_index=2")

        let reddit = Self.https + "www.reddit.com/r/swift/comments/abc/title/?share_id=1&rdt=2&context=3"
        #expect(try #require(URLCleaner.cleanURL(reddit)).cleaned
            == Self.https + "www.reddit.com/r/swift/comments/abc/title/?context=3")

        let spotify = Self.https + "open.spotify.com/playlist/123?si=abc&nd=1&context=2&pt=secret"
        #expect(try #require(URLCleaner.cleanURL(spotify)).cleaned
            == Self.https + "open.spotify.com/playlist/123?pt=secret")

        let nyt = Self.https + "www.nytimes.com/2026/12/30/tech/a.html?smid=url-share&unlocked_article_code=gift123"
        #expect(try #require(URLCleaner.cleanURL(nyt)).cleaned
            == Self.https + "www.nytimes.com/2026/12/30/tech/a.html?unlocked_article_code=gift123")

        let tiktok = Self.https + "www.tiktok.com/@u/video/123?_t=1&_r=2&checksum=3&share_app_id=4"
        #expect(try #require(URLCleaner.cleanURL(tiktok)).cleaned == Self.https + "www.tiktok.com/@u/video/123")

        let linkedin = Self.https + "www.linkedin.com/posts/abc?trk=1&lipi=2&rcm=3"
        #expect(try #require(URLCleaner.cleanURL(linkedin)).cleaned == Self.https + "www.linkedin.com/posts/abc")

        let ebay = Self.https + "www.ebay.com/itm/123?mkcid=1&mkrid=2&campid=3&_trkparms=4"
        #expect(try #require(URLCleaner.cleanURL(ebay)).cleaned == Self.https + "www.ebay.com/itm/123")
    }

    @Test func cleansSharePayloadsAndMultiLinkText() throws {
        let dirtyYT = Self.https + "youtu.be/dQw4w9WgXcQ?si=abc&t=42"
        let cleanYT = Self.https + "youtu.be/dQw4w9WgXcQ?t=42"
        let promo = try #require(URLCleaner.cleanSharePayload(urls: [], texts: ["Watch this!\n" + dirtyYT]))
        #expect(promo.text == cleanYT)
        #expect(promo.singleURL == URL(string: cleanYT))
        #expect(promo.cleanedLinkCount == 1)
        #expect(promo.removedCount == 1)

        let alreadyClean = Self.https + "example.com/guide?page=2"
        let cleanURL = try #require(URL(string: alreadyClean))
        let cleanRes = try #require(URLCleaner.cleanSharePayload(urls: [cleanURL], texts: []))
        #expect(cleanRes.text == alreadyClean)
        #expect(cleanRes.singleURL == cleanURL)
        #expect(cleanRes.removedCount == 0)

        let dupURL = try #require(URL(string: dirtyYT))
        let deduped = try #require(URLCleaner.cleanSharePayload(urls: [dupURL, dupURL], texts: []))
        #expect(deduped.text == cleanYT)
        #expect(deduped.singleURL == URL(string: cleanYT))

        let fileURL = try #require(URL(string: "file" + ":///tmp/note.txt"))
        let ignoredFile = try #require(URLCleaner.cleanSharePayload(urls: [fileURL], texts: [dirtyYT]))
        #expect(ignoredFile.text == cleanYT)
        #expect(ignoredFile.singleURL == URL(string: cleanYT))

        let dirtyAmz = Self.https + "www.amazon.com/Item/dp/B08N5WRWNW/ref=sr_1_1?qid=9"
        let cleanAmz = Self.https + "www.amazon.com/dp/B08N5WRWNW"
        let note = "- Video: (\(dirtyYT)).\n- Item: \(dirtyAmz)!"
        let multi = try #require(URLCleaner.cleanSharePayload(urls: [], texts: [note]))
        #expect(multi.singleURL == nil)
        #expect(multi.cleanedLinkCount == 2)
        #expect(multi.text == "- Video: (\(cleanYT)).\n- Item: \(cleanAmz)!")

        #expect(URLCleaner.cleanSharePayload(urls: [], texts: ["just plain text"]) == nil)
        #expect(URLCleaner.cleanSharePayload(urls: [fileURL], texts: []) == nil)
    }

    @Test func preservesBalancedBracketsAndCJKWrappersInURLs() throws {
        let wiki = Self.https + "en.wikipedia.org/wiki/Keyboard_(computing)"
        let dirtyWiki = wiki + "?utm_source=share"
        let cleanWiki = try #require(URLCleaner.cleanURL(dirtyWiki))
        #expect(cleanWiki.cleaned == wiki)
        #expect(URLCleaner.cleanURL(wiki) == nil)
        let wikiFrag = wiki + "#Layout_(ISO)"
        let dirtyWikiFrag = wiki + "?utm_source=share#Layout_(ISO)"
        #expect(try #require(URLCleaner.cleanURL(dirtyWikiFrag)).cleaned == wikiFrag)

        let wrapped = "(" + dirtyWiki + ")."
        #expect(URLCleaner.cleanLinks(in: wrapped).text == "(" + wiki + ").")
        let wrappedRes = try #require(URLCleaner.cleanSharePayload(urls: [], texts: [wrapped]))
        #expect(wrappedRes.text == wiki)
        #expect(wrappedRes.singleURL == URL(string: wiki))
        #expect(wrappedRes.removedCount == 1)

        let cleanWrapped = try #require(URLCleaner.cleanSharePayload(urls: [], texts: [wiki]))
        #expect(cleanWrapped.text == wiki)
        #expect(cleanWrapped.removedCount == 0)

        let cjkNote = "看看（" + Self.https + "youtu.be/dQw4w9WgXcQ?si=abc）！"
        let cjkRes = try #require(URLCleaner.cleanLinks(in: cjkNote).text as String?)
        #expect(cjkRes == "看看（" + Self.https + "youtu.be/dQw4w9WgXcQ）！")
    }

    @Test func handlesUppercaseIDNPunycodePercentEncodingIPv6AndMalformedInputs() throws {
        let upperYT = "HTTPS" + "://WWW.YOUTUBE.COM/watch?v=dQw4w9WgXcQ&SI=abc&FEATURE=shared"
        let upperClean = try #require(URLCleaner.cleanURL(upperYT))
        #expect(upperClean.cleaned == "HTTPS" + "://WWW.YOUTUBE.COM/watch?v=dQw4w9WgXcQ")

        let puny = Self.https + "xn--mnchen-3ya.de/path?a=1%2B2%263&utm_source=x&si#keep?utm_source=frag"
        let punyClean = try #require(URLCleaner.cleanURL(puny))
        #expect(punyClean.cleaned == Self.https + "xn--mnchen-3ya.de/path?a=1%2B2%263#keep?utm_source=frag")
        #expect(punyClean.removedCount == 2)

        let idn = Self.https + "münchen.de/info?fbclid=1&ok=yes"
        let idnClean = try #require(URLCleaner.cleanURL(idn))
        #expect(idnClean.cleaned == Self.https + "xn--mnchen-3ya.de/info?ok=yes")
        #expect(URLCleaner.cleanURL(idnClean.cleaned) == nil)

        let ipv6 = Self.http + "[::1]:8080/test?utm_source=x&q=1"
        #expect(URLCleaner.cleanLinks(in: "[" + ipv6 + "]").text == "[" + Self.http + "[::1]:8080/test?q=1]")
        let ipv6Res = try #require(URLCleaner.cleanSharePayload(urls: [], texts: ["[" + ipv6 + "]"]))
        #expect(ipv6Res.text == Self.http + "[::1]:8080/test?q=1")

        let amazonFrag = Self.https + "www.amazon.com/Item/dp/B08N5WRWNW/ref=sr_1_1?tag=a#customerReviews"
        #expect(try #require(URLCleaner.cleanURL(amazonFrag)).cleaned
            == Self.https + "www.amazon.com/dp/B08N5WRWNW#customerReviews")

        let emptyQuery = Self.https + "example.com/a?"
        #expect(URLCleaner.cleanURL(emptyQuery) == nil)
        #expect(URLCleaner.cleanURL(Self.https) == nil)
        #expect(URLCleaner.cleanURL(Self.http + ":80/a?utm_source=1") == nil)
        #expect(URLCleaner.cleanURL("javascript:alert(1)?utm_source=1") == nil)
        let huge = Self.https + "example.com/a?keep=" + String(repeating: "x", count: 8192) + "&utm_source=1"
        let hugeClean = try #require(URLCleaner.cleanURL(huge))
        #expect(hugeClean.cleaned == Self.https + "example.com/a?keep=" + String(repeating: "x", count: 8192))
    }
}
