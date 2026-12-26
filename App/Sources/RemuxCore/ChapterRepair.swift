import Foundation

/// Repairs chapters of MP4s made before the time unit was fixed. MP4s hold two chapter lists:
/// a track, which Apple players use and which had wrong times, and a simple list, which was right.
///
/// The new index and the chapter names are added at the end of the file, see MP4Index.replace.
public enum ChapterRepair {
    public struct Chapter: Sendable, Equatable { public let start: Double, title: String }

    /// The right chapters, when the chapter track differs from them
    public static func needed(for url: URL) async -> [Chapter]? {
        guard ["mp4", "m4v"].contains(url.pathExtension.lowercased()) else { return nil }
        return await Task.detached {
            guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? file.close() }
            guard let (data, _) = try? MP4Index.read(file), let index = Index(data) else { return nil }
            return index.isBroken ? index.list : nil
        }.value
    }

    /// The names, which belong at `end` in the file, and the corrected index
    static func corrected(_ data: Data, at end: UInt64) throws -> (Data, Data) {
        guard let index = Index(data), index.isBroken else { throw RemuxError("The chapters are fine already.") }
        return (MP4Index.box("mdat", index.names.reduce(Data(), +)), index.corrected(namesAt: end + 8))
    }

    // MARK: Index

    struct Index {
        let data: Data
        let moov: MP4Index.Box, track: MP4Index.Box
        let list: [Chapter]
        let trackStarts: [Double]
        let movieScale: UInt64, movieDuration: UInt64
        var seconds: Double { Double(movieDuration) / Double(movieScale) }

        init?(_ d: Data) {
            func children(_ b: MP4Index.Box) -> [MP4Index.Box] { MP4Index.boxes(d, b.body..<b.end) }
            func find(_ b: MP4Index.Box, _ path: String...) -> MP4Index.Box? {
                path.reduce(Optional(b)) { box, type in box.flatMap { children($0).first { $0.type == type } } }
            }
            guard let moov = MP4Index.boxes(d, 0..<d.count).first, let head = find(moov, "mvhd"), head.end - head.body >= 32,
                let simple = find(moov, "udta", "chpl")
            else { return nil }
            let long = d[head.body] == 1
            movieScale = UInt64(MP4Index.number(d, head.body + (long ? 20 : 12)))
            movieDuration = long ? Self.number64(d, head.body + 24) : UInt64(MP4Index.number(d, head.body + 16))
            let tracks = children(moov).filter { $0.type == "trak" }
            // The track that the others name as their chapters
            guard movieScale > 0, let link = tracks.lazy.compactMap({ find($0, "tref", "chap") }).first, link.end - link.body >= 4 else { return nil }
            let id = MP4Index.number(d, link.body)
            guard let track = tracks.first(where: { t in
                guard let h = find(t, "tkhd"), h.end - h.body >= 84 else { return false }
                return MP4Index.number(d, h.body + (d[h.body] == 1 ? 20 : 12)) == id
            }), let handler = find(track, "mdia", "hdlr"), d[handler.body + 8..<handler.body + 12].elementsEqual("text".utf8),
                let clock = find(track, "mdia", "mdhd"), let times = find(track, "mdia", "minf", "stbl", "stts"), times.end - times.body >= 8
            else { return nil }

            let scale = Double(MP4Index.number(d, clock.body + (d[clock.body] == 1 ? 20 : 12)))
            guard scale > 0 else { return nil }
            var starts: [Double] = [], ticks = 0.0
            for n in 0..<Int(MP4Index.number(d, times.body + 4)) {
                let at = times.body + 8 + n * 8
                guard at + 8 <= times.end, starts.count < 10_000 else { break }
                for _ in 0..<min(10_000, MP4Index.number(d, at)) { starts.append(ticks / scale); ticks += Double(MP4Index.number(d, at + 4)) }
            }

            var chapters: [Chapter] = [], at = simple.body + (d[simple.body] == 0 ? 4 : 8)
            guard at < simple.end else { return nil }
            let count = Int(d[at])
            at += 1
            for _ in 0..<count {
                guard at + 9 <= simple.end, case let length = Int(d[at + 8]), at + 9 + length <= simple.end else { return nil }
                chapters.append(Chapter(start: Double(Self.number64(d, at)) / 1e7, title: String(decoding: d[at + 9..<at + 9 + length], as: UTF8.self)))
                at += 9 + length
            }
            (data, self.moov, self.track, list, trackStarts) = (d, moov, track, chapters, starts)
        }

        static func number64(_ d: Data, _ at: Int) -> UInt64 { UInt64(MP4Index.number(d, at)) << 32 | UInt64(MP4Index.number(d, at + 4)) }

        /// Only when the simple list itself makes sense
        var isBroken: Bool {
            guard let first = list.first, first.start < 0.1, list.last!.start < seconds, zip(list, list.dropFirst()).allSatisfy({ $0.start < $1.start })
            else { return false }
            return list.count != trackStarts.count || zip(list, trackStarts).contains { abs($0.start - $1) > 0.5 }
        }

        // MARK: New index

        private static let scale = 48000.0

        /// Names as Apple's text track stores them, one after the other
        var names: [Data] {
            list.map { c in
                let text = Data(c.title.utf8)
                return MP4Index.bytes(UInt16(text.count)) + text + MP4Index.bytes(UInt32(12)) + Data("encd".utf8) + MP4Index.bytes(UInt32(0x100))
            }
        }

        /// The same index with a corrected chapter track. `position` is where the names are in the file.
        func corrected(namesAt position: UInt64) -> Data {
            let ticks = list.map { UInt32(($0.start * Self.scale).rounded()) }
            let end = max(UInt32((seconds * Self.scale).rounded()), ticks.last! + 1)
            let durations = zip(ticks, ticks.dropFirst() + [end]).map { $1 - $0 }
            let n = MP4Index.bytes(UInt32(list.count)), none = MP4Index.bytes(UInt32(0))

            func rebuild(_ b: MP4Index.Box) -> Data {
                func copy() -> Data { data[b.start..<b.end] }
                func parts() -> Data { MP4Index.boxes(data, b.body..<b.end).reduce(Data()) { $0 + rebuild($1) } }
                switch b.type {
                case "trak", "mdia", "minf": return MP4Index.box(b.type, parts())
                case "stbl":
                    let tables = MP4Index.box("stts", none + n + durations.reduce(Data()) { $0 + MP4Index.bytes(UInt32(1)) + MP4Index.bytes($1) })
                        + MP4Index.box("stsc", none + MP4Index.bytes(UInt32(1)) + MP4Index.bytes(UInt32(1)) + n + MP4Index.bytes(UInt32(1)))
                        + MP4Index.box("stsz", none + none + n + names.reduce(Data()) { $0 + MP4Index.bytes(UInt32($1.count)) })
                        + MP4Index.box("co64", none + MP4Index.bytes(UInt32(1)) + MP4Index.bytes(position))
                    return MP4Index.box("stbl", MP4Index.boxes(data, b.body..<b.end).filter { $0.type == "stsd" }.reduce(Data()) { $0 + rebuild($1) } + tables)
                case "edts": return Data()  // it held the wrong length; without it the track starts at 0
                case "tkhd":
                    // Version 1, because the length may need 64 bits
                    let long = data[b.body] == 1, at = b.body
                    let flags = Data([1]) + data[at + 1..<at + 4], id = data[at + (long ? 20 : 12)..<at + (long ? 24 : 16)]
                    return MP4Index.box("tkhd", flags + Data(count: 16) + id + none + MP4Index.bytes(movieDuration) + data[at + (long ? 36 : 24)..<b.end])
                case "mdhd":
                    let language = data[b.body + (data[b.body] == 1 ? 32 : 20)..<b.end]
                    return MP4Index.box("mdhd", none + none + none + MP4Index.bytes(UInt32(Self.scale)) + MP4Index.bytes(end) + language)
                default: return copy()
                }
            }
            return MP4Index.box("moov", MP4Index.boxes(data, moov.body..<moov.end).reduce(Data()) {
                $0 + ($1.start == track.start ? rebuild($1) : data[$1.start..<$1.end])
            })
        }
    }
}
