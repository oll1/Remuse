import Foundation
@testable import RemuxCore

/// Finding the origin and a backup, replacing damaged files, and copying details for a whole folder
func checkRepair(in folder: URL) async throws {
    let fm = FileManager.default, ffmpeg = try Tools.locate("ffmpeg")
    func subfolder(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    let films = try subfolder("films"), backups = try subfolder("backups"), name = "Fog (2020)"
    let mkv = films.appendingPathComponent("Fog.2020.Remux.mkv"), other = films.appendingPathComponent("Other (2020).mkv")
    @Sendable func make(_ url: URL, _ source: String) async throws {
        let subtitle = folder.appendingPathComponent("s.srt")
        _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y", "-f", "lavfi", "-i", "\(source)=s=640x360:r=24,trim=duration=4", "-f", "lavfi", "-i", "anoisesrc=d=4:seed=1", "-f", "lavfi", "-i", "anoisesrc=d=4:seed=2", "-i", subtitle.path,
            "-map", "0", "-map", "1", "-map", "2", "-map", "3", "-map", "3", "-c:v", "libx265", "-x265-params", "log-level=error", "-c:a:0", "flac", "-c:a:1", "ac3", "-c:s", "srt", "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=ger",
            "-metadata:s:s:0", "language=eng", "-metadata:s:s:1", "language=eng", "-metadata:s:s:1", "title=Signs & Songs", url.path])
    }
    let subtitle = folder.appendingPathComponent("s.srt")
    try "1\n00:00:01,000 --> 00:00:02,000\nHello\n".write(to: subtitle, atomically: true, encoding: .utf8)
    async let a: Void = make(mkv, "testsrc2"), b: Void = make(other, "testsrc")
    _ = try await (a, b)

    // The ID that every MKV has
    let id = MKVTags.uniqueID(mkv), info = try await MediaInfo.read(mkv)
    check("origin: ID of an MKV", id?.count == 32 && MKVTags.uniqueID(other) != id && MKVTags.uniqueID(folder) == nil, id ?? "nil")
    var s = JobSettings.suggested(for: info)
    (s.title, s.year, s.genre, s.description, s.extraAudio, s.subtitles, s.audioFormat, s.date) = ("Fog", "2020", "Drama", "Long text", [1], [1], .eac3, "2020")
    let mp4 = try await Converter(info: info, settings: s, outputFolder: films, replaceExisting: false) { _ in }.run().file
    let made = try await MediaInfo.read(mp4), hash = await ContentHash.stored(in: mp4)
    check("origin: stored in the MP4 without checksums in the MKV", id != nil && ContentHash.sourceID(made.tags) == id)
    let left = try await FileReport.read(mkv), right = try await FileReport.read(mp4), wrong = try await FileReport.read(other)
    func note(_ a: FileReport, _ b: FileReport) -> String? { FileReport.sections(a, b).flatMap(\.lines).first { $0.label == "Source Unique ID" }?.rightNote?.text }
    check("origin: shown in the report", note(left, right) == "Made from the file on the left" && note(wrong, right) == "Not made from the file on the left")
    func ids(_ file: FileReport) -> [String] { FileReport.sections(file, nil).flatMap(\.lines).filter { $0.label.contains("ID") && $0.label.contains("nique") }.map { "\($0.label) \($0.left ?? "")" } }
    check("origin: one ID for the MKV, two for the MP4", ids(left) == ["Unique ID \(id ?? "")"] && ids(right) == ["Unique ID \(hash?.id ?? "")", "Source Unique ID \(id ?? "")"], "\(ids(left)) \(ids(right))")
    let found = try await Repair.original(of: mp4, among: [other, mp4, mkv]), none = try await Repair.original(of: mp4, among: [other])
    check("repair: MKV found by its ID", found?.url == mkv && found?.isSure == true && none == nil)
    let same = Repair.settings(of: made, for: info)
    check("repair: same settings as before", same.settings == s && same.isComplete, "\(same)")
    let otherInfo = try await MediaInfo.read(other)
    check("repair: a missing track is noticed", !Repair.settings(of: made, for: MediaInfo(url: other, duration: 4, videoCodec: "hevc", width: 640, height: 360, isHDR: false, frameRate: 24, title: "", tags: [:], audio: [otherInfo.audio[0]], subtitles: [])).isComplete)

    // From a backup
    let backup = backups.appendingPathComponent("copy.mp4"), stranger = backups.appendingPathComponent(mp4.lastPathComponent)
    try fm.copyItem(at: mp4, to: backup)
    var t = s
    t.genre = "Other"
    _ = try await Converter(info: otherInfo, settings: t, outputFolder: backups, replaceExisting: false) { _ in }.run()
    func damage(_ url: URL, _ place: Double = 0.5) throws {
        let handle = try FileHandle(forUpdating: url), at = UInt64(Double(try handle.seekToEnd()) * place)
        defer { try? handle.close() }
        try handle.seek(toOffset: at)
        let byte = try handle.read(upToCount: 1)![0]
        try handle.seek(toOffset: at)
        try handle.write(contentsOf: Data([byte ^ 1]))
    }
    func files(_ folder: URL) throws -> [String] { try fm.contentsOfDirectory(atPath: folder.path).sorted() }
    let before = try files(films)
    try damage(mp4)
    let bad = try Data(contentsOf: mp4)
    check("repair: damage is found", try await DamageCheck(nil).check(mp4, full: true) == .contentDamaged)
    check("repair: backup found by its ID, not by its name", try await Repair.backup(of: mp4, among: [stranger, mp4, backup]) == backup)
    await fails("repair: another film is no backup", containing: "not a copy") { _ = try await Repair.restore(mp4, from: stranger) { _ in } }
    try damage(backup, 0.4)
    await fails("repair: damaged backup is refused", containing: "damaged as well") { _ = try await Repair.restore(mp4, from: backup) { _ in } }
    check("repair: nothing changed after an error", try Data(contentsOf: mp4) == bad && files(films) == before)
    try damage(backup, 0.4)
    let old = try await Repair.restore(mp4, from: backup) { _ in }
    check("repair: restored from the backup", try Data(contentsOf: mp4) == Data(contentsOf: backup) && old.isRemoved && files(films) == before, "\(old)")
    check("repair: fine afterwards", try await DamageCheck(nil).check(mp4, full: true) == .contentSame)

    // Converted again, under a name that the settings would not give
    let renamed = films.appendingPathComponent("My Fog.mp4")
    try fm.moveItem(at: mp4, to: renamed)
    try damage(renamed)
    func again(_ source: MediaInfo) async throws -> ConversionResult {
        var converter = Converter(info: source, settings: s, outputFolder: films, replaceExisting: false, removesOriginal: true) { _ in }
        converter.pretendedSpeed = 50
        converter.replaces = renamed
        return try await converter.run()
    }
    let badAgain = try Data(contentsOf: renamed), healthy = try Data(contentsOf: mkv), list = try files(films)
    await fails("repair: another picture does not replace it", containing: "another version") { _ = try await again(otherInfo) }
    try await MKVTags.addChecksumsIfPossible(mkv)
    let withSums = try await MediaInfo.read(mkv)
    if ContentHash.isStored(in: withSums) {
        try damage(mkv)
        await fails("repair: damaged MKV is not converted", containing: "damaged as well") { _ = try await again(withSums) }
        try damage(mkv)
    }
    check("repair: the damaged MP4 is still there", try Data(contentsOf: renamed) == badAgain && files(films) == list)
    let result = try await again(withSums), now = await ContentHash.stored(in: renamed)
    check("repair: converted again in its place", try result.file == renamed && result.replaced?.isRemoved == true && result.original == .kept && result.copyCheck == nil && files(films) == list, "\(result)")
    check("repair: picture and sound as at first", now?.id == hash?.id && hash != nil && healthy.count > 0)
    let after = try await MediaInfo.read(renamed)
    check("repair: details as at first", Metadata.settings(of: after).genre == "Drama" && after.audio.map(\.codec) == made.audio.map(\.codec) && after.subtitles == made.subtitles)

    var short = s
    short.testSeconds = 1
    var test = Converter(info: withSums, settings: short, outputFolder: films, replaceExisting: true) { _ in }
    test.replaces = renamed
    let shortTest = test
    await fails("repair: a test does not replace a whole file", containing: "can't replace") { _ = try await shortTest.run() }

    // Details of a whole folder
    try fm.moveItem(at: renamed, to: mp4)
    func rows() async -> [Library.Row] {
        var all: [Library.File] = []
        for url in [mkv, mp4, other] { all.append(await Library.File.read(url)) }
        return Library.rows(all)
    }
    let copies = Library.detailsToCopy(await rows())
    check("folder: what will be copied", copies.count == 1 && copies[0].mkv == mkv && copies[0].mp4 == mp4 && copies[0].warning == nil && !copies[0].needsOrigin && Set(copies[0].changes) == ["Title", "Date", "Genre", "Description"], "\(copies)")
    _ = try await Metadata.update(mp4, [.init(key: ContentHash.sourceTag, value: "")])
    let unlinked = Library.detailsToCopy(await rows())
    check("folder: MP4 without its origin", unlinked.first?.needsOrigin == true && unlinked.first?.warning == nil, "\(unlinked)")
    guard await ToolStatus.mkvToolNix().works else { return print("  MKVToolNix is missing, so copying to MKVs is not checked") }
    try await unlinked[0].run(linksOrigin: true, addsChecksums: true)
    let rest = Library.detailsToCopy(await rows())
    check("origin: ID stays when details are added", MKVTags.uniqueID(mkv) == id && rest.isEmpty, "\(rest)")
    check("origin: found again", try await Repair.original(of: mp4, among: [other, mkv])?.isSure == true)
    if let merge = MKVTags.locate("mkvmerge") {
        let json = try await ProcessRunner.output(merge, ["-J", mkv.path])
        check("origin: the ID that MKVToolNix shows", json.contains("\"segment_uid\": \"\(id ?? "-")\""))
    }
    try await checkNewChecksums(in: subfolder("checksums"), film: other)
    print("  \(name) done")
}

/// Checksums that MKVs get while they are converted, or together with the details
private func checkNewChecksums(in folder: URL, film: URL) async throws {
    let fm = FileManager.default
    var s = JobSettings()
    (s.title, s.year, s.genre, s.audioTrack, s.audioFormat) = ("Rain", "2020", "Drama", 0, .alac)
    func prepare(_ name: String) throws -> URL {
        let place = folder.appendingPathComponent(name)
        try fm.createDirectory(at: place, withIntermediateDirectories: true)
        let mkv = place.appendingPathComponent("Rain (2020).mkv")
        try fm.copyItem(at: film, to: mkv)
        return mkv
    }
    func convert(_ mkv: URL, adds: Bool = true, speed: Double? = nil, removes: Bool = false, seconds: Int = 0, info: MediaInfo? = nil, report: @escaping @Sendable (ConversionProgress) -> Void = { _ in }) async throws -> ConversionResult {
        var known = info
        if known == nil { known = try await MediaInfo.read(mkv) }
        var settings = s
        settings.testSeconds = seconds
        var converter = Converter(info: known!, settings: settings, outputFolder: mkv.deletingLastPathComponent(), replaceExisting: true, removesOriginal: removes, report: report)
        (converter.pretendedSpeed, converter.addsChecksums) = (speed, adds)
        return try await converter.run()
    }
    func source(_ mp4: URL) async -> String? { ContentHash.sourceID(await ContentHash.tags(in: mp4)) }
    let builtIn = MKVTags.uniqueID(film), original = try Data(contentsOf: film), hash = try ContentHash.read(film).hash

    for (name, speed) in [("same drive", nil), ("slow drive", 20)] as [(String, Double?)] {
        let mkv = try prepare(name), info = try await MediaInfo.read(mkv)
        let first = try await convert(mkv, speed: speed, info: info), stored = await ContentHash.stored(in: mkv), id = await source(first.file)
        check("new checksums: in MKV and MP4, \(name)", stored?.id == hash.id && stored?.added != nil && id == hash.id && first.checksumsProblem == nil, "\(first)")
        let now = try ContentHash.read(mkv).hash
        check("new checksums: picture and sound are the same, \(name)", now == hash && MKVTags.uniqueID(mkv) == builtIn)
        // With what was known about the MKV before it had checksums
        let bytes = try Data(contentsOf: mkv), second = try await convert(mkv, speed: speed, info: info), again = await source(second.file)
        check("new checksums: only once, \(name)", try Data(contentsOf: mkv) == bytes && again == hash.id && second.checksumsProblem == nil, "\(second)")
    }

    let off = try prepare("off"), plain = try await convert(off, adds: false), plainID = await source(plain.file)
    check("new checksums: switched off", try Data(contentsOf: off) == original && plainID == builtIn && plain.checksumsProblem == nil)
    let short = try prepare("test")
    _ = try await convert(short, seconds: 1)
    check("new checksums: not for a test", try Data(contentsOf: short) == original)

    let locked = try prepare("locked")
    try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: locked.path)
    let kept = try await convert(locked), keptID = await source(kept.file)
    check("new checksums: write-protected MKV", try Data(contentsOf: locked) == original && keptID == builtIn && kept.checksumsProblem?.contains("write-protected") == true, "\(kept)")

    let changed = try prepare("changed"), old = try await MediaInfo.read(changed)
    let touched = try await convert(changed, info: old) { if $0.step == "Writing MP4" { try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: changed.path) } }
    let changedID = await source(touched.file)
    check("new checksums: MKV changed while converting", try Data(contentsOf: changed) == original && changedID == builtIn && touched.checksumsProblem?.contains("changed") == true, "\(touched)")

    let removed = try prepare("removed"), gone = try await convert(removed, removes: true), goneID = await source(gone.file)
    check("new checksums: original is removed as before", gone.original.isRemoved && !fm.fileExists(atPath: removed.path) && goneID == builtIn, "\(gone)")

    // Pairs that exist already
    func rows() async -> [Library.Row] { Library.rows([await Library.File.read(off), await Library.File.read(plain.file)]) }
    let list = Library.detailsToCopy(await rows())
    check("folder: MKV without checksums", list.count == 1 && list[0].needsChecksums && !list[0].needsOrigin && list[0].warning == nil && list[0].bytes == original.count, "\(list)")
    try await list[0].run(linksOrigin: true, addsChecksums: false)
    check("folder: details without checksums", try ContentHash.isStored(in: await MediaInfo.read(off)) == false)
    let left = Library.detailsToCopy(await rows()), beforeID = await source(plain.file)
    check("folder: only the checksums are left", left.count == 1 && left[0].changes.isEmpty && left[0].isUseful(linksOrigin: false, addsChecksums: true) && !left[0].isUseful(linksOrigin: true, addsChecksums: false) && beforeID == builtIn, "\(left)")
    // First without the link, so that it is brought up to date later
    try await left[0].run(linksOrigin: false, addsChecksums: true)
    let linked = Library.detailsToCopy(await rows()), sums = await ContentHash.stored(in: off), sameID = await source(plain.file)
    check("folder: checksums added", sums?.id == hash.id && sameID == builtIn && linked.count == 1 && linked[0].needsOrigin && !linked[0].needsChecksums, "\(linked)")
    try await linked[0].run(linksOrigin: true, addsChecksums: true)
    let newID = await source(plain.file), rest = Library.detailsToCopy(await rows())
    check("folder: MP4 gets the new ID of its MKV", newID == hash.id && rest.isEmpty, "\(rest)")

    try fm.removeItem(at: plain.file)
    try fm.copyItem(at: kept.file, to: plain.file)
    try fm.removeItem(at: off)
    try fm.copyItem(at: film, to: off)
    try await Library.detailsToCopy(await rows())[0].run(linksOrigin: true, addsChecksums: true)
    let both = await source(plain.file), nothing = Library.detailsToCopy(await rows())
    check("folder: everything at once", both == hash.id && nothing.isEmpty, "\(nothing)")
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path)
}

private extension MKVTags {
    static func addChecksumsIfPossible(_ url: URL) async throws { if locate("mkvpropedit") != nil { try await addChecksums(url) } }
}

/// The same scene in a version with another start, size, format and black bars
func checkScenes(in folder: URL) async throws {
    let ffmpeg = try Tools.locate("ffmpeg")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let film = folder.appendingPathComponent("film.mkv"), web = folder.appendingPathComponent("web.mp4"), silent = folder.appendingPathComponent("silent.mkv"), still = folder.appendingPathComponent("still.mkv")
    let picture = "mandelbrot=s=640x256:r=24000/1001:maxiter=300,trim=duration=50", sound = "anoisesrc=d=50:seed=7:a=0.3"
    @Sendable func run(_ a: [String]) async throws { _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y"] + a) }
    try await run(["-f", "lavfi", "-i", picture, "-f", "lavfi", "-i", sound, "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "flac", film.path])
    async let a: Void = run(["-f", "lavfi", "-i", "testsrc2=s=320x180:r=24000/1001:d=12.012", "-f", "lavfi", "-i", "sine=d=12.012", "-i", film.path, "-filter_complex",
        "[2:v]scale=320:128,pad=320:180:0:26,setsar=1,format=yuv420p[v];[0:v]setsar=1,format=yuv420p[i];[2:a]aformat=sample_rates=48000:channel_layouts=mono[s];[1:a]aformat=sample_rates=48000:channel_layouts=mono[t];[i][t][v][s]concat=n=2:v=1:a=1[x][y]",
        "-map", "[x]", "-map", "[y]", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "30", "-c:a", "aac", web.path])
    async let b: Void = run(["-i", film.path, "-an", "-c", "copy", silent.path])
    async let c: Void = run(["-f", "lavfi", "-i", "color=c=gray:s=320x180:r=24:d=20", "-c:v", "libx264", "-preset", "ultrafast", still.path])
    _ = try await (a, b, c)
    let left = try await FileReport.read(film), right = try await FileReport.read(web), mute = try await FileReport.read(silent), gray = try await FileReport.read(still)
    // The times are just before a frame, so that only one shift is right
    let frame = 1001.0 / 24000
    func finds(_ name: String, _ shift: Double?, _ wanted: Double?) {
        let ok = if let shift, let wanted { shift <= wanted + 0.001 && shift > wanted - frame } else { shift == nil && wanted == nil }
        check("scene: \(name)", ok, "\(shift ?? .nan)")
    }
    finds("later in the other version", try await SceneMatch.find(left, at: 20.019, in: right), 12.012)
    finds("the other way around", try await SceneMatch.find(right, at: 35.284, in: left), -12.012)
    finds("without sound", try await SceneMatch.find(mute, at: 20.019, in: right), 12.012)
    finds("same file", try await SceneMatch.find(left, at: 0, in: left), 0)
    finds("not there", try await SceneMatch.find(right, at: 2, in: left), nil)
    await fails("scene: nothing moves", containing: "too little movement") { _ = try await SceneMatch.find(gray, at: 5, in: left) }
    // The view shows the same frame then
    let shift = try await SceneMatch.find(left, at: 20, in: mute) ?? 9
    let one = try await Still.read(left, at: 20), two = try await Still.read(mute, at: 20 + shift)
    check("scene: exactly the same frame", one.checksum == two.checksum, "\(shift)")
}
