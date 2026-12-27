import Foundation

/// The second picture layer of a disc with Dolby Vision
public enum DolbyLayer: Sendable, Equatable {
    /// "Minimal enhancement layer": has no picture data
    case mel
    /// "Full enhancement layer": corrects the HDR10 picture
    case fel

    public var name: String { self == .mel ? "MEL" : "FEL" }
    public var note: String {
        self == .mel ? "MEL: the second layer of this disc has no picture detail, so the MP4 loses nothing."
            : "FEL: the second layer of this disc can have extra picture detail, which is not in the MP4. Keep the MKV for the full quality."
    }

    /// Looks at one second in five places. Nil when the file has no such layer.
    public static func read(_ info: MediaInfo) async throws -> DolbyLayer? {
        guard info.canKeepDolbyVision, info.duration > 0 else { return nil }
        var found: DolbyLayer?
        for place in DolbyVisionMP4.places {
            let layer = parse(try await DolbyVisionMP4.summary(of: info.url, at: info.duration * place))
            if layer == .fel { return .fel }
            found = found ?? layer
        }
        return found
    }

    /// dovi_tool writes "Profile: 7 (MEL)", or "Profile: 7 (FEL, MEL)" when a video has both
    static func parse(_ text: String) -> DolbyLayer? {
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { $0.contains("Profile: 7") }) else { return nil }
        return line.contains("FEL") ? .fel : line.contains("MEL") ? .mel : nil
    }
}

/// Turns the Dolby Vision data of a Blu-ray (profile 7) into profile 8.1, which Apple devices play.
/// ffmpeg writes the MP4 from the original without the second picture layer, so all times stay right.
/// Then the small Dolby block of every frame is replaced in place. The picture itself is not touched.
enum DolbyVisionMP4 {
    /// Where samples are taken, as parts of the length. The middle comes first, because there are no logos or credits.
    static let places = [0.5, 0.25, 0.75, 0.05, 0.95]

    /// What dovi_tool says about one second of a video
    static func summary(of url: URL, at seconds: Double) async throws -> String {
        let tool = try tool(), fm = FileManager.default, work = fm.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let video = work.appendingPathComponent("piece.hevc"), data = work.appendingPathComponent("piece.bin")
        _ = try await ProcessRunner.output(
            Tools.locate("ffmpeg"),
            ["-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-ss", String(format: "%.3f", seconds), "-t", "1", "-i", url.path, "-map", "0:v:0", "-c", "copy", "-bsf:v", "hevc_mp4toannexb", "-f", "hevc", video.path])
        _ = try await ProcessRunner.output(tool, ["extract-rpu", video.path, "-o", data.path])
        return try await ProcessRunner.output(tool, ["info", "-s", data.path])
    }

    static func tool() throws -> URL {
        let folder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
        let file = folder.appendingPathComponent("dovi_tool")
        guard FileManager.default.isExecutableFile(atPath: file.path) else { throw RemuxError("dovi_tool is missing in this app.") }
        return file
    }

    /// Before converting, because it takes long
    static func checkTools() async throws {
        _ = try tool()
        // Older versions don't have this filter
        let help = try? await ProcessRunner.output(Tools.locate("ffmpeg"), ["-hide_banner", "-h", "bsf=dovi_split"])
        guard help?.contains("bl_rpu") == true else {
            throw RemuxError("This version of ffmpeg can't keep Dolby Vision. Update it with \"brew upgrade ffmpeg\", or turn off \"Keep Dolby Vision\".")
        }
    }

    static func convert(_ mp4: URL, from original: URL, in work: URL) async throws {
        let tool = try tool(), frames = try count(mp4)
        let old = work.appendingPathComponent("dolby7.bin"), new = work.appendingPathComponent("dolby8.bin"), mode = work.appendingPathComponent("mode.json")
        try Data(#"{"mode":2}"#.utf8).write(to: mode)
        _ = try await ProcessRunner.output(tool, ["extract-rpu", original.path, "-l", "\(frames)", "-o", old.path])
        _ = try await ProcessRunner.output(tool, ["editor", "-i", old.path, "-j", mode.path, "-o", new.path])
        let replacing = Task.detached { try replace(in: mp4, split(Data(contentsOf: old)), with: split(Data(contentsOf: new))) }
        try await withTaskCancellationHandler { try await replacing.value } onCancel: { replacing.cancel() }
    }

    static func count(_ mp4: URL) throws -> Int {
        let file = try FileHandle(forReadingFrom: mp4)
        defer { try? file.close() }
        let (index, position) = try MP4Index.read(file)
        return try read(index, at: position).sizes.count
    }

    static func split(_ d: Data) -> [Data] {
        let start = Data([0, 0, 0, 1])
        var blocks: [Data] = [], at = d.range(of: start)
        while let here = at {
            at = d.range(of: start, in: here.upperBound..<d.endIndex)
            var end = at?.lowerBound ?? d.endIndex
            while end > here.upperBound, d[end - 1] == 0 { end -= 1 }
            blocks.append(Data(d[here.upperBound..<end]))
        }
        return blocks
    }

    // MARK: Replacing in the MP4

    struct Video { var offsets: [UInt64], sizes: [Int], order: [Int], config: UInt64?, enhancement: UInt64? }

    /// Both lists are in the order the frames are shown
    static func replace(in mp4: URL, _ old: [Data], with blocks: [Data]) throws {
        let file = try FileHandle(forUpdating: mp4)
        defer { try? file.close() }
        let (index, position) = try MP4Index.read(file)
        let video = try read(index, at: position)
        guard old.count == blocks.count else { throw RemuxError("Not all Dolby Vision data could be converted.") }
        guard let config = video.config else { throw RemuxError("The MP4 is not marked as Dolby Vision.") }
        let handle = file.fileDescriptor
        func get(_ at: UInt64, _ count: Int) throws -> [UInt8] {
            var b = [UInt8](repeating: 0, count: count)
            guard pread(handle, &b, count, off_t(at)) == count else { throw RemuxError("The MP4 could not be read.") }
            return b
        }
        func put(_ at: UInt64, _ d: Data) throws {
            guard d.withUnsafeBytes({ pwrite(handle, $0.baseAddress, d.count, off_t(at)) }) == d.count else { throw RemuxError("The MP4 could not be written.") }
        }
        var found: [(frame: Int, at: UInt64, size: Int)] = []
        for frame in video.sizes.indices {
            if frame % 1000 == 0 { try Task.checkCancellation() }
            var at = video.offsets[frame]
            let end = at + UInt64(video.sizes[frame])
            while at + 6 <= end {
                let h = try get(at, 5), size = h[0..<4].reduce(0) { $0 << 8 | Int($1) }
                guard size >= 2, at + 4 + UInt64(size) <= end else { throw RemuxError("The video data has an unexpected structure.") }
                if h[4] >> 1 & 63 == 62 { found.append((frame, at, size + 4)) }
                at += UInt64(size + 4)
            }
        }
        // Apple's decoder stops at a frame without the data. That happens where a video was cut, not on a complete disc.
        guard found.count == video.sizes.count else {
            throw RemuxError("\(video.sizes.count - found.count) frames have no Dolby Vision data, and Apple devices would stop playing there. Turn off \"Keep Dolby Vision\" for this file.")
        }
        guard found.count == blocks.count else { throw RemuxError("The Dolby Vision data has \(blocks.count) frames, but the video has \(found.count).") }
        found.sort { video.order[$0.frame] < video.order[$1.frame] }
        // Proves that each converted block belongs to its frame, before anything is changed
        for (n, place) in found.enumerated() {
            guard try Data(get(place.at + 6, place.size - 6)) == old[n] else { throw RemuxError("The Dolby Vision data of frame \(video.order[place.frame]) doesn't match the original.") }
        }
        for (n, place) in found.enumerated() { try put(place.at, try fitted(blocks[n], to: place.size)) }
        // The mark itself: profile 8, no second layer, HDR10 picture. It has another name from profile 8 on.
        var mark = try get(config + 8, 5)
        mark[2] = 8 << 1 | mark[2] & 1
        mark[3] = mark[3] & 0b1111_1000 | 0b101
        mark[4] = 1 << 4 | mark[4] & 15
        try put(config + 8, Data(mark))
        try put(config + 4, Data("dvvC".utf8))
        if let enhancement = video.enhancement { try put(enhancement + 4, Data("free".utf8)) }
        try file.synchronize()
    }

    /// The block with its header, and before it the filler that the format has for this
    static func fitted(_ block: Data, to size: Int) throws -> Data {
        let new = MP4Index.bytes(UInt32(block.count + 2)) + Data([0x7C, 0x01]) + block, gap = size - new.count
        if gap == 0 { return new }
        guard gap >= 7 else { throw RemuxError("The converted Dolby Vision data doesn't fit.") }
        return MP4Index.bytes(UInt32(gap - 4)) + Data([0x4C, 0x01]) + Data(repeating: 0xFF, count: gap - 7) + Data([0x80]) + new
    }

    static func read(_ d: Data, at position: UInt64) throws -> Video {
        func n(_ at: Int) -> Int { Int(MP4Index.number(d, at)) }
        func inside(_ box: MP4Index.Box, _ name: String, skip: Int = 0) -> MP4Index.Box? { MP4Index.boxes(d, box.body + skip..<box.end).first { $0.type == name } }
        guard let moov = MP4Index.boxes(d, 0..<d.count).first else { throw RemuxError("The MP4 has no index.") }
        for track in MP4Index.boxes(d, moov.body..<moov.end) where track.type == "trak" {
            guard let media = inside(track, "mdia"), let handler = inside(media, "hdlr"), d[handler.body + 8..<handler.body + 12].elementsEqual("vide".utf8),
                let table = inside(media, "minf").flatMap({ inside($0, "stbl") }), let kinds = inside(table, "stsd"), let kind = MP4Index.boxes(d, kinds.body + 8..<kinds.end).first,
                let stsz = inside(table, "stsz"), let stsc = inside(table, "stsc"), let stts = inside(table, "stts") else { continue }
            let count = n(stsz.body + 8), fixed = n(stsz.body + 4)
            let sizes = (0..<count).map { fixed > 0 ? fixed : n(stsz.body + 12 + 4 * $0) }
            var chunks: [UInt64] = []
            if let co64 = inside(table, "co64") { chunks = (0..<n(co64.body + 4)).map { UInt64(n(co64.body + 8 + 8 * $0)) << 32 | UInt64(n(co64.body + 12 + 8 * $0)) } }
            else if let stco = inside(table, "stco") { chunks = (0..<n(stco.body + 4)).map { UInt64(n(stco.body + 8 + 4 * $0)) } }
            var offsets: [UInt64] = [], run = 0
            let runs = n(stsc.body + 4)
            for (c, chunk) in chunks.enumerated() {
                while run + 1 < runs, n(stsc.body + 8 + 12 * (run + 1)) <= c + 1 { run += 1 }
                var at = chunk
                for _ in 0..<n(stsc.body + 12 + 12 * run) where offsets.count < count { at += { offsets.append(at); return UInt64(sizes[offsets.count - 1]) }() }
            }
            guard offsets.count == count else { break }
            // When each frame is shown: its place in the file plus a shift
            var times: [Int] = [], time = 0
            for e in 0..<n(stts.body + 4) { for _ in 0..<n(stts.body + 8 + 8 * e) { times.append(time); time += n(stts.body + 12 + 8 * e) } }
            guard times.count == count else { break }
            if let ctts = inside(table, "ctts") {
                var i = 0
                for e in 0..<n(ctts.body + 4) { for _ in 0..<n(ctts.body + 8 + 8 * e) where i < count { times[i] += Int(Int32(bitPattern: MP4Index.number(d, ctts.body + 12 + 8 * e))); i += 1 } }
            }
            var order = [Int](repeating: 0, count: count)
            for (place, frame) in times.indices.sorted(by: { times[$0] < times[$1] }).enumerated() { order[frame] = place }
            let extras = MP4Index.boxes(d, kind.body + 78..<kind.end)
            func place(_ names: [String]) -> UInt64? { extras.first { names.contains($0.type) }.map { position + UInt64($0.start) } }
            return Video(offsets: offsets, sizes: sizes, order: order, config: place(["dvcC", "dvvC"]), enhancement: place(["hvcE"]))
        }
        throw RemuxError("The structure of this MP4 is not supported.")
    }
}
