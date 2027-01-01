import Foundation

/// Deterministic flat archive (`CMLC` v1) wrapping a compiled Core ML `.mlmodelc` directory
/// so on-demand `BackgroundAssets` language packs can store it as a single `<id>.mlmodelc.pack`
/// file and unpack it atomically into the App Group (`RequestsOpenAccess = NO`).
///
/// Binary layout (little-endian):
///   header: magic "CMLC" (`0x434C4D43`), UInt32 version (`1`), UInt32 fileCount
///   entries: repeated `fileCount` times:
///     UInt16 pathLength, UInt64 byteLength, UTF-8 relative POSIX path, raw file bytes
public nonisolated enum CompiledModelArchive {
    public static let magic: UInt32 = 0x434C_4D43 // "CMLC" little-endian
    public static let version: UInt32 = 1
    public static let headerSize = 12
    private static let entryHeaderSize = 10

    public enum ArchiveError: Error, Equatable, Sendable {
        case invalidHeader
        case truncated
        case unsafePath(String)
        case trailingBytes
    }

    public static func isValidRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else {
            return false
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// Packs a directory tree into a deterministic `CMLC` v1 archive (sorted by relative POSIX path).
    public static func pack(directory: URL) throws -> Data {
        let manager = FileManager.default
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard let enumerator = manager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw ArchiveError.invalidHeader
        }
        var files: [(relativePath: String, url: URL)] = []
        for case let item as URL in enumerator {
            let resolved = item.standardizedFileURL.resolvingSymlinksInPath()
            let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true, resolved.path.hasPrefix(rootPrefix) else { continue }
            let relative = String(resolved.path.dropFirst(rootPrefix.count))
            guard isValidRelativePath(relative) else {
                throw ArchiveError.unsafePath(relative)
            }
            files.append((relative, resolved))
        }
        files.sort { $0.relativePath.utf8.lexicographicallyPrecedes($1.relativePath.utf8) }

        var output = Data()
        output.appendLE(magic)
        output.appendLE(version)
        output.appendLE(UInt32(files.count))
        for file in files {
            let pathBytes = Data(file.relativePath.utf8)
            guard pathBytes.count <= Int(UInt16.max) else {
                throw ArchiveError.unsafePath(file.relativePath)
            }
            let payload = try Data(contentsOf: file.url)
            output.appendLE(UInt16(pathBytes.count))
            output.appendLE(UInt64(payload.count))
            output.append(pathBytes)
            output.append(payload)
        }
        return output
    }

    /// Validates `data` as a well-formed `CMLC` v1 archive and returns its entry list without writing.
    public static func parse(_ data: Data) throws -> [(relativePath: String, payloadRange: Range<Int>)] {
        guard data.count >= headerSize else { throw ArchiveError.invalidHeader }
        let fileMagic = data.loadLE(UInt32.self, at: 0)
        let fileVersion = data.loadLE(UInt32.self, at: 4)
        let count = Int(data.loadLE(UInt32.self, at: 8))
        guard fileMagic == magic, fileVersion == version else { throw ArchiveError.invalidHeader }

        var cursor = headerSize
        var entries: [(String, Range<Int>)] = []
        entries.reserveCapacity(count)
        for _ in 0 ..< count {
            guard cursor + entryHeaderSize <= data.count else { throw ArchiveError.truncated }
            let pathLen = Int(data.loadLE(UInt16.self, at: cursor))
            let byteLenU64 = data.loadLE(UInt64.self, at: cursor + 2)
            cursor += entryHeaderSize
            guard cursor + pathLen <= data.count else { throw ArchiveError.truncated }
            let pathSlice = data[data.startIndex + cursor ..< data.startIndex + cursor + pathLen]
            guard let relativePath = String(bytes: pathSlice, encoding: .utf8),
                  isValidRelativePath(relativePath)
            else {
                throw ArchiveError.unsafePath(String(bytes: pathSlice, encoding: .utf8) ?? "<invalid-utf8>")
            }
            cursor += pathLen
            guard byteLenU64 <= UInt64(data.count - cursor) else { throw ArchiveError.truncated }
            let byteLen = Int(byteLenU64)
            entries.append((relativePath, cursor ..< cursor + byteLen))
            cursor += byteLen
        }
        guard cursor == data.count else { throw ArchiveError.trailingBytes }
        return entries
    }

    /// Atomically unpacks a `CMLC` v1 archive into `destination`, replacing any existing directory.
    public static func unpack(_ data: Data, to destination: URL) throws {
        let entries = try parse(data)
        let manager = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appending(path: ".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: staging) }
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        for (relativePath, range) in entries {
            let target = staging.appending(path: relativePath)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let slice = data[data.startIndex + range.lowerBound ..< data.startIndex + range.upperBound]
            try slice.write(to: target, options: .atomic)
        }
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: destination)
        }
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    func loadLE<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        let start = startIndex + offset
        return self[start ..< start + MemoryLayout<T>.size].withUnsafeBytes {
            T(littleEndian: $0.loadUnaligned(as: T.self))
        }
    }
}
