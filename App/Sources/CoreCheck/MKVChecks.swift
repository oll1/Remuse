import AVFoundation
import Foundation
@testable import RemuxCore

/// The same bytes that ffmpeg finds in the tracks
func checkMKVReader(_ mkv: URL, _ name: String) async throws {
    let sums = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
    defer { try? FileManager.default.removeItem(at: sums) }
    _ = try await ProcessRunner.output(Tools.locate("ffmpeg"), ["-v", "error", "-i", mkv.path, "-map", "0:v:0", "-map", "0:a", "-c", "copy", "-f", "streamhash", "-hash", "md5", sums.path])
    let theirs = try QualityCheck.read(sums), all = XXH3(), mine = try ContentHash.read(mkv, .md5, whole: [all]), plain = XXH3()
    plain.update(data: try Data(contentsOf: mkv))
    check("mkv: \(name) is read like ffmpeg does", mine.isComplete && mine.hash.video == theirs.video && mine.hash.audio.joined(separator: " ") == theirs.audio && all.value() == plain.value(), "\(mine) \(theirs)")
}

func checkMKVs(in folder: URL) async throws {
    let fm = FileManager.default, ffmpeg = try Tools.locate("ffmpeg")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try checkBlocks(in: folder)

    func make(_ name: String, _ more: [String]) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=24:d=4", "-f", "lavfi", "-i", "anoisesrc=d=4:seed=1", "-f", "lavfi", "-i", "anoisesrc=d=4:seed=2", "-map", "0", "-map", "1", "-map", "2",
            "-c:v", "libx265", "-x265-params", "log-level=error", "-c:a:0", "flac", "-c:a:1", "ac3", "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=deu", "-metadata", "title=Movie", "-metadata", "MY_TAG=ä & <b>"] + more + [url.path])
        return url
    }
    let mkv = try await make("a.mkv", []), live = try await make("live.mkv", ["-live", "1", "-f", "matroska"])
    try await checkMKVReader(mkv, "file of ffmpeg")
    try await checkMKVReader(live, "file without lengths")

    // Cut off, or with a broken structure
    let data = try Data(contentsOf: mkv), broken = folder.appendingPathComponent("broken.mkv")
    try data.prefix(data.count * 2 / 3).write(to: broken)
    let whole = XXH3(), plain = XXH3()
    plain.update(data: data.prefix(data.count * 2 / 3))
    check("mkv: cut off file is not complete", try !ContentHash.read(broken, whole: [whole]).isComplete && whole.value() == plain.value())
    await fails("mkv: no checksums for a cut off file", containing: "missing") { _ = try await ContentHash.make(broken) }

    let status = await ToolStatus.mkvToolNix()
    if case .found(let version) = status.state { check("mkv: version of MKVToolNix", version.first?.isNumber == true, version) }
    guard status.works, let merge = MKVTags.locate("mkvmerge"), let extract = MKVTags.locate("mkvextract") else { return print("  MKVToolNix is missing, so its checks are left out") }
    let laced = folder.appendingPathComponent("laced.mkv")
    _ = try await ProcessRunner.output(merge, ["-q", "-o", laced.path, mkv.path])
    try await checkMKVReader(laced, "file of mkvmerge")
    let packed = folder.appendingPathComponent("packed.mkv")
    _ = try await ProcessRunner.output(merge, ["-q", "-o", packed.path, "--compression", "1:zlib", mkv.path])
    await fails("mkv: packed tracks are not supported", containing: "packed") { _ = try ContentHash.read(packed) }

    func trackTags(_ url: URL) async throws -> String {
        let file = folder.appendingPathComponent("tags.xml")
        try? fm.removeItem(at: file)
        _ = try await ProcessRunner.output(extract, [url.path, "tags", file.path])
        let all = try XMLDocument(data: Data(contentsOf: file)).rootElement()?.elements(forName: "Tag") ?? []
        return all.filter { $0.xmlString.contains("TrackUID") }.map(\.xmlString).joined()
    }
    for (name, url) in [("ffmpeg", mkv), ("mkvmerge", laced)] {
        let before = try await MediaInfo.read(url), hash = try ContentHash.read(url).hash, tags = try await trackTags(url), size = CopyCheck.Stamp(url)!.size
        try await MKVTags.addChecksums(url)
        let after = try await MediaInfo.read(url), stored = await ContentHash.stored(in: url)
        check("mkv: checksums added to file of \(name)", stored?.video == hash.video && stored?.audio == hash.audio && stored?.kinds == hash.kinds && stored?.added != nil && ContentHash.storedID(after.tags) == hash.id, "\(String(describing: stored))")
        let same = try await trackTags(url) == tags, now = try ContentHash.read(url)
        check("mkv: everything else is kept", same && !tags.isEmpty && after.tags["MY_TAG"] == "ä & <b>" && after.tags["title"] == before.tags["title"] && now.isComplete && now.hash == hash && CopyCheck.Stamp(url)!.size - size < 20_000)
        try await MKVTags.addChecksums(url)
        check("mkv: not added twice", try await MediaInfo.read(url).tags == after.tags)
        try await checkMKVReader(url, "file with checksums")
    }
    // A second time with other values: replaced, not doubled
    let two = [(MKVDetails.Tag(level: 50, name: "REMUSE_HASH"), "x"), (MKVDetails.Tag(level: 50, name: "REMUSE_ID"), "y")]
    let once = try MKVTags.merged(Data(), two), again = String(decoding: try MKVTags.merged(once, two), as: UTF8.self)
    check("mkv: tags are not doubled", again.ranges(of: "REMUSE_HASH").count == 1 && again.ranges(of: "<Tag>").count == 1, again)

    guard let stored = await ContentHash.stored(in: mkv) else { throw RemuxError("No checksums stored") }
    check("mkv: damage check knows them", try await DamageCheck(nil).check(mkv, full: true) == .contentSame)
    var report = try await FileReport.read(mkv)
    let shown = FileReport.sections(report, nil).flatMap(\.lines).filter { $0.label == "Checksum (XXH3)" }.map(\.left)
    report.currentHash = try await stored.current(mkv)
    check("mkv: shown in the report", shown == [stored.video] + stored.audio && report.hasChecksums && FileReport.sections(report, nil).flatMap(\.lines).filter { $0.leftNote?.isSame == true }.map(\.label) == ["Unique ID"] + [String](repeating: "Checksum (XXH3)", count: 3), "\(shown)")

    // The MP4 remembers what it was made from
    let info = try await MediaInfo.read(mkv)
    var settings = JobSettings.suggested(for: info)
    (settings.kind, settings.title, settings.year) = (.movie, "Made", "2020")
    let mp4 = try await Converter(info: info, settings: settings, outputFolder: folder, replaceExisting: true) { _ in }.run().file
    let made = try await Metadata.update(mp4, [.init(key: "genre", value: "Drama")]), other = try await FileReport.read(mp4)
    check("mkv: ID of the original in the MP4", ContentHash.sourceID(made.tags) == stored.id && ContentHash.storedID(made.tags) != stored.id && !other.tags.contains { $0.value == stored.id })
    func note(_ a: FileReport, _ b: FileReport?) -> [FrameCheck.Line?] { FileReport.sections(a, b).flatMap(\.lines).filter { $0.label == "Source Unique ID" }.map { $0.leftNote ?? $0.rightNote } }
    check("mkv: comparing says that they belong together", note(report, other).first??.text == "Made from the file on the left" && note(other, report).first??.text == "Made from the file on the right" && note(other, nil) == [nil])
    try await checkStoredHash(mp4)

    // One wrong bit in the middle
    let handle = try FileHandle(forUpdating: mkv), size = try handle.seekToEnd()
    try handle.seek(toOffset: size / 2)
    let byte = try handle.read(upToCount: 1)![0]
    try handle.seek(toOffset: size / 2)
    try handle.write(contentsOf: Data([byte ^ 1]))
    try handle.close()
    check("mkv: one wrong bit is found", try await DamageCheck(nil).check(mkv, full: true) == .contentDamaged)
}

/// All ways to store several frames in one block, and a beginning that is left out
private func checkBlocks(in folder: URL) throws {
    func element(_ id: [UInt8], _ body: [UInt8]) -> [UInt8] { id + [0x10, UInt8(body.count >> 16 & 255), UInt8(body.count >> 8 & 255), UInt8(body.count & 255)] + body }
    func track(_ number: UInt8, _ type: UInt8, _ codec: String, _ prefix: [UInt8] = []) -> [UInt8] {
        var parts = element([0xD7], [number]) + element([0x83], [type])
        parts += element([0x86], Array(codec.utf8))
        if !prefix.isEmpty {
            let method = element([0x42, 0x54], [3]) + element([0x42, 0x55], prefix)
            parts += element([0x6D, 0x80], element([0x62, 0x40], element([0x50, 0x34], method)))
        }
        return element([0xAE], parts)
    }
    func frame(_ count: Int, _ seed: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: $0 * 7 + seed) } }
    let a = frame(700, 1), b = frame(255, 2), c = frame(300, 3), same = [frame(50, 4), frame(50, 5), frame(50, 6)], v = frame(20_000, 7), text = frame(40, 8)
    func block(_ track: UInt8, _ lacing: UInt8, _ head: [UInt8], _ frames: [[UInt8]]) -> [UInt8] {
        let start: [UInt8] = [0x80 | track, 0, 0, lacing << 1]
        return start + head + frames.flatMap { $0 }
    }
    // 700, then -445, then the rest
    let step = 0x4000 - 445 + 8191, ebml: [UInt8] = [2, 0x42, 0xBC, UInt8(step >> 8), UInt8(step & 255)]
    let xiph: [UInt8] = [2, 255, 255, 190, 255, 0], simple: [UInt8] = [0xA3]
    var cluster = element([0xE7], [0])
    cluster += element(simple, block(1, 0, [], [v]))
    cluster += element(simple, block(2, 1, xiph, [a, b, c]))
    cluster += element([0xA0], element([0xA1], block(2, 3, ebml, [a, b, c])) + element([0x9B], [1]))
    cluster += element(simple, block(2, 2, [2], same))
    cluster += element(simple, block(3, 0, [], [text]))
    cluster += element([0xEC], frame(100, 9))
    cluster += element(simple, block(4, 1, xiph, [a, b, c]))
    var list = track(1, 1, "V_MPEGH/ISO/HEVC") + track(2, 2, "A_AC3")
    list += track(3, 17, "S_TEXT/UTF8") + track(4, 2, "A_DTS", [0x7F, 0xFE])
    let content = element([0x16, 0x54, 0xAE, 0x6B], list) + element([0x1F, 0x43, 0xB6, 0x75], cluster)
    let file = element([0x1A, 0x45, 0xDF, 0xA3], [0]) + element([0x18, 0x53, 0x80, 0x67], content)
    let url = folder.appendingPathComponent("blocks.mkv")
    try Data(file).write(to: url)
    let (hash, isComplete) = try ContentHash.read(url)
    func sum(_ d: [UInt8]) -> String { let x = XXH3(); x.update(data: Data(d)); return x.value().map { String(format: "%02x", $0) }.joined() }
    let laced = [a, b, c, a, b, c].flatMap { $0 } + same.flatMap { $0 }, stripped: [UInt8] = [a, b, c].flatMap { (frame: [UInt8]) -> [UInt8] in [0x7F, 0xFE] + frame }
    check("mkv: several frames in a block", isComplete && hash.video == sum(v) && hash.audio == [sum(laced), sum(stripped)] && hash.kinds == ["hvc1/20000", "ac-3/\(laced.count)", "dtsc/\(stripped.count)"], "\(hash)")
}
