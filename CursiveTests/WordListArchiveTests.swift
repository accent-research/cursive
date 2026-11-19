@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Word lists inside .gz, .tar.gz and .zip, built here byte by byte (no downloaded files).
struct WordListArchiveTests {
    private let words = Data("the 100\nof 90\nand 80\nrizz 5\n".utf8)

    private func deflate(_ data: Data) throws -> Data {
        try (data as NSData).compressed(using: .zlib) as Data
    }

    private func gzip(_ data: Data, name: String? = nil) throws -> Data {
        var out = Data([0x1F, 0x8B, 0x08, name == nil ? 0 : 0x08, 0, 0, 0, 0, 0, 0x03])
        if let name {
            out.append(Data(name.utf8))
            out.append(0)
        }
        try out.append(deflate(data))
        out.append(Data(count: 8)) // CRC and size: not checked
        return out
    }

    private func tar(_ members: [(String, Data)]) -> Data {
        var out = Data()
        for (name, data) in members {
            var header = [UInt8](repeating: 0, count: 512)
            header.replaceSubrange(0 ..< name.utf8.count, with: Array(name.utf8))
            let size = Array(String(format: "%011o", data.count).utf8)
            header.replaceSubrange(124 ..< 135, with: size)
            header[156] = 0x30
            header.replaceSubrange(257 ..< 262, with: Array("ustar".utf8))
            out.append(Data(header))
            out.append(data)
            out.append(Data(count: (512 - data.count % 512) % 512))
        }
        out.append(Data(count: 1024))
        return out
    }

    /// A file to put in a test zip, stored or deflated.
    struct Member {
        let name: String
        let data: Data
        let deflated: Bool
        init(_ name: String, _ data: Data, _ deflated: Bool) {
            self.name = name
            self.data = data
            self.deflated = deflated
        }
    }

    private func zip(_ members: [Member]) throws -> Data {
        func le16(_ value: Int) -> Data {
            Data([UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)])
        }
        func le32(_ value: Int) -> Data {
            le16(value & 0xFFFF) + le16(value >> 16 & 0xFFFF)
        }
        var body = Data()
        var central = Data()
        for member in members {
            let (name, data, deflated) = (member.name, member.data, member.deflated)
            let stored = deflated ? try deflate(data) : data
            let method = deflated ? 8 : 0
            let offset = body.count
            body += le32(0x0403_4B50) + le16(20) + le16(0) + le16(method) + le32(0) + le32(0)
            body += le32(stored.count) + le32(data.count) + le16(name.utf8.count) + le16(0)
            body += Data(name.utf8) + stored
            central += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(method) + le32(0) + le32(0)
            central += le32(stored.count) + le32(data.count) + le16(name.utf8.count) + le16(0) + le16(0)
            central += le16(0) + le16(0) + le32(0) + le32(offset) + Data(name.utf8)
        }
        let end = le32(0x0605_4B50) + le16(0) + le16(0) + le16(members.count) + le16(members.count)
            + le32(central.count) + le32(body.count) + le16(0)
        return body + central + end
    }

    @Test func plainTextPassesThrough() throws {
        let result = try WordListArchive.extract(words)
        #expect(result.name == nil)
        #expect(result.data == words)
    }

    @Test func gzippedWordList() throws {
        let result = try WordListArchive.extract(gzip(words, name: "main_en.combined"))
        #expect(result.name == "main_en.combined")
        #expect(result.data == words)
    }

    @Test func leipzigStyleTarGzKeepsTheWordsFile() throws {
        let sentences = Data(String(repeating: "1\tThis is a sentence.\n", count: 2000).utf8)
        let archive = tar([
            ("eng_news_2023_10K/eng_news_2023_10K-sentences.txt", sentences),
            ("eng_news_2023_10K/eng_news_2023_10K-words.txt", Data("101\tthe\t500\n102\tof\t400\n".utf8)),
            ("eng_news_2023_10K/eng_news_2023_10K-co_n.txt", Data("1\t2\t3\n".utf8)),
        ])
        let result = try WordListArchive.extract(gzip(archive))
        #expect(result.name == "eng_news_2023_10K/eng_news_2023_10K-words.txt")
        #expect(WordListFile(data: result.data).entries.map(\.word) == ["the", "of"])
    }

    @Test func zipWithDeflatedAndStoredMembers() throws {
        let archive = try zip([
            Member("__MACOSX/._dictionary.txt", Data([0, 1, 2]), false),
            Member("readme.md", Data("hello".utf8), false),
            Member("dictionary.txt", words, true),
        ])
        let result = try WordListArchive.extract(archive)
        #expect(result.name == "dictionary.txt")
        #expect(result.data == words)
        let stored = try WordListArchive.extract(zip([Member("list.txt", words, false)]))
        #expect(stored.data == words)
    }

    @Test func refusesBinaryAndArchivesWithoutAList() throws {
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        png.append(Data((0 ..< 2000).map { UInt8($0 % 256) }))
        #expect(throws: WordListArchive.Failure.notText) { try WordListArchive.extract(png) }
        #expect(throws: WordListArchive.Failure.noWordList) {
            try WordListArchive.extract(zip([Member("photo.jpg", Data([1, 2, 3]), false)]))
        }
        #expect(throws: WordListArchive.Failure.unreadable) {
            try WordListArchive.extract(Data([0x1F, 0x8B, 0x08, 0] + [UInt8](repeating: 7, count: 40)))
        }
    }

    @Test func latin1AndUTF16TextStillCountAsText() throws {
        let latin1 = try #require("2\ncafé/S\nniño\n".data(using: .isoLatin1))
        #expect(try WordListArchive.extract(latin1).data == latin1)
        let utf16 = try #require("smol\nbrb\n".data(using: .utf16))
        #expect(try WordListArchive.extract(utf16).data == utf16)
    }
}
