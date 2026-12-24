@testable import CursiveKeyboardKit
import Foundation
import Testing

struct HunspellAffixTests {
    @Test func prefixSuffixCrossProductAndConditions() {
        let aff = """
        SET UTF-8
        PFX U Y 1
        PFX U 0 un .
        SFX S Y 3
        SFX S 0 s [^sxzhy]
        SFX S 0 s [aeiou]y
        SFX S y ies [^aeiou]y
        SFX D Y 3
        SFX D 0 ed [^ey]
        SFX D y ied [^aeiou]y
        SFX D 0 d e
        SFX G Y 2
        SFX G e ing e
        SFX G 0 ing [^e]
        SFX B Y 1
        SFX B 0 able .
        """
        let dic = """
        5
        walk/SD
        read/UB
        try/SD
        play/S
        make/G
        """
        let words = Set(WordListFile(text: dic, affixText: aff).entries.map(\.word))
        for expected in [
            "walk", "walks", "walked",
            "read", "unread", "readable", "unreadable",
            "try", "tries", "tried",
            "play", "plays",
            "make", "making",
        ] {
            #expect(words.contains(expected), "missing \(expected) in \(words.sorted())")
        }
        #expect(!words.contains("tryed"))
        #expect(!words.contains("trys"))
        #expect(!words.contains("makeing"))
    }

    @Test func flagLongNumericAliasesContinuationForbiddenAndNeedAffix() {
        let longAff = """
        FLAG long
        FORBIDDENWORD FB
        NEEDAFFIX NA
        SFX PL Y 1
        SFX PL 0 s/EX .
        SFX EX N 1
        SFX EX 0 ' .
        """
        let longDic = """
        3
        cat/NAPL
        dog/FBPL
        hat/PL
        """
        let longWords = Set(WordListFile(text: longDic, affixText: longAff).entries.map(\.word))
        #expect(!longWords.contains("cat"))
        #expect(longWords.contains("cats"))
        #expect(longWords.contains("cats'"))
        #expect(!longWords.contains("dog") && !longWords.contains("dogs"))
        #expect(longWords.contains("hat") && longWords.contains("hats"))

        let numAff = """
        FLAG num
        AF 1
        AF 10,20
        PFX 10 Y 1
        PFX 10 0 re .
        SFX 20 Y 1
        SFX 20 0 ed .
        """
        let numDic = """
        1
        open/1
        """
        let numWords = Set(WordListFile(text: numDic, affixText: numAff).entries.map(\.word))
        #expect(numWords == Set(["open", "reopen", "opened", "reopened"]))
    }

    @Test func cyrillicUtf8ExpansionAndArchiveRoundTrip() throws {
        let aff = """
        SET UTF-8
        SFX A Y 2
        SFX A а ы а
        SFX A а е а
        """
        let dic = """
        1
        работа/A
        """
        let affData = Data(aff.utf8)
        let dicData = Data(dic.utf8)

        let tarArchive = makeTar([
            ("ru_RU/ru_RU.aff", affData),
            ("ru_RU/ru_RU.dic", dicData),
        ])
        let tarResult = try WordListArchive.extractWithAffix(gzip(tarArchive))
        #expect(tarResult.name == "ru_RU/ru_RU.dic")
        #expect(tarResult.affixData == affData)
        let tarWords = Set(WordListFile(data: tarResult.data, affixData: tarResult.affixData).entries.map(\.word))
        #expect(tarWords == Set(["работа", "работы", "работе"]))

        let zipArchive = try makeZip([
            ZipMember(name: "dict/other.aff", data: Data("SET UTF-8\n".utf8), deflated: false),
            ZipMember(name: "dict/ru_RU.aff", data: affData, deflated: true),
            ZipMember(name: "dict/ru_RU.dic", data: dicData, deflated: true),
        ])
        let zipResult = try WordListArchive.extractWithAffix(zipArchive)
        #expect(zipResult.name == "dict/ru_RU.dic")
        #expect(zipResult.affixData == affData)

        let dir = FileManager.default.temporaryDirectory.appending(path: "hunspell-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = WordListFile(data: zipResult.data, affixData: zipResult.affixData)
        let preview = DictionaryPackStore.preview(for: file, name: "Russian Hunspell")
        let pack = try DictionaryPackStore.install(preview: preview, language: .ru, container: dir)
        #expect(pack.wordCount == 3)
        let mapped = DictionaryPackStore.loadEnabledLexicons(
            for: .ru,
            manifestURL: DictionaryPackStore.manifestURL(container: dir),
            directoryURL: DictionaryPackStore.directoryURL(container: dir)
        )
        let lex = try #require(mapped.first)
        #expect(lex.lookup("работы").map(\.spelling) == ["работы"])
        #expect(lex.lookup("работе").map(\.spelling) == ["работе"])
    }

    private func gzip(_ data: Data) throws -> Data {
        var out = Data([0x1F, 0x8B, 0x08, 0, 0, 0, 0, 0, 0, 0x03])
        out.append(try (data as NSData).compressed(using: .zlib) as Data)
        out.append(Data(count: 8))
        return out
    }

    private func makeTar(_ members: [(String, Data)]) -> Data {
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

    private struct ZipMember {
        let name: String
        let data: Data
        let deflated: Bool
    }

    private func makeZip(_ members: [ZipMember]) throws -> Data {
        func le16(_ value: Int) -> Data { Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]) }
        func le32(_ value: Int) -> Data { le16(value & 0xFFFF) + le16((value >> 16) & 0xFFFF) }
        var body = Data()
        var central = Data()
        for member in members {
            let (name, data, deflated) = (member.name, member.data, member.deflated)
            let stored = deflated ? try (data as NSData).compressed(using: .zlib) as Data : data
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
}
