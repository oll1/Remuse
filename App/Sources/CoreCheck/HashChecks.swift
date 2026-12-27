import AVFoundation
import Foundation
@testable import RemuxCore

/// Every conversion stores checksums that fit the finished file
func checkStoredHash(_ mp4: URL) async throws {
    let stored = await ContentHash.stored(in: mp4), lines = try await stored?.check(mp4) ?? []
    let tracks = try await MediaInfo.read(mp4).audio.count, index = try MP4Index.read(FileHandle(forReadingFrom: mp4)).1
    // The same bytes that ffmpeg finds in the tracks
    let sums = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
    defer { try? FileManager.default.removeItem(at: sums) }
    _ = try await ProcessRunner.output(Tools.locate("ffmpeg"), ["-v", "error", "-ignore_editlist", "1", "-i", mp4.path, "-map", "0:v:0", "-map", "0:a", "-c", "copy", "-f", "streamhash", "-hash", "md5", sums.path])
    let theirs = try QualityCheck.read(sums), mine = try ContentHash.read(mp4, .md5)
    check("  its tracks are read like ffmpeg does", mine.isComplete && mine.hash.video == theirs.video && mine.hash.audio.joined(separator: " ") == theirs.audio, "\(mine) \(theirs)")
    check("  its stored checksums fit", stored?.kind == .xxh3 && stored?.added == nil && lines.count == tracks + 1 && lines.allSatisfy(\.isSame) && index < 100, "\(lines) \(index)")
}

/// `output` was converted from `source`
func checkStoredHashes(_ output: URL, source: URL, in folder: URL) async throws {
    let fm = FileManager.default
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32)
    let two = ContentHash(video: a, audio: [a, b])
    check("hash: text", ContentHash(two.text) == two && ContentHash("v3 xxh3-128 converted video=\(a) audio=\(a)") == nil && ContentHash("") == nil && ContentHash("v1 md5 video=\(a) audio=") == nil)
    var later = two
    later.added = "2026-12-27"
    check("hash: text with a date", ContentHash(later.text) == later && later.lines(two)[0].text.contains("since 2026-12-27") && two.lines(two)[0].text.contains("since the conversion"), later.text)
    // Made with shasum -a 256
    check("id: right, and the same with a date", two.id == "4905ded4ccbe8784fbb956a88a3cad71f76eabdb7ca3c3307fd5d8353e793290" && later.id == two.id && ContentHash(video: a, audio: [b, a]).id != two.id, two.id)
    check("hash: first version", ContentHash("v1 md5 video=\(a) audio=\(a),\(b)") == .init(kind: .md5, video: a, audio: [a, b]))
    // Made with xxhsum -H2
    let data = Data((0..<3_000_001).map { UInt8(truncatingIfNeeded: ($0 * 31) >> 7) }), whole = XXH3(), pieces = XXH3()
    whole.update(data: data)
    for start in stride(from: 0, to: data.count, by: 77_777) { pieces.update(data: data[start..<min(data.count, start + 77_777)]) }
    func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
    check("hash: XXH3 is right", hex(whole.value()) == "2080c219dd5b2474725892a0ac8b6a4e" && pieces.value() == whole.value() && hex(XXH3().value()) == "99aa06d3014798d86001c324468d497f", hex(whole.value()))
    let bad = two.lines(.init(video: a, audio: [a, a]))
    check("hash: names what is damaged", bad.map(\.isSame) == [true, true, false] && bad[2].text.hasPrefix("Audio track 2 is damaged"), "\(bad)")
    check("hash: lost track", two.lines(.init(video: a, audio: [a])).last?.isSame == false)

    let mp4 = folder.appendingPathComponent("a.mp4")
    try fm.copyItem(at: output, to: mp4)
    let stored = await ContentHash.stored(in: mp4), none = await ContentHash.stored(in: source)
    check("hash: stored when converting", stored?.audio.count == 1 && none == nil, "\(String(describing: stored))")
    check("hash: index stays at the start", try MP4Index.read(FileHandle(forReadingFrom: mp4)).1 < 100)
    let tags = try await MediaInfo.read(mp4).tags
    let plays = try await AVURLAsset(url: mp4).load(.isPlayable)
    check("hash: still playable, other tags are kept", plays && tags["title"] == "Movie (2020)" && tags["comment"] == nil)
    try await checkStoredHash(mp4)
    guard let stored else { throw RemuxError("No checksum stored") }
    check("hash: fresh file is right", try await stored.check(mp4).allSatisfy(\.isSame))
    let report = try await FileReport.read(mp4)
    check("hash: shown in the report", report.contentHash == stored && report.general.contains { $0.label == "Checksums" } && !report.tags.contains { $0.value.contains("video=") })

    check("id: stored when converting, and shown", ContentHash.storedID(tags) == stored.id && report.general.contains { $0.label == "Unique ID" && $0.value == stored.id } && !report.tags.contains { $0.value == stored.id })
    let shown = FileReport.sections(report, nil).flatMap(\.lines).filter { $0.label == "Checksum (XXH3)" }.map(\.left)
    check("hash: shown next to the tracks", shown == [stored.video, stored.audio[0]], "\(shown)")
    let plain = try await FileReport.read(source), pair = FileReport.sections(plain, report).flatMap(\.lines).filter { $0.label.hasPrefix("Checksum") }
    check("hash: a file without them is not different", pair.count == 3 && !pair.contains(where: \.isDifferent) && FileReport.sections(plain, report).flatMap(\.lines).contains { $0.label == "Unique ID" && !$0.isDifferent }, "\(pair)")
    let titles = FileReport.sections(report, nil).map(\.title)
    check("report: details follow general", titles.firstIndex(of: "Details") == titles.firstIndex(of: "General").map { $0 + 1 }, "\(titles)")
    var checked = report
    checked.currentHash = try await stored.current(mp4)
    func notes(_ a: FileReport, _ b: FileReport?) -> [FrameCheck.Line?] { FileReport.sections(a, b).flatMap(\.lines).filter { $0.label == "Checksum (XXH3)" }.map { b == nil ? $0.leftNote : $0.rightNote } }
    check("hash: result next to each checksum", notes(report, nil) == [nil, nil] && notes(checked, nil) == [stored.note(true), stored.note(true)] && notes(plain, checked) == notes(checked, nil), "\(notes(checked, nil))")
    checked.currentHash = .init(video: stored.video, audio: [a])
    check("hash: only the damaged track is marked", notes(checked, nil).map { $0?.isSame } == [true, false] && later.note(true).text == "Not changed since 2026-12-27")
    // First seen by the damage check, then edited
    let sums = DamageCheck(nil)
    check("hash: quick check does not use it", try await DamageCheck(nil).check(mp4, full: false) == .new)
    check("hash: known at the first full check", try await sums.check(mp4, full: true) == .contentSame)
    check("hash: then the usual checksum", try await sums.check(mp4, full: true) == .same)
    let updated = try await Metadata.update(mp4, [.init(key: "genre", value: "Horror")])
    try fm.setAttributes([.modificationDate: Date.now.addingTimeInterval(-500)], ofItemAtPath: mp4.path)
    let kept = await ContentHash.stored(in: mp4), edited = try await sums.check(mp4, full: true)
    check("hash: still right after an update", updated.tags["genre"] == "Horror" && kept == stored && ContentHash.storedID(updated.tags) == stored.id && edited == .contentSame, "\(edited)")

    // One bit in the middle of the video data
    let handle = try FileHandle(forUpdating: mp4), size = try handle.seekToEnd()
    try handle.seek(toOffset: size / 2)
    let byte = try handle.read(upToCount: 1)![0]
    try handle.seek(toOffset: size / 2)
    try handle.write(contentsOf: Data([byte ^ 1]))
    try handle.close()
    check("hash: one wrong bit is found", try await stored.check(mp4).contains { !$0.isSame })
    let new = DamageCheck(nil), once = try await new.check(mp4, full: true), twice = try await new.check(mp4, full: true)
    check("hash: damage before the first check is found, every time", once == .contentDamaged && twice == .contentDamaged, "\(once) \(twice)")
    // Made by an older version
    let old = folder.appendingPathComponent("old.mp4")
    func fresh(_ tag: String) throws {
        try? fm.removeItem(at: old)
        try fm.copyItem(at: output, to: old)
        _ = try MP4Index.replace(in: old) { index, _ in (Data(), try Metadata.apply([.init(key: ContentHash.tag, value: tag)], to: index)) }
    }
    let md5 = try ContentHash.read(output, .md5).hash
    try fresh("v1 md5 video=\(md5.video) audio=\(md5.audio[0])")
    check("hash: first version is still checked", try await DamageCheck(nil).check(old, full: true) == .contentSame)
    try fresh("")
    check("hash: no tag", await ContentHash.stored(in: old) == nil)
    // Files from before the ID
    try fresh(stored.text)
    _ = try MP4Index.replace(in: old) { index, _ in (Data(), try Metadata.apply([.init(key: ContentHash.idTag, value: "")], to: index)) }
    let noID = try await MediaInfo.read(old), fixed = try await Metadata.update(old, [], addsChecksums: true)
    check("id: added to checksums from before", !ContentHash.isComplete(in: noID) && ContentHash.isStored(in: noID) && ContentHash.isComplete(in: fixed) && ContentHash.storedID(fixed.tags) == stored.id && ContentHash(tags: fixed.tags) == stored)
    try fresh("")
    let without = try await Metadata.update(old, [])
    check("hash: only added on request", !ContentHash.isStored(in: without))
    let with = try await Metadata.update(old, [.init(key: "genre", value: "Drama 2")], addsChecksums: true), added = await ContentHash.stored(in: old)
    check("id: the same as after converting", ContentHash.storedID(with.tags) == stored.id)
    check("hash: added to a finished MP4", ContentHash.isStored(in: with) && with.tags["genre"] == "Drama 2" && added?.video == stored.video && added?.audio == stored.audio && added?.added?.count == 10, "\(String(describing: added))")
    let size1 = CopyCheck.Stamp(old)?.size, again = try await Metadata.update(old, [], addsChecksums: true)
    check("hash: not added twice", again.tags == with.tags && CopyCheck.Stamp(old)?.size == size1)
    // Cut off: nothing may be stored
    try fresh("")
    let cut = try FileHandle(forUpdating: old), places = try MP4Index.tracks(in: MP4Index.read(cut).0)
    try cut.truncate(atOffset: places[0].last!.end - 10)
    try cut.close()
    if (try? MP4Index.read(FileHandle(forReadingFrom: old))) != nil { await fails("hash: not for a cut off file", containing: "missing") { _ = try await ContentHash.make(old) } }
    // Pieces in another order, and one that crosses a block
    let odd = folder.appendingPathComponent("odd.bin"), bytes = Data((0..<20_000_000).map { UInt8(truncatingIfNeeded: ($0 * 7) >> 3) })
    try bytes.write(to: odd)
    let forward = XXH3(), backward = XXH3(), all = XXH3(), want1 = XXH3(), want2 = XXH3(), want3 = XXH3()
    try FileReader.read(odd, whole: [all], tracks: [([.init(start: 5, end: 9), .init(start: 100, end: 17_000_000)], forward), ([.init(start: 9_000_000, end: 19_000_000), .init(start: 3, end: 50)], backward)])
    want1.update(data: bytes[5..<9] + bytes[100..<17_000_000]); want2.update(data: bytes[9_000_000..<19_000_000] + bytes[3..<50]); want3.update(data: bytes)
    check("hash: pieces across blocks and in another order", forward.value() == want1.value() && backward.value() == want2.value() && all.value() == want3.value())
    check("hash: end is missing", try !FileReader.read(odd, whole: [], tracks: [([.init(start: 0, end: 20_000_001)], XXH3())]))

    // Replacing the tag does not leave the old one
    try TrackNames.edit(output) { $0 }
    let index = try MP4Index.read(FileHandle(forReadingFrom: output)).0
    let changed = try Metadata.apply(two.changes, to: index)
    check("hash: only one tag", changed.ranges(of: Data("REMUSE_HASH".utf8)).count == 1 && changed.ranges(of: Data("REMUSE_ID".utf8)).count == 1 && changed.range(of: Data(two.text.utf8)) != nil)
}
