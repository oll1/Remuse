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
        // `tidy` was interrupted at its last step. The first index is the one that players use.
        for spare in try places(file) ?? [] where spare.isIndex && spare.start != position {
            try file.seek(toOffset: spare.start + 4)
            try file.write(contentsOf: Data("free".utf8))
            try file.synchronize()
        }
        let end = try file.seekToEnd(), undo = Undo(index: position, size: end)
        let (extra, new) = try make(old, end)
        do {
            try file.seekToEnd()
            try file.write(contentsOf: extra + (resized(new).flatMap { resized(new, to: $0.count + spare) } ?? new))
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

    // MARK: Unused space

    /// Free room inside an index, so that the next one fits into its place
    static let spare = 16 << 10

    /// The index without its own free room at the end, or with exactly `size` bytes. Nil when that doesn't fit.
    static func resized(_ index: Data, to size: Int? = nil) -> Data? {
        guard let moov = boxes(index, 0..<index.count).first, moov.type == "moov", moov.body == 8 else { return nil }
        var content = index[moov.body..<moov.end]
        while let last = boxes(index, content.startIndex..<content.endIndex).last, last.type == "free", last.end == content.endIndex { content = index[content.startIndex..<last.start] }
        let bare = box("moov", Data(content))
        guard let size, size != bare.count else { return bare }
        guard size >= bare.count + 8 else { return nil }
        return box("moov", Data(content) + box("free", Data(count: size - bare.count - 8)))
    }

    private struct Place { let start: UInt64, size: UInt64; let isIndex: Bool, isOldIndex: Bool; var end: UInt64 { start + size } }
    /// Nil when the last box has no fixed length
    private static func places(_ file: FileHandle) throws -> [Place]? {
        let end = try file.seekToEnd()
        var at: UInt64 = 0, found: [Place] = []
        while at < end {
            try file.seek(toOffset: at)
            guard let head = try file.read(upToCount: 16), head.count >= 8 else { return nil }
            let short = UInt64(number(head, 0)), size = short == 1 && head.count == 16 ? UInt64(number(head, 8)) << 32 | UInt64(number(head, 12)) : short
            guard size >= 8, size <= end - at else { return nil }
            let type = head[4..<8]
            // `replace` turns an index into free room by changing its type, so its content is still there
            let isOld = type.elementsEqual("free".utf8) && short != 1 && head.count == 16 && head[12..<16].elementsEqual("mvhd".utf8)
            found.append(Place(start: at, size: size, isIndex: type.elementsEqual("moov".utf8), isOldIndex: isOld))
            at += size
        }
        return found
    }

    // MARK: Earlier versions

    /// An index from before an update, whose place was not needed again
    struct Earlier: Sendable {
        let index: Data
        fileprivate let start: UInt64, current: UInt64, size: UInt64

        /// Calls `body` with a name for ffmpeg that shows the file as it was: the old index switched on, the present one off.
        /// Nothing is copied or changed, because ffmpeg puts the pieces together while reading.
        func view<T>(of url: URL, _ body: (String) async throws -> T) async throws -> T {
            let fm = FileManager.default, folder = fm.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: folder) }
            // The real path could contain characters that separate the pieces
            let link = folder.appendingPathComponent("file"), types = folder.appendingPathComponent("types")
            try fm.createSymbolicLink(at: link, withDestinationURL: url.absoluteURL)
            try Data("moovfree".utf8).write(to: types)
            func piece(_ file: URL, _ from: UInt64, _ to: UInt64) -> String { "subfile,,start,\(from),end,\(to),,:\(file.path)" }
            var pieces: [String] = [], at: UInt64 = 0
            for (place, type) in [(start, UInt64(0)), (current, 4)].sorted(by: { $0.0 < $1.0 }) {
                pieces += [piece(link, at, place + 4), piece(types, type, type + 4)]
                at = place + 8
            }
            return try await body("concat:" + (pieces + [piece(link, at, size)]).joined(separator: "|"))
        }
    }

    /// The newest one that is still complete. Only reads the structure of the file.
    static func earlier(in url: URL) -> Earlier? {
        guard Metadata.isSupported(url), let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let all = try? places(file), let end = all.last?.end, let current = all.first(where: \.isIndex) else { return nil }
        for place in all.reversed() where place.isOldIndex && place.size < 500_000_000 {
            guard (try? file.seek(toOffset: place.start)) != nil, var index = try? file.read(upToCount: Int(place.size)), index.count == Int(place.size) else { continue }
            index.replaceSubrange(4..<8, with: "moov".utf8)
            // Something else may have been written over a part of it
            guard boxes(index, 8..<index.count).last?.end == index.count, let tracks = try? tracks(in: index), tracks.allSatisfy({ $0.allSatisfy { $0.end <= end } }) else { continue }
            return Earlier(index: index, start: place.start, current: current.start, size: end)
        }
        return nil
    }

    /// Overwrites the content of all old indexes with zeros. Only unused room is written to, so the file works at any moment.
    /// The places stay marked, so that `tidy` can use them for later updates.
    static func removeEarlier(in url: URL) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        guard let all = try places(file), let end = all.last?.end else { throw RemuxError("The structure of this MP4 is not supported.") }
        let current = try read(file).0
        for place in all where place.isOldIndex {
            // Behind the size and type of the place, and those of the first box in it
            var at = place.start + 16
            try file.seek(toOffset: at)
            while at < place.end {
                let count = min(place.end - at, 4 << 20)
                try file.write(contentsOf: Data(count: Int(count)))
                at += count
            }
        }
        try file.synchronize()
        guard try file.seekToEnd() == end, try read(file).0 == current else { throw RemuxError("The file could not be read back.") }
    }

    /// After `replace`: moves the index at the end into the place of old ones, and cuts off what is then unused.
    /// The file works at any moment: the index at the end is only removed once the copy was read back and switched on.
    /// Only the space of old indexes is used. Does nothing when the index doesn't fit there.
    /// `stopAfter`: for tests, as if the Mac was switched off after that many steps
    static func tidy(_ url: URL, stopAfter: Int = .max) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        guard let all = try places(file), let last = all.last, last.isIndex, all.count(where: \.isIndex) == 1 else { return }
        // Neighbors count as one place
        var runs: [(start: UInt64, end: UInt64)] = []
        for p in all where p.isOldIndex {
            if let r = runs.last, r.end == p.start { runs[runs.count - 1].end = p.end } else { runs.append((p.start, p.end)) }
        }
        let (index, position) = try read(file)
        guard position == last.start, let bare = resized(index) else { return }
        let needed = UInt64(bare.count)
        guard let run = runs.first(where: { ($0.start + needed == $0.end || $0.start + needed + 8 <= $0.end) && $0.end - $0.start < 1 << 32 }) else { return }
        // Before the last index, everything behind the new one is cut off. Elsewhere, all of the place is filled.
        let room = run.end - run.start, isAtEnd = run.end == last.start, wanted = needed + UInt64(spare)
        let size = isAtEnd && wanted + 8 <= room ? wanted : room
        guard let new = resized(index, to: Int(size)) else { return }
        let cut = isAtEnd ? run.start + size : runs.last.map { $0.end == last.start ? $0.start : last.start } ?? last.start

        var steps = 0
        func step(_ at: UInt64, _ data: Data) throws -> Bool {
            guard steps < stopAfter else { return false }
            steps += 1
            try file.seek(toOffset: at)
            try file.write(contentsOf: data)
            try file.synchronize()
            return true
        }
        // One free place, whose content doesn't matter
        guard try step(run.start, bytes(UInt32(room))) else { return }
        let rest = room > size ? bytes(UInt32(room - size)) + Data("free".utf8) : Data()
        guard try step(run.start + 8, new.dropFirst(8) + rest) else { return }
        try file.seek(toOffset: run.start + 8)
        guard try file.read(upToCount: new.count - 8) == new.dropFirst(8) else { throw RemuxError("The new index could not be read back.") }
        guard try step(run.start, bytes(UInt32(size))) else { return }
        // Now there are two that are the same
        guard try step(run.start + 4, Data("moov".utf8)) else { return }
        guard steps < stopAfter else { return }
        try file.truncate(atOffset: cut)
        try file.synchronize()
    }
}
