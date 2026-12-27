import Foundation
@testable import RemuxCore

/// Title, description, cover and so on in MKVs
func checkMKVDetails(in folder: URL) async throws {
    let fm = FileManager.default, ffmpeg = try Tools.locate("ffmpeg")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)

    // Names
    let raw = ["title": "Fog", "COLLECTION/TITLE": "Show (2011)", "SEASON/PART_NUMBER": "8", "track": "4", "SUMMARY": String(repeating: "word ", count: 80), "MY_TAG": "x"]
    let names = MKVDetails.translated(raw, flag: 3)
    check("details: names of MP4s", names["show"] == "Show (2011)" && names["episode_id"] == "S08E04" && names["media_type"] == "10" && names["hd_video"] == "3" && names["my_tag"] == "x" && names["description"]!.hasSuffix("…") && names["description"]!.utf8.count <= 255 && names["track"] == nil, "\(names)")
    check("details: nothing is made up", MKVDetails.translated(["title": "Fog", "track": "4"], flag: 3) == ["title": "Fog", "track": "4"])

    guard await ToolStatus.mkvToolNix().works, let extract = MKVTags.locate("mkvextract") else { return print("  MKVToolNix is missing, so the details of MKVs are not checked") }
    func picture(_ name: String, _ color: String) async throws -> Poster {
        let url = folder.appendingPathComponent(name)
        _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y", "-f", "lavfi", "-i", "color=c=\(color):s=200x300", "-frames:v", "1", "-update", "1", url.path])
        return Poster(try Data(contentsOf: url))!
    }
    let jpg = try await picture("a.jpg", "red"), png = try await picture("b.png", "blue")
    let mkv = folder.appendingPathComponent("Show (2011) - S08E04.mkv")
    _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=24:d=3", "-f", "lavfi", "-i", "anoisesrc=d=3:seed=1", "-c:v", "libx265", "-x265-params", "log-level=error", "-c:a", "flac",
        "-metadata:s:a:0", "language=eng", "-metadata", "title=Disc 3", "-metadata", "MY_TAG=ä & <b>", "-metadata", "GENRE=Old", "-metadata", "DATE=1999", mkv.path])
    try await MKVTags.addChecksums(mkv)
    let before = try await MediaInfo.read(mkv), hash = try ContentHash.read(mkv).hash
    func tags(_ url: URL) async throws -> String {
        let file = folder.appendingPathComponent("tags.xml")
        try? fm.removeItem(at: file)
        _ = try await ProcessRunner.output(extract, [url.path, "tags", file.path])
        return String(decoding: try Data(contentsOf: file), as: UTF8.self)
    }

    var s = JobSettings.suggested(for: before)
    check("details: other tags of an MKV don't replace its name", Metadata.known(before).settings.episodeTitle == "" && s.series == "Show (2011)" && s.episode == 4)
    (s.episodeTitle, s.genre, s.date, s.network) = ("Fog & \"Signal\"", "Drama", "2019-05-05", "HBO")
    s.description = "Line one ü <x>\nline two. " + String(repeating: "More of the story. ", count: 30).trimmingCharacters(in: .whitespaces)
    try await MKVDetails.write(s, poster: jpg, to: mkv)
    var now = try await MediaInfo.read(mkv)
    let known = Metadata.known(now)
    check("details: read back", known.hasDetails && known.settings == s, "\(known.settings)")
    let written = try await Poster.inside(mkv), slowly = try await Poster.inside(mkv, nil), kept = try ContentHash.read(mkv)
    check("details: cover is the same picture", written == jpg && slowly == jpg && now.hasCover)
    check("details: everything else is kept", now.tags["MY_TAG"] == "ä & <b>" && ContentHash.storedID(now.tags) == hash.id && kept.hash == hash && kept.isComplete && now.audio == before.audio && now.videoCodec == before.videoCodec)
    let xml = try await tags(mkv)
    check("details: old values are replaced", !xml.contains("Old") && !xml.contains("1999") && xml.ranges(of: "GENRE").count == 1, xml)
    try await checkMKVReader(mkv, "file with details and cover")

    // The MP4 made from it, and its details back in another copy of the MKV
    let mp4 = try await Converter(info: now, settings: known.settings, outputFolder: folder, replaceExisting: true, poster: written) { _ in }.run().file
    let made = try await MediaInfo.read(mp4), inside = try await Poster.inside(mp4)
    check("details: same in the MP4", Metadata.settings(of: made).description == s.description && inside == jpg && made.audio.count == 1 && made.videoCodec == "hevc" && made.tags["show"] == s.series)
    let left = try await FileReport.read(mkv), right = try await FileReport.read(mp4)
    check("details: report shows no difference", left.tags.filter { $0.label != "my_tag" } == right.tags.filter { $0.label.first?.isUppercase == true && $0.label != "Comment" } && left.hasDetails, "\(left.tags) \(right.tags)")
    _ = try await Metadata.update(mp4, [.init(key: "title", value: "My title"), .init(key: "genre", value: "Fantasy")], poster: png)
    try await MKVDetails.copy(from: mp4, to: mkv)
    now = try await MediaInfo.read(mkv)
    let copied = try await Poster.inside(mkv), covers = try await Poster.names(in: mkv)
    check("details: corrections of the MP4 are copied", now.title == "My title" && Metadata.known(now).settings.genre == "Fantasy" && Metadata.known(now).settings.description == s.description)
    check("details: the cover is replaced, not doubled", copied == png && covers == ["cover.png"], "\(covers)")
    let same = try await tags(mkv)
    try await MKVDetails.copy(from: mp4, to: mkv)
    let twice = try await tags(mkv)
    check("details: a second time changes nothing", twice == same && ContentHash.storedID(now.tags) == hash.id && same.ranges(of: "SUMMARY").count == 1, twice)

    // Renamed because it was another episode
    let renamed = folder.appendingPathComponent("Show (2011) - S08E05.mkv")
    try fm.copyItem(at: mkv, to: renamed)
    let other = Metadata.known(try await MediaInfo.read(renamed))
    check("details: not used for another episode", !other.hasDetails && other.settings.episode == 5 && other.settings.description.isEmpty)
    // Nothing useful in the name
    let nameless = folder.appendingPathComponent("B1_t00.mkv")
    try fm.moveItem(at: renamed, to: nameless)
    let found = Metadata.known(try await MediaInfo.read(nameless)).settings
    check("details: known without a name", found.kind == .tvShow && found.name == "Show (2011) - S08E04 - My title", found.name)

    // From series to film
    var film = JobSettings()
    (film.title, film.year, film.genre) = ("Fog", "2020", "Horror")
    try await MKVDetails.write(film, to: nameless)
    let movie = try await MediaInfo.read(nameless), about = Metadata.known(movie).settings
    check("details: film instead of an episode", about.kind == .movie && about.name == "Fog (2020)" && about.genre == "Horror" && movie.title == "Fog (2020)" && movie.hasCover && movie.tags["MY_TAG"] != nil, "\(movie.tags)")
    let another = folder.appendingPathComponent("Rain (1998).mkv")
    try fm.moveItem(at: nameless, to: another)
    check("details: not used for another film", !Metadata.known(try await MediaInfo.read(another)).hasDetails)

    let empty = folder.appendingPathComponent("empty.mp4")
    _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y", "-i", mkv.path, "-map", "0:v:0", "-map", "0:a", "-c:v", "copy", "-c:a", "aac", "-map_metadata", "-1", empty.path])
    await fails("details: MP4 without details", containing: "no details") { try await MKVDetails.copy(from: empty, to: another) }
    await fails("details: only for MKVs", containing: "not an MKV") { try await MKVDetails.write(film, to: empty) }
    try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: another.path)
    await fails("details: write-protected", containing: "write-protected") { try await MKVDetails.write(film, to: another) }
}
