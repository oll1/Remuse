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

    // Like an app opened in Finder, which has no language settings
    let locale = ["LANG", "LC_ALL", "LC_CTYPE"].map { ($0, ProcessInfo.processInfo.environment[$0]) }
    for (name, _) in locale { unsetenv(name) }
    let accents = folder.appendingPathComponent("Accents.mkv"), accentsInName = folder.appendingPathComponent("Café – Ü.mkv")
    for file in [accents, accentsInName] {
        _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y", "-i", mkv.path, "-map", "0", "-c", "copy", "-metadata:s:a:0", "title=Français 5.1", file.path])
        var film = JobSettings()
        (film.kind, film.title, film.year, film.description) = (.movie, "Amélie – Ü", "2001", "Où est-elle ?")
        do {
            try await MKVDetails.write(film, poster: jpg, to: file)
            let info = try await MediaInfo.read(file), cover = try await Poster.inside(file)
            check("details: accents without language settings", info.title == "Amélie – Ü (2001)" && info.tags["SUMMARY"] == film.description && info.audio[0].title == "Français 5.1" && cover == jpg, "\(info.title) \(info.tags)")
        } catch { check("details: accents without language settings", false, "\(file.lastPathComponent): \(error.localizedDescription)") }
    }
    for (name, value) in locale { if let value { setenv(name, value, 1) } }

    var s = JobSettings.suggested(for: before)
    check("details: other tags of an MKV don't replace its name", Metadata.known(before).settings.episodeTitle == "" && s.series == "Show (2011)" && s.episode == 4)
    (s.episodeTitle, s.genre, s.date, s.network) = ("Fog & \"Signal\"", "Drama", "2019-05-05", "HBO")
    s.tmdbID = 1399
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
    let start = try Data(contentsOf: mp4).prefix(200)
    check("tmdb: ID goes from the MKV into the MP4", Metadata.known(made).settings.tmdbID == 1399 && made.tags["TMDB_ID"] == "tv/1399" && xml.contains("<Name>TMDB</Name>") && now.tags["TMDB"] == "tv/1399" && start.range(of: Data("moov".utf8)) != nil, "\(made.tags)")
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

/// The ID on TMDB, and what is missing or different in a file
func checkReload(in folder: URL) async throws {
    let fm = FileManager.default, ffmpeg = try Tools.locate("ffmpeg")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)

    var id = JobSettings()
    id.useTMDB(" movie/8 ")
    let movie = id.tmdbID
    id.kind = .tvShow
    check("tmdb: only for the same kind", movie == 8 && id.tmdbID == nil && !id.tags.contains { $0.hasPrefix("TMDB") })
    id.tmdbID = 7
    check("tmdb: chosen by hand", id.tmdb == "tv/7" && id.tags.contains("TMDB_ID=tv/7"))
    let wrong = ["7", "movie/7", "tv/", "tv/0", "tv/-7", "tv/7/season", "tv/x"].filter { id.useTMDB($0); return !id.tmdb.isEmpty }
    check("tmdb: other texts are ignored", wrong.isEmpty, "\(wrong)")
    check("tmdb: page", JobSettings.tmdbPage("tv/7")?.absoluteString == "https://www.themoviedb.org/tv/7" && JobSettings.tmdbPage("tv/7?x") == nil && JobSettings.tmdbPage("person/7") == nil)

    // An MP4 of another program, without the flag
    let mp4 = folder.appendingPathComponent("Show (2015) - S01E01.mp4")
    _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=3840x2160:r=24:d=1", "-f", "lavfi", "-i", "anoisesrc=d=1:seed=1", "-c:v", "libx265", "-preset", "ultrafast", "-x265-params", "log-level=error", "-tag:v", "hvc1", "-c:a", "aac",
        "-metadata", "genre=Old", "-metadata", "show=Show (2015)", "-metadata", "synopsis=It begins.", "-metadata", "date=2015-01-07T08:00:00Z", mp4.path])
    try await ContentHash.add(to: mp4)
    var info = try await MediaInfo.read(mp4), s = Metadata.known(info).settings
    let hash = ContentHash.storedID(info.tags)
    (s.episodeTitle, s.genre, s.description, s.date, s.tmdbID) = ("Pilot", "Drama", "It begins.", "2015-01-07", 7)
    var rows = DetailsReload.rows(for: info, s)
    check("reload: missing details", Set(rows.filter(\.isMissing).map(\.label)) == ["Title", "Season", "Episode", "Episode number", "Type", "TMDB ID", "HD/4K flag"] && rows.first { $0.label == "HD/4K flag" }?.new == "4K", "\(rows.map(\.label))")
    check("reload: different details", rows.filter { !$0.isMissing }.map(\.label) == ["Genre"] && rows.first { $0.label == "Genre" }?.old == "Old")
    try await DetailsReload.write(rows.filter(\.isMissing), to: mp4)
    info = try await MediaInfo.read(mp4)
    rows = DetailsReload.rows(for: info, s)
    let fine = try await ContentHash.stored(in: mp4)?.check(mp4).allSatisfy(\.isSame)
    check("reload: only the chosen ones are written", rows.map(\.label) == ["Genre"] && info.tags["genre"] == "Old" && info.tags["hd_video"] == "3" && Metadata.known(info).settings.tmdbID == 7, "\(info.tags)")
    check("reload: checksums stay right", hash != nil && ContentHash.storedID(info.tags) == hash && fine == true)
    let report = try await FileReport.read(mp4)
    check("reload: ID in the report", report.tags.contains { $0.label == FileReport.tmdbLabel && $0.value == "tv/7" } && !report.tags.contains { $0.label == "tmdb_id" })
    s.genre = ""
    check("reload: nothing is removed", DetailsReload.rows(for: info, s).isEmpty)

    // Another series chosen by hand
    let base = Metadata.settings(of: info)
    s = base
    s.tmdbID = 9
    check("tmdb: replaced by another choice", Metadata.changes(for: info, settings: s, base: base) == [.init(key: "TMDB_ID", value: "tv/9")])
    s.tmdbID = nil
    check("tmdb: removed with another name", Metadata.changes(for: info, settings: s, base: base) == [.init(key: "TMDB_ID", value: "")])
    let renamed = folder.appendingPathComponent("Show (2016) - S01E01.mp4")
    try fm.copyItem(at: mp4, to: renamed)
    let other = Metadata.known(try await MediaInfo.read(renamed)).settings
    check("tmdb: not used after the year was corrected", other.series == "Show (2016)" && other.tmdb.isEmpty)

    // It was a movie after all
    var film = JobSettings()
    (film.title, film.year, film.tmdbID) = ("Fog", "2015", 8)
    try await DetailsReload.write(DetailsReload.rows(for: info, film), to: mp4)
    info = try await MediaInfo.read(mp4)
    let now = Metadata.known(info).settings
    check("reload: episode becomes a movie", now.kind == .movie && now.title == "Fog" && now.tmdb == "movie/8" && info.tags["show"] == nil && info.tags["season_number"] == nil && info.tags["date"] != nil, "\(info.tags)")

    guard await ToolStatus.mkvToolNix().works else { return print("  MKVToolNix is missing, so MKVs are not checked") }
    let mkv = folder.appendingPathComponent("Show (2015) - S01E02.mkv")
    _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y", "-i", mp4.path, "-map_metadata", "-1", "-c", "copy", "-metadata", "title=Disc 3", "-metadata", "MY_TAG=x", "-metadata", "GENRE=Old", mkv.path])
    info = try await MediaInfo.read(mkv)
    s = Metadata.known(info).settings
    (s.kind, s.series, s.season, s.episode, s.episodeTitle, s.genre, s.description, s.tmdbID) = (.tvShow, "Show (2015)", 1, 2, "Two", "Drama", "More.", 7)
    rows = DetailsReload.rows(for: info, s)
    check("reload: details of an MKV", Set(rows.filter(\.isMissing).map(\.label)) == ["Series", "Season", "Episode", "Long description", "TMDB ID"] || Set(rows.filter(\.isMissing).map(\.label)) == ["Series", "Season", "Episode", "Description", "TMDB ID"], "\(rows.map(\.label))")
    check("reload: other values in an MKV", rows.filter { !$0.isMissing }.map(\.label).sorted() == ["Genre", "Title"])
    try await DetailsReload.write(rows.filter(\.isMissing), to: mkv)
    info = try await MediaInfo.read(mkv)
    check("reload: only the chosen ones in an MKV", info.title == "Disc 3" && info.tags["MY_TAG"] == "x" && Metadata.known(info).settings.genre == "Old" && Metadata.known(info).settings.tmdbID == 7 && DetailsReload.rows(for: info, s).map(\.label).sorted() == ["Genre", "Title"], "\(info.tags)")
    try await DetailsReload.write(DetailsReload.rows(for: info, film), to: mkv)
    info = try await MediaInfo.read(mkv)
    let last = Metadata.known(info).settings
    check("reload: MKV becomes a movie", info.title == "Fog (2015)" && info.tags["TMDB"] == "movie/8" && info.tags["COLLECTION/TITLE"] == nil && MKVDetails.translated(info.tags, flag: 0)["media_type"] == "9", "\(info.tags) \(last)")
}
