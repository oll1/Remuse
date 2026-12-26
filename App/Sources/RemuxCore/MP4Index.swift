import Foundation

/// Reads the structure of MP4 files, which consist of nested boxes
enum MP4Index {
    struct Box { let type: String, start: Int, body: Int, end: Int }

    static func boxes(_ d: Data, _ range: Range<Int>) -> [Box] {
        var found: [Box] = [], at = range.lowerBound
        while at + 8 <= range.upperBound {
            var size = Int(number(d, at)), body = at + 8
            if size == 1, at + 16 <= range.upperBound { size = Int(number(d, at + 8)) << 32 | Int(number(d, at + 12)); body = at + 16 }
            if size == 0 { size = range.upperBound - at }
            guard size >= body - at, size <= range.upperBound - at else { break }
            found.append(Box(type: String(decoding: d[at + 4..<at + 8], as: Unicode.ASCII.self), start: at, body: body, end: at + size))
            at += size
        }
        return found
    }
    static func number(_ d: Data, _ at: Int) -> UInt32 { d[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) } }

    /// The index ("moov") without the video data, which can be many gigabytes
    static func read(_ file: FileHandle) throws -> (Data, UInt64) {
        let end = try file.seekToEnd()
        var at: UInt64 = 0
        while at + 8 <= end {
            try file.seek(toOffset: at)
            guard let head = try file.read(upToCount: 16), head.count >= 8 else { break }
            var size = UInt64(number(head, 0))
            if size == 1, head.count == 16 { size = UInt64(number(head, 8)) << 32 | UInt64(number(head, 12)) }
            if size == 0 { size = end - at }
            guard size >= 8, size <= end - at else { break }
            if head[4..<8].elementsEqual("moov".utf8) {
                guard size < 500_000_000 else { break }
                try file.seek(toOffset: at)
                guard let data = try file.read(upToCount: Int(size)), data.count == Int(size) else { break }
                return (data, at)
            }
            at += size
        }
        throw RemuxError("The structure of this MP4 is not supported.")
    }

    /// Something can only be added when the last box has a fixed length
    static func endsCleanly(_ file: FileHandle) throws -> Bool {
        let end = try file.seekToEnd()
        var at: UInt64 = 0
        while at < end {
            try file.seek(toOffset: at)
            guard let head = try file.read(upToCount: 16), head.count >= 8 else { return false }
            var size = UInt64(number(head, 0))
            if size == 1, head.count == 16 { size = UInt64(number(head, 8)) << 32 | UInt64(number(head, 12)) }
            guard size >= 8, size <= end - at else { return false }
            at += size
        }
        return true
    }

    static func box(_ type: String, _ content: Data) -> Data { bytes(UInt32(content.count + 8)) + Data(type.utf8) + content }
    static func bytes<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }

    // MARK: Writing

    struct Undo: Sendable {
        let index: UInt64, size: UInt64
        func run(_ url: URL) throws {
            let file = try FileHandle(forUpdating: url)
            defer { try? file.close() }
            try file.seek(toOffset: index + 4)
            try file.write(contentsOf: Data("moov".utf8))
            try file.truncate(atOffset: size)
            try file.synchronize()
        }
    }

    /// Adds a new index at the end of the file. The old one is only switched off once that is complete,
    /// so the file works at any moment, and nothing else in it is moved or changed.
    /// `make` gets the old index and the size of the file. It returns data to put before the new index, and the new index.
    static func replace(in url: URL, _ make: (Data, UInt64) throws -> (Data, Data)) throws -> Undo {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        guard try endsCleanly(file) else { throw RemuxError("The structure of this MP4 is not supported.") }
        let (old, position) = try read(file)
        let end = try file.seekToEnd(), undo = Undo(index: position, size: end)
        let (extra, new) = try make(old, end)
        do {
            try file.seekToEnd()
            try file.write(contentsOf: extra + new)
            try file.synchronize()
            // From here on, players use the new index
            try file.seek(toOffset: position + 4)
            try file.write(contentsOf: Data("free".utf8))
            try file.synchronize()
        } catch {
            try? undo.run(url)
            throw error
        }
        return undo
    }
}
