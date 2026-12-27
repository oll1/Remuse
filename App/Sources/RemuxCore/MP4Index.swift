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

    // MARK: Data of the tracks

    /// A piece of a track in the file
    struct Chunk: Equatable { let start: UInt64, end: UInt64 }

    /// Where the data of the first video track and of all audio tracks is, in the order of playing
    static func tracks(in index: Data) throws -> [[Chunk]] { try contents(of: index).map(\.chunks) }
    /// `kind`: format and size in bytes, such as "alac/1234567"
    static func contents(of index: Data) throws -> [(kind: String, chunks: [Chunk])] {
        let unsupported = RemuxError("The structure of this MP4 is not supported.")
        guard let moov = boxes(index, 0..<index.count).first, moov.type == "moov" else { throw unsupported }
        func child(_ b: Box?, _ type: String) -> Box? { b.flatMap { b in boxes(index, b.body..<b.end).first { $0.type == type } } }
        var video: (kind: String, chunks: [Chunk])?, audio: [(kind: String, chunks: [Chunk])] = []
        for track in boxes(index, moov.body..<moov.end) where track.type == "trak" {
            let media = child(track, "mdia")
            guard let handler = child(media, "hdlr"), handler.end - handler.body >= 12 else { continue }
            let kind = String(decoding: index[handler.body + 8..<handler.body + 12], as: Unicode.ASCII.self)
            guard kind == "soun" || (kind == "vide" && video == nil) else { continue }
            let table = child(child(media, "minf"), "stbl")
            guard let sizes = child(table, "stsz"), let groups = child(table, "stsc"), let places = child(table, "stco") ?? child(table, "co64") else { throw unsupported }
            let parts = try chunks(index, sizes, groups, places, isLarge: places.type == "co64")
            // The name of the first description of the data
            guard let about = child(table, "stsd"), about.end - about.body >= 16 else { throw unsupported }
            let allowed = Set("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-.".utf8)
            let format = String(decoding: index[about.body + 12..<about.body + 16].map { allowed.contains($0) ? $0 : UInt8(ascii: "_") }, as: Unicode.ASCII.self)
            let found = (kind: "\(format)/\(parts.reduce(0) { $0 + $1.end - $1.start })", chunks: parts)
            if kind == "vide" { video = found } else { audio.append(found) }
        }
        guard let video, !video.chunks.isEmpty, !audio.isEmpty else { throw unsupported }
        return [video] + audio
    }

    /// The tables can have millions of entries
    private static func chunks(_ index: Data, _ sizes: Box, _ groups: Box, _ places: Box, isLarge: Bool) throws -> [Chunk] {
        try index.withUnsafeBytes { raw in
            func number(_ at: Int) -> Int { Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt32.self))) }
            let unsupported = RemuxError("The structure of this MP4 is not supported.")
            guard sizes.end - sizes.body >= 12, groups.end - groups.body >= 8, places.end - places.body >= 8 else { throw unsupported }
            let same = number(sizes.body + 4), samples = number(sizes.body + 8), groupCount = number(groups.body + 4), count = number(places.body + 4), width = isLarge ? 8 : 4
            guard same > 0 || sizes.end - sizes.body >= 12 + samples * 4, groups.end - groups.body >= 8 + groupCount * 12, places.end - places.body >= 8 + count * width else { throw unsupported }
            var result: [Chunk] = [], sample = 0, group = 0
            result.reserveCapacity(count)
            for n in 0..<count {
                while group + 1 < groupCount, number(groups.body + 8 + (group + 1) * 12) <= n + 1 { group += 1 }
                guard group < groupCount else { throw unsupported }
                let last = min(samples, sample + number(groups.body + 12 + group * 12))
                var bytes = same * (last - sample)
                if same == 0 { for s in sample..<last { bytes += number(sizes.body + 12 + s * 4) } }
                sample = last
                let at = places.body + 8 + n * width
                let start = isLarge ? UInt64(number(at)) << 32 | UInt64(number(at + 4)) : UInt64(number(at))
                result.append(Chunk(start: start, end: start + UInt64(bytes)))
            }
            // Every sample has to be somewhere
            guard sample == samples else { throw unsupported }
            return result
        }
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
