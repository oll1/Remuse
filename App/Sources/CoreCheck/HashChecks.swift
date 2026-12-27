import AVFoundation
import Foundation
@testable import RemuxCore

/// Every conversion stores checksums that fit the finished file
func checkStoredHash(_ mp4: URL) async throws {
    let stored = await ContentHash.stored(in: mp4), lines = try await stored?.check(mp4) ?? []
    let tracks = try await MediaInfo.read(mp4).audio.count, index = try MP4Index.read(FileHandle(forReadingFrom: mp4)).1
    check("  its stored checksums fit", lines.count == tracks + 1 && lines.allSatisfy(\.isSame) && index < 100, "\(lines) \(index)")
}

/// `output` was converted from `source`
func checkStoredHashes(_ output: URL, source: URL, in folder: URL) async throws {
    let fm = FileManager.default
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32)
    let two = ContentHash(video: a, audio: [a, b])
    check("hash: text", ContentHash(two.text) == two && ContentHash("v2 md5 video=\(a) audio=\(a)") == nil && ContentHash("") == nil && ContentHash("v1 md5 video=\(a) audio=") == nil)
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
    // Independent of the way it is made: the data of the tracks, taken out by ffmpeg
    let raw = try await ProcessRunner.output(Tools.locate("ffmpeg"), ["-v", "error", "-ignore_editlist", "1", "-i", mp4.path, "-map", "0:v:0", "-c", "copy", "-f", "hash", "-hash", "md5", "-"])
    check("hash: is the MD5 of the video", stored.map { raw.contains($0.video) } == true, raw)
    guard let stored else { throw RemuxError("No checksum stored") }
    check("hash: fresh file is right", try await stored.check(mp4).allSatisfy(\.isSame))
    let report = try await FileReport.read(mp4)
    check("hash: shown in the report", report.contentHash == stored && report.general.contains { $0.label == "Checksums" } && !report.tags.contains { $0.value.contains("md5") })

    // First seen by the damage check, then edited
    let sums = DamageCheck(nil)
    check("hash: quick check does not use it", try await DamageCheck(nil).check(mp4, full: false) == .new)
    check("hash: known at the first full check", try await sums.check(mp4, full: true) == .asConverted)
    check("hash: then the usual checksum", try await sums.check(mp4, full: true) == .same)
    let updated = try await Metadata.update(mp4, [.init(key: "genre", value: "Horror")])
    try fm.setAttributes([.modificationDate: Date.now.addingTimeInterval(-500)], ofItemAtPath: mp4.path)
    let kept = await ContentHash.stored(in: mp4), edited = try await sums.check(mp4, full: true)
    check("hash: still right after an update", updated.tags["genre"] == "Horror" && kept == stored && edited == .asConverted, "\(edited)")

    // One bit in the middle of the video data
    let handle = try FileHandle(forUpdating: mp4), size = try handle.seekToEnd()
    try handle.seek(toOffset: size / 2)
    let byte = try handle.read(upToCount: 1)![0]
    try handle.seek(toOffset: size / 2)
    try handle.write(contentsOf: Data([byte ^ 1]))
    try handle.close()
    check("hash: one wrong bit is found", try await stored.check(mp4).contains { !$0.isSame })
    let new = DamageCheck(nil), once = try await new.check(mp4, full: true), twice = try await new.check(mp4, full: true)
    check("hash: damage before the first check is found, every time", once == .notAsConverted && twice == .notAsConverted, "\(once) \(twice)")
    // Replacing the tag does not leave the old one
    try TrackNames.edit(output) { $0 }
    let index = try MP4Index.read(FileHandle(forReadingFrom: output)).0
    let changed = try Metadata.apply([.init(key: ContentHash.tag, value: two.text)], to: index)
    check("hash: only one tag", changed.ranges(of: Data("REMUSE_HASH".utf8)).count == 1 && changed.range(of: Data(two.text.utf8)) != nil)
}
