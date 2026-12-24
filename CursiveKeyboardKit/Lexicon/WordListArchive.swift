import Compression
import Foundation

/// Gets the word-list text out of what people actually download: plain text, `.gz`
/// (HeliBoard's `.combined.gz`), `.zip` (Gboard's export), or `.tar.gz` (Leipzig). Before this,
/// a compressed file was read as Latin-1 text and its bytes became thousands of junk "words"
/// (2026-11-11, device test).
///
/// Decompression is streamed and only the member that looks like a word list is kept, so a
/// Leipzig download (hundreds of MB of sentences next to a small words file) doesn't have to
/// fit in memory. Uses Apple's Compression framework (raw DEFLATE); nothing is downloaded.
public nonisolated enum WordListArchive {
    public enum Failure: Error, Equatable, Sendable {
        /// An archive with no member that looks like a word list.
        case noWordList
        /// Compressed data that couldn't be read (damaged, or an unsupported method).
        case unreadable
        /// Not text: images, PDFs, other binary formats.
        case notText
        /// The word list inside is bigger than `maxMemberBytes`.
        case tooBig
    }

    /// The biggest word list kept from an archive.
    public static let maxMemberBytes = 150_000_000
    /// Other text files (not named like a word list) are only taken up to this size, so a
    /// Leipzig sentences file is skipped rather than held in memory.
    static let maxFallbackBytes = 50_000_000

    /// The text file to parse: `data` itself if it's text, or the best word-list member of
    /// an archive (with its name, for the confirmation).
    public static func extract(_ data: Data) throws -> (name: String?, data: Data) {
        let result = try extractWithAffix(data)
        return (result.name, result.data)
    }

    /// Result of extracting a word list and optional companion Hunspell `.aff` from an archive.
    public struct ExtractedArchive: Equatable, Sendable {
        public var name: String?
        public var data: Data
        public var affixData: Data?
    }

    /// Like `extract(_:)`, also returning a companion Hunspell `.aff` member from `.zip`,
    /// `.tar`, or `.tar.gz` archives when the selected word list is a `.dic` file.
    public static func extractWithAffix(_ data: Data) throws -> ExtractedArchive {
        let bytes = [UInt8](data.prefix(4))
        let result: ExtractedArchive
        if bytes.starts(with: [0x1F, 0x8B]) {
            result = try gunzip(data)
        } else if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) || bytes.starts(with: [0x50, 0x4B, 0x05, 0x06]) {
            result = try unzip(data)
        } else if isTar(data) {
            var sink = TarSink()
            try sink.append(data)
            result = try sink.finish()
        } else {
            result = ExtractedArchive(name: nil, data: data, affixData: nil)
        }
        guard looksLikeText(result.data) else { throw Failure.notText }
        return result
    }

    /// No NUL bytes and few control characters in the first 64 KB (text in any of the
    /// encodings `WordListFile` reads, including UTF-16 with a byte-order mark).
    static func looksLikeText(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(65536))
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) {
            return true
        }
        guard !head.contains(0) else { return false }
        let control = head.count { $0 < 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }
        return control * 100 <= head.count
    }

    /// How much a member's name looks like a word list (0: not one).
    static func score(_ name: String) -> Int {
        let lower = name.lowercased()
        let file = lower.split(separator: "/").last.map(String.init) ?? lower
        guard !lower.hasPrefix("__macosx/"), !file.hasPrefix("."), !file.isEmpty else { return 0 }
        if file.hasSuffix("-words.txt") || file == "dictionary.txt" || file.hasSuffix(".combined")
            || file.hasSuffix(".dic") || file.hasSuffix(".plist")
        {
            return 2
        }
        return file.hasSuffix(".txt") || file.hasSuffix(".tsv") || file.hasSuffix(".csv")
            || file.hasSuffix(".jsonl") ? 1 : 0
    }

    static func isTar(_ data: Data) -> Bool {
        data.count >= 512 && data[data.startIndex + 257 ..< data.startIndex + 262] == Data("ustar".utf8)
    }

    // MARK: gzip

    static func gunzip(_ data: Data) throws -> ExtractedArchive {
        let bytes = [UInt8](data.prefix(4096))
        guard bytes.count >= 18, bytes[2] == 8 else { throw Failure.unreadable }
        let flags = bytes[3]
        var offset = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard bytes.count > offset + 2 else { throw Failure.unreadable }
            offset += 2 + Int(bytes[offset]) + Int(bytes[offset + 1]) << 8
        }
        var storedName: String?
        for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 { // FNAME, FCOMMENT
            guard let end = bytes[offset...].firstIndex(of: 0) else { throw Failure.unreadable }
            if flag == 0x08 {
                storedName = String(bytes: bytes[offset ..< end], encoding: .isoLatin1)
            }
            offset = end + 1
        }
        if flags & 0x02 != 0 { // FHCRC
            offset += 2
        }
        guard data.count - 8 > offset else { throw Failure.unreadable }
        var sink = TarOrPlainSink(name: storedName)
        try inflate(data[(data.startIndex + offset) ..< (data.endIndex - 8)]) { try sink.append($0) }
        return try sink.finish()
    }

    /// Streams raw DEFLATE data through `consume`, a chunk at a time.
    static func inflate(_ deflated: Data, consume: @escaping (Data) throws -> Void) throws {
        do {
            let filter = try OutputFilter(.decompress, using: .zlib) { chunk in
                if let chunk {
                    try consume(chunk)
                }
            }
            var position = deflated.startIndex
            while position < deflated.endIndex {
                let end = min(position + 65536, deflated.endIndex)
                try filter.write(deflated[position ..< end])
                position = end
            }
            try filter.finalize()
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.unreadable
        }
    }
}

nonisolated extension WordListArchive {
    /// A gzip stream's contents: a tar archive (Leipzig) or a single text file.
    struct TarOrPlainSink {
        var name: String?
        private var head = Data()
        private var tar: TarSink?
        private var plain = Data()
        private var decided = false
        private var isTar = false

        init(name: String?) {
            self.name = name
        }

        mutating func append(_ chunk: Data) throws {
            if !decided {
                head.append(chunk)
                guard head.count >= 512 else { return }
                decided = true
                isTar = WordListArchive.isTar(head)
                let buffered = head
                head = Data()
                try route(buffered)
            } else {
                try route(chunk)
            }
        }

        private mutating func route(_ chunk: Data) throws {
            if isTar {
                var sink = tar ?? TarSink()
                try sink.append(chunk)
                tar = sink
            } else {
                plain.append(chunk)
                guard plain.count <= WordListArchive.maxMemberBytes else { throw Failure.tooBig }
            }
        }

        mutating func finish() throws -> ExtractedArchive {
            if !decided {
                isTar = false
                plain = head
            }
            if isTar {
                return try (tar ?? TarSink()).finish()
            }
            return ExtractedArchive(name: name, data: plain, affixData: nil)
        }
    }

    // MARK: tar

    /// A tar member kept as the best word list so far.
    struct TarMember {
        var name: String
        var score: Int
        var data: Data
    }

    /// Reads a tar stream and keeps the best word-list member (see `score`).
    struct TarSink {
        private var buffer = Data()
        private var remaining = 0 // bytes left in the current member, padding included
        private var memberSize = 0
        private var keeping = false
        private var keepingAffix = false
        private var current = Data()
        private var currentName = ""
        private var best: TarMember?
        private var affixFiles: [String: Data] = [:]

        mutating func append(_ chunk: Data) throws {
            buffer.append(chunk)
            while true {
                if remaining > 0 {
                    let take = min(remaining, buffer.count)
                    guard take > 0 else { return }
                    let used = memberSize - (remaining - padding(memberSize))
                    if keeping || keepingAffix, used < memberSize {
                        let wanted = min(take, memberSize - used)
                        current.append(buffer.prefix(wanted))
                    }
                    buffer.removeFirst(take)
                    remaining -= take
                    if remaining == 0 {
                        endMember()
                    }
                    continue
                }
                guard buffer.count >= 512 else { return }
                let header = buffer.prefix(512)
                buffer.removeFirst(512)
                if header.allSatisfy({ $0 == 0 }) {
                    continue
                }
                let base = header.startIndex
                let name = String(bytes: header[base ..< base + 100].prefix { $0 != 0 }, encoding: .utf8) ?? ""
                let prefix = String(bytes: header[base + 345 ..< base + 500].prefix { $0 != 0 }, encoding: .utf8) ?? ""
                let sizeText = String(
                    bytes: header[base + 124 ..< base + 136].filter { $0 >= 0x30 && $0 <= 0x37 },
                    encoding: .ascii
                ) ?? ""
                let size = Int(sizeText, radix: 8) ?? 0
                let type = header[base + 156]
                currentName = prefix.isEmpty ? name : prefix + "/" + name
                memberSize = size
                remaining = size + padding(size)
                let isRegular = type == 0x30 || type == 0
                let score = isRegular ? WordListArchive.score(currentName) : 0
                let limit = score >= 2 ? WordListArchive.maxMemberBytes : WordListArchive.maxFallbackBytes
                keeping = score > 0 && score > (best?.score ?? 0) && size <= limit
                keepingAffix = isRegular && !keeping && WordListArchive.isAffixFile(currentName)
                    && size <= WordListArchive.maxFallbackBytes
                current = Data()
                if remaining == 0 {
                    endMember()
                }
            }
        }

        private func padding(_ size: Int) -> Int {
            (512 - size % 512) % 512
        }

        private mutating func endMember() {
            if keeping {
                best = TarMember(name: currentName, score: WordListArchive.score(currentName), data: current)
            } else if keepingAffix, affixFiles.count < 8 {
                affixFiles[currentName] = current
            }
            keeping = false
            keepingAffix = false
            current = Data()
        }

        func finish() throws -> ExtractedArchive {
            guard let best else { throw Failure.noWordList }
            let affix = WordListArchive.pickAffixData(affixFiles, for: best.name)
            return ExtractedArchive(name: best.name, data: best.data, affixData: affix)
        }
    }
}

nonisolated extension WordListArchive {
    // MARK: zip

    /// A zip central-directory entry.
    struct ZipEntry {
        var name: String
        var score: Int
        var method: Int
        var compressed: Int
        var size: Int
        var local: Int
    }

    /// The best word-list entry of a zip archive, found through its central directory.
    /// Little-endian integers read in place (no copy of a large archive).
    struct Bytes {
        let data: Data
        var count: Int {
            data.count
        }

        subscript(offset: Int) -> UInt8 {
            data[data.startIndex + offset]
        }

        func u16(_ offset: Int) -> Int {
            Int(self[offset]) | Int(self[offset + 1]) << 8
        }

        func u32(_ offset: Int) -> Int {
            u16(offset) | u16(offset + 2) << 16
        }
    }

    /// The entry that looks most like a word list (biggest wins a tie), from the central
    /// directory at the end of the archive.
    static func bestZipEntry(in bytes: Bytes) throws -> ZipEntry {
        // End of central directory: the last "PK\5\6" within the final 64 KB + 22 bytes.
        let searchStart = max(0, bytes.count - 65557)
        guard bytes.count >= 22,
              let end = stride(from: bytes.count - 22, through: searchStart, by: -1).first(where: {
                  bytes[$0] == 0x50 && bytes[$0 + 1] == 0x4B && bytes[$0 + 2] == 5 && bytes[$0 + 3] == 6
              })
        else { throw Failure.unreadable }
        var entry = bytes.u32(end + 16)
        var best: ZipEntry?
        for _ in 0 ..< bytes.u16(end + 10) {
            guard entry + 46 <= bytes.count, bytes.u32(entry) == 0x0201_4B50 else { throw Failure.unreadable }
            let nameLength = bytes.u16(entry + 28)
            guard entry + 46 + nameLength <= bytes.count else { throw Failure.unreadable }
            let nameStart = bytes.data.startIndex + entry + 46
            let name = String(bytes: bytes.data[nameStart ..< nameStart + nameLength], encoding: .utf8) ?? ""
            let score = score(name)
            let size = bytes.u32(entry + 24)
            if score > 0, score > (best?.score ?? 0) || (score == best?.score && size > best?.size ?? 0) {
                best = ZipEntry(
                    name: name, score: score, method: bytes.u16(entry + 10), compressed: bytes.u32(entry + 20),
                    size: size, local: bytes.u32(entry + 42)
                )
            }
            entry += 46 + nameLength + bytes.u16(entry + 30) + bytes.u16(entry + 32)
        }
        guard let best else { throw Failure.noWordList }
        return best
    }

    static func unzip(_ data: Data) throws -> ExtractedArchive {
        let bytes = Bytes(data: data)
        let best = try bestZipEntry(in: bytes)
        let dicData = try inflateZipEntry(best, from: data, bytes: bytes, limit: maxMemberBytes)
        var affixData: Data?
        if let affixEntry = try bestAffixZipEntry(in: bytes, matching: best.name),
           let inflated = try? inflateZipEntry(affixEntry, from: data, bytes: bytes, limit: maxFallbackBytes),
           looksLikeText(inflated)
        {
            affixData = inflated
        }
        return ExtractedArchive(name: best.name, data: dicData, affixData: affixData)
    }
}
