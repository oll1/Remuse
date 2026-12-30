import AVFoundation
import CryptoKit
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
    check("id: right, and the same with a date", two.id == "4905ded4ccbe8784fbb956a88a3cad71f76eabdb7ca3c3307fd5d8353e793290" && later.id == two.id && ContentHash(video: a, audio: [b, a]).id == two.id && ContentHash(video: b, audio: [a, a]).id != two.id, two.id)
    checkMatching()
    try await checkUnusedSpace(output, in: folder)
    try await checkMovedTracks(in: folder)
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
    func idNote(_ r: FileReport) -> FrameCheck.Line? { FileReport.sections(r, nil).flatMap(\.lines).first { $0.label == "Unique ID" }?.leftNote }
    check("id: valid after the check", idNote(report) == nil && idNote(checked)?.isSame == true && idNote(checked)?.text.hasPrefix("Valid") == true)
    checked.currentHash = .init(video: stored.video, audio: [a])
    check("id: not valid for other sound", idNote(checked)?.isSame == false)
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
        _ = try MP4Index.replace(in: old) { index, _ in (Data(), try Metadata.apply([.init(key: ContentHash.tag, value: tag), .init(key: ContentHash.idTag, value: "")], to: index)) }
    }
    let md5 = try ContentHash.read(output, .md5).hash
    try fresh("v1 md5 video=\(md5.video) audio=\(md5.audio[0])")
    check("hash: first version is still checked", try await DamageCheck(nil).check(old, full: true) == .contentSame)
    try fresh("")
    check("hash: no tag", await ContentHash.stored(in: old) == nil)
    // Files from before the ID
    var before = stored
    before.kinds = []
    try fresh(before.text)
    let noID = try await MediaInfo.read(old), fixed = try await Metadata.update(old, [], addsChecksums: true)
    check("id: added to checksums from before", !ContentHash.isComplete(in: noID) && ContentHash.isStored(in: noID) && ContentHash.isComplete(in: fixed) && ContentHash.storedID(fixed.tags) == stored.id && ContentHash(tags: fixed.tags) == stored && before.text.hasPrefix("v2 ") && stored.text.hasPrefix("v3 "))
    try fresh("")
    let without = try await Metadata.update(old, [])
    check("hash: only added on request", !ContentHash.isStored(in: without))
    let with = try await Metadata.update(old, [.init(key: "genre", value: "Drama 2")], addsChecksums: true), added = await ContentHash.stored(in: old)
    check("id: the same as after converting", ContentHash.storedID(with.tags) == stored.id)
    check("hash: added to a finished MP4", ContentHash.isStored(in: with) && with.tags["genre"] == "Drama 2" && added?.video == stored.video && added?.audio == stored.audio && added?.added?.count == 10, "\(String(describing: added))")
    let size1 = CopyCheck.Stamp(old)?.size, again = try await Metadata.update(old, [], addsChecksums: true)
    check("hash: not added twice", again.tags == with.tags && CopyCheck.Stamp(old)?.size == size1)
    func idLine(_ report: FileReport) -> FileReport.Line? { FileReport.sections(report, nil).first { $0.title == "General" }?.lines.first { $0.label == "Unique ID" } }
    // Apple's list with the cast
    let list = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>cast</key><array><dict><key>name</key><string>Ann &amp; Co</string></dict><dict><key>name</key><string>Ben</string></dict></array><key>studio</key><string>Harbor</string><key>year</key><integer>7</integer></dict></plist>"
    let entries = FileReport.appleList("itunmovi", list)?.map { "\($0.label)=\($0.value)" }
    check("list: entries of iTunMOVI", entries == ["iTunMOVI › Studio=Harbor", "iTunMOVI › Cast=Ann & Co, Ben", "iTunMOVI › Year=7"], "\(entries ?? [])")
    check("list: other tags stay text", FileReport.appleList("iTunMOVI", "<plist>") == nil && FileReport.appleList("comment", list) == nil)
    let line = FileReport.Line(label: "iTunMOVI › Cast", left: "Ben", right: nil, isDifferent: false)
    check("list: name of an entry", line.parent == "iTunMOVI" && line.name == "Cast" && idLine(report)?.parent == nil && idLine(report)?.name == "Unique ID")
    let ratings = ["us-tv|TV-MA|600|", "mpaa|PG-13|300|Violence", "de-movie|ab 12|300|", "Rated X", "a||1|"].map(FileReport.rating)
    check("rating: iTunEXTC as text", ratings == ["TV-MA (US TV)", "PG-13 (US movies): Violence", "ab 12 (DE movies)", "Rated X", "a||1|"], "\(ratings)")
    // From the Info view: only the ID and the checksums
    try fresh("")
    let bare = try await FileReport.read(old), bareInfo = try await MediaInfo.read(old)
    check("id: row without an ID", bare.canGetID && idLine(bare) != nil && idLine(bare)?.left == nil && !report.canGetID && idLine(report)?.left == stored.id)
    try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: old.path)
    await fails("id: write-protected file", containing: "write-protected") { try await ContentHash.add(to: old) }
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: old.path)
    try await ContentHash.add(to: old)
    let filled = try await FileReport.read(old), filledInfo = try await MediaInfo.read(old), sums2 = try await ContentHash.stored(in: old)?.check(old) ?? []
    let others = filledInfo.tags.filter { !ContentHash.tags.contains($0.key) } == bareInfo.tags.filter { !ContentHash.tags.contains($0.key) }
    check("id: calculated and filled in", idLine(filled)?.left == stored.id && !filled.canGetID && others && filledInfo.audio == bareInfo.audio && !sums2.isEmpty && sums2.allSatisfy(\.isSame))
    try fresh("v3 xxh3-128 converted video=damaged")
    let broken = try await FileReport.read(old)
    check("id: not for damaged checksums", !broken.canGetID && idLine(broken) != nil)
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

private func checkMatching() {
    let v = String(repeating: "0", count: 32), a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32), c = String(repeating: "c", count: 32), bad = String(repeating: "d", count: 32)
    func hash(_ audio: [(String, String)], video: String? = nil) -> ContentHash {
        var h = ContentHash(video: video ?? v, audio: audio.map(\.1))
        h.kinds = ["hvc1/9"] + audio.map(\.0)
        return h
    }
    let stored = hash([("alac/1", a), ("ac-3/2", b), ("ac-3/2", c)])
    /// Which stored checksum each track gets, and whether it fits
    func found(_ now: ContentHash, _ stored: ContentHash) -> [String] { stored.results(now).map { $0.map { String($0.hash.prefix(1)) + ($0.note.isSame ? "" : "!") } ?? "-" } }
    check("match: text with format and size", ContentHash(stored.text) == stored && stored.text == "v3 xxh3-128 converted video=hvc1/9/\(v) audio=alac/1/\(a),ac-3/2/\(b),ac-3/2/\(c)", stored.text)
    check("match: broken texts", [stored.text.replacingOccurrences(of: "alac/1/", with: ""), stored.text.replacingOccurrences(of: "v3", with: "v4"), stored.text + ",", String(stored.text.dropLast())].allSatisfy { ContentHash($0) == nil })
    let moved = hash([("ac-3/2", c), ("alac/1", a), ("ac-3/2", b)])
    check("match: moved tracks", found(moved, stored) == ["c", "a", "b"] && stored.isSame(moved) == true && stored.lines(moved).allSatisfy(\.isSame) && moved.id == stored.id)
    let removed = hash([("ac-3/2", b)])
    check("match: removed tracks", found(removed, stored) == ["b"] && stored.isSame(removed) == true && stored.lines(removed).last?.text == "2 audio tracks were removed by another program.")
    let added = hash([("mp4a/7", bad), ("alac/1", a), ("ac-3/2", b), ("ac-3/2", c)])
    check("match: added track", found(added, stored) == ["-", "a", "b", "c"] && stored.isSame(added) == true && stored.lines(added)[1].text.contains("added later"))
    let both = hash([("ac-3/2", b), ("alac/1", bad), ("ac-3/2", c)])
    check("match: moved and damaged", found(both, stored) == ["b", "a!", "c"] && stored.isSame(both) == false, "\(found(both, stored))")
    check("match: same format and size, one damaged", found(hash([("ac-3/2", bad), ("alac/1", a), ("ac-3/2", b)]), stored) == ["c!", "a", "b"])
    check("match: damaged picture", stored.isSame(hash([("alac/1", a), ("ac-3/2", b), ("ac-3/2", c)], video: bad)) == false)
    check("match: before reading", stored.places(["ac-3/2", "alac/1", "ac-3/2", "mp4a/7"], hashes: nil) == [1, 0, 2, nil], "\(stored.places(["ac-3/2", "alac/1", "ac-3/2", "mp4a/7"], hashes: nil))")
    let old = ContentHash(video: v, audio: [b, a])
    check("match: older checksums", old.places(["x", "y"], hashes: nil) == [0, 1] && old.places(["x"], hashes: nil) == [nil] && found(hash([("alac/1", a), ("ac-3/2", b)]), old) == ["a", "b"])
    // The ID of the first version was made without sorting
    let first = "\(SHA256.hash(data: Data("xxh3-128 video=\(v) audio=\(b),\(a)".utf8)).map { String(format: "%02x", $0) }.joined())"
    check("match: ID of the first version", ContentHash(tags: ["REMUSE_HASH": old.text, "remuse_id": first])?.isBroken == false && first != old.id)
    check("id: valid in another order, and from the first version", stored.idNote(stored.id, moved).isSame && old.idNote(first, old).isSame && !old.idNote(first, stored).isSame)
    check("id: tracks were removed or added", [removed, added].allSatisfy { !stored.idNote(stored.id, $0).isSame && stored.idNote(stored.id, $0).text.contains("added or removed") })
    check("id: damaged by itself", stored.idNote(String(repeating: "0", count: 64), stored).text.contains("itself is damaged") && !stored.idNote(stored.id, both).isSame)
    let broken = ContentHash(tags: ["REMUSE_HASH": stored.text.replacingOccurrences(of: a, with: bad), "REMUSE_ID": stored.id])
    check("match: damaged checksums are not damaged sound", broken?.isBroken == true && broken?.isSame(stored) == nil && broken?.lines(stored).contains { $0.text.contains("can't be checked") } == true && broken?.lines(stored).contains { $0.text.contains("is damaged, or") } == false)
}

/// Files that another program changed
private func checkMovedTracks(in folder: URL) async throws {
    let ffmpeg = try Tools.locate("ffmpeg"), first = folder.appendingPathComponent("two.mp4")
    _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=24:d=4", "-f", "lavfi", "-i", "anoisesrc=d=4:seed=1", "-f", "lavfi", "-i", "anoisesrc=d=4:seed=2",
        "-map", "0", "-map", "1", "-map", "2", "-c:v", "libx265", "-x265-params", "log-level=error", "-tag:v", "hvc1", "-c:a:0", "alac", "-c:a:1", "ac3", first.path])
    _ = try await Metadata.update(first, [], addsChecksums: true)
    guard let stored = await ContentHash.stored(in: first) else { throw RemuxError("No checksum stored") }
    check("moved: format and size", stored.kinds.map { String($0.prefix(5)) } == ["hvc1/", "alac/", "ac-3/"], "\(stored.kinds)")
    func copy(_ name: String, _ maps: [String]) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y", "-i", first.path] + maps.flatMap { ["-map", $0] } + ["-c", "copy", "-movflags", "use_metadata_tags", url.path])
        return url
    }
    for (name, maps, want) in [("swapped.mp4", ["0:v", "0:a:1", "0:a:0"], [1, 0]), ("removed.mp4", ["0:v", "0:a:1"], [1])] {
        let url = try await copy(name, maps), result = try await DamageCheck(nil).check(url, full: true)
        var report = try await FileReport.read(url)
        func shown() -> [FileReport.Line] { FileReport.sections(report, nil).filter { $0.title.hasPrefix("Audio") }.flatMap(\.lines).filter { $0.label == "Checksum (XXH3)" } }
        let before = shown().map(\.left)
        report.currentHash = try await stored.current(url)
        check("moved: \(name)", result == .contentSame && before == want.map { stored.audio[$0] } && shown().map(\.left) == before && shown().allSatisfy { $0.leftNote?.isSame == true }, "\(result) \(before)")
    }
    // One wrong character in the tag
    let url = folder.appendingPathComponent("tag.mp4")
    try FileManager.default.copyItem(at: first, to: url)
    var wrong = stored
    wrong.video = String(stored.video.reversed())
    _ = try MP4Index.replace(in: url) { index, _ in (Data(), try Metadata.apply([wrong.changes[0]], to: index)) }
    let result = try await DamageCheck(nil).check(url, full: true), info = try await MediaInfo.read(url)
    check("moved: damaged tag is no damaged picture", result == .new && ContentHash.isComplete(in: info) && ContentHash.completion(of: info).isEmpty, "\(result)")
    let report = try await FileReport.read(url)
    check("moved: damaged tag is shown", report.general.contains { $0.label == "Checksums" && $0.value.hasSuffix("but damaged") })
}

/// Updates don't make a file bigger each time
private func checkUnusedSpace(_ output: URL, in folder: URL) async throws {
    let fm = FileManager.default, mp4 = folder.appendingPathComponent("space.mp4")
    try fm.copyItem(at: output, to: mp4)
    func size(_ url: URL) -> Int64 { CopyCheck.Stamp(url)?.size ?? 0 }
    func types(_ url: URL) throws -> [String] { let d = try Data(contentsOf: url); return MP4Index.boxes(d, 0..<d.count).map(\.type) }
    let index = Int64(try MP4Index.read(FileHandle(forReadingFrom: mp4)).0.count), hash = await ContentHash.stored(in: mp4)
    var sizes = [size(mp4)]
    for n in 1...9 {
        let info = try await Metadata.update(mp4, [.init(key: "genre", value: "Genre \(n)"), .init(key: "description", value: String(repeating: "Text ", count: n * 20))])
        guard info.tags["genre"] == "Genre \(n)" else { throw RemuxError("Update \(n) failed") }
        sizes.append(size(mp4))
    }
    let fits = try await hash?.check(mp4).allSatisfy(\.isSame), plays = try await AVURLAsset(url: mp4).load(.isPlayable), found = try types(mp4)
    check("space: updates don't add up", sizes.last! <= sizes[0] + index + 2 * Int64(MP4Index.spare) && Set(sizes.suffix(4)).count == 1, "\(sizes) index \(index)")
    check("space: file is still right", fits == true && plays && found.count { $0 == "moov" } == 1, "\(found)")

    // As older versions left it: an index is added each time
    func grow(_ url: URL, _ times: Int) throws { for n in 1...times { _ = try MP4Index.replace(in: url) { index, _ in (Data(), try Metadata.apply([.init(key: "genre", value: "Old \(n)")], to: index)) } } }
    let old = folder.appendingPathComponent("space2.mp4")
    try fm.copyItem(at: output, to: old)
    try grow(old, 4)
    let big = size(old), before = try await MediaInfo.read(old)
    try MP4Index.tidy(old)
    let after = try await MediaInfo.read(old), oldFits = try await hash?.check(old).allSatisfy(\.isSame)
    check("space: old indexes are removed", size(old) < big - index * 2 && after.tags == before.tags && after.audio == before.audio && oldFits == true, "\(big) \(size(old)) \(index)")
    let small = size(old)
    try MP4Index.tidy(old)
    check("space: nothing more to do", size(old) == small)

    // Switched off after each step: the file has to work, and the next update as well
    for n in 0...4 {
        let url = folder.appendingPathComponent("space-\(n).mp4")
        try fm.copyItem(at: output, to: url)
        // The place at the start is too small, so the one at the end is used
        _ = try await Metadata.update(url, [.init(key: "synopsis", value: String(repeating: "Long text ", count: 3000))])
        try grow(url, 3)
        let want = try await MediaInfo.read(url), indexes = n == 4 ? 2 : 1
        try MP4Index.tidy(url, stopAfter: n)
        let left = try types(url).count { $0 == "moov" }
        let now = try await MediaInfo.read(url), fits = try await hash?.check(url).allSatisfy(\.isSame), plays = try await AVURLAsset(url: url).load(.isPlayable)
        let next = try await Metadata.update(url, [.init(key: "genre", value: "Next")]), nextFits = try await hash?.check(url).allSatisfy(\.isSame)
        let after = try types(url).count { $0 == "moov" }
        check("space: stopped after step \(n)", left == indexes && after == 1 && now.tags == want.tags && now.audio == want.audio && fits == true && plays && next.tags["genre"] == "Next" && nextFits == true)
    }
}
