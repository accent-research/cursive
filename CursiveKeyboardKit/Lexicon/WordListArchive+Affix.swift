import Foundation

/// Companion Hunspell `.aff` extraction helpers for `.zip` and `.tar` / `.tar.gz` archives.
nonisolated extension WordListArchive {
    static func stemKey(for path: String) -> String {
        let lower = path.lowercased()
        let file = lower.split(separator: "/").last.map(String.init) ?? lower
        if let dot = file.lastIndex(of: ".") {
            return String(file[..<dot])
        }
        return file
    }

    static func isAffixFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        let file = lower.split(separator: "/").last.map(String.init) ?? lower
        return !lower.hasPrefix("__macosx/") && !file.hasPrefix(".") && file.hasSuffix(".aff")
    }

    static func bestAffixZipEntry(in bytes: Bytes, matching dicName: String) throws -> ZipEntry? {
        guard dicName.lowercased().hasSuffix(".dic") else { return nil }
        let wantedStem = stemKey(for: dicName)
        let searchStart = max(0, bytes.count - 65557)
        guard bytes.count >= 22,
              let end = stride(from: bytes.count - 22, through: searchStart, by: -1).first(where: {
                  bytes[$0] == 0x50 && bytes[$0 + 1] == 0x4B && bytes[$0 + 2] == 5 && bytes[$0 + 3] == 6
              })
        else { return nil }
        var entry = bytes.u32(end + 16)
        var best: ZipEntry?
        var bestMatchesStem = false
        for _ in 0 ..< bytes.u16(end + 10) {
            guard entry + 46 <= bytes.count, bytes.u32(entry) == 0x0201_4B50 else { break }
            let nameLength = bytes.u16(entry + 28)
            guard entry + 46 + nameLength <= bytes.count else { break }
            let nameStart = bytes.data.startIndex + entry + 46
            let name = String(bytes: bytes.data[nameStart ..< nameStart + nameLength], encoding: .utf8) ?? ""
            let size = bytes.u32(entry + 24)
            if isAffixFile(name), size <= maxFallbackBytes {
                let matchesStem = stemKey(for: name) == wantedStem
                if best == nil || (matchesStem && !bestMatchesStem) {
                    best = ZipEntry(
                        name: name, score: matchesStem ? 2 : 1,
                        method: bytes.u16(entry + 10), compressed: bytes.u32(entry + 20),
                        size: size, local: bytes.u32(entry + 42)
                    )
                    bestMatchesStem = matchesStem
                }
            }
            entry += 46 + nameLength + bytes.u16(entry + 30) + bytes.u16(entry + 32)
        }
        return best
    }

    static func inflateZipEntry(_ entry: ZipEntry, from data: Data, bytes: Bytes, limit: Int) throws -> Data {
        guard entry.size <= limit else { throw Failure.tooBig }
        let local = entry.local
        guard local + 30 <= bytes.count, bytes.u32(local) == 0x0403_4B50 else { throw Failure.unreadable }
        let start = local + 30 + bytes.u16(local + 26) + bytes.u16(local + 28)
        guard start + entry.compressed <= bytes.count else { throw Failure.unreadable }
        let stored = data[(data.startIndex + start) ..< (data.startIndex + start + entry.compressed)]
        switch entry.method {
        case 0:
            return Data(stored)
        case 8:
            var output = Data()
            try inflate(stored) { chunk in
                output.append(chunk)
                guard output.count <= limit else { throw Failure.tooBig }
            }
            return output
        default:
            throw Failure.unreadable
        }
    }

    static func pickAffixData(_ candidates: [String: Data], for dicName: String?) -> Data? {
        guard let dicName, dicName.lowercased().hasSuffix(".dic"), !candidates.isEmpty else { return nil }
        let wantedStem = stemKey(for: dicName)
        if let exact = candidates.first(where: { stemKey(for: $0.key) == wantedStem })?.value,
           looksLikeText(exact)
        {
            return exact
        }
        return candidates.values.first { looksLikeText($0) }
    }
}
