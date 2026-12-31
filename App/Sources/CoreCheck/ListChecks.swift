import CryptoKit
import Foundation
@testable import RemuxCore

/// Links from other apps, the overview of a library, and details for several files
func checkLists(in folder: URL) async throws {
    func link(_ text: String) -> AppLink? { URL(string: text).flatMap(AppLink.init) }
    func file(_ path: String) -> URL { URL(fileURLWithPath: path) }
    check("link: one file", link("remuse://info?file=/Movies/A%20%26%20B.mkv") == .info([file("/Movies/A & B.mkv")]))
    check("link: several files", link("REMUSE://convert?file=/a.mkv&file=file:///b%2520c.mkv") == .convert([file("/a.mkv"), file("/b c.mkv")]), "\(String(describing: link("REMUSE://convert?file=/a.mkv&file=file:///b%2520c.mkv")))")
    check("link: home folder", link("remuse://info?file=~/x.mp4") == .info([FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("x.mp4")]))
    check("link: others are ignored", ["remuse://info", "remuse://info?file=", "remuse://info?file=a.mkv", "remuse://delete?file=/a.mkv", "https://info?file=/a.mkv", "remuse://info?path=/a.mkv"].allSatisfy { link($0) == nil })

    func video(_ path: String, _ minutes: Double = 50, height: Int = 2160, sound: String = "truehd", profile: String = "", hdr: String = "smpte2084", bytes: Int64 = 5_000_000_000) throws -> Library.File {
        var f = Library.File(file("/lib/\(path)"))
        let json = #"{"streams":[{"codec_type":"video","codec_name":"hevc","width":\#(height * 16 / 9),"height":\#(height),"color_transfer":"\#(hdr)"},{"codec_type":"audio","codec_name":"\#(sound)","profile":"\#(profile)","channels":6,"tags":{"language":"eng"}}],"format":{"format_name":"matroska","duration":"\#(minutes * 60)"}}"#
        f.report = try FileReport.parse(Data(json.utf8), bytes: bytes, url: f.url)
        return f
    }
    var broken = Library.File(file("/lib/Broken (2001).mkv"))
    broken.error = "broken"
    let files = try [
        video("Show (2015) - S01E01.mkv", profile: "Dolby TrueHD + Dolby Atmos", bytes: 30_000_000_000), video("Show - S01E02.mkv", bytes: 20_000_000_000), video("Show - S01E02 - 1080p.mkv", height: 1080, sound: "aac", hdr: "bt709"),
        video("Film (2020).mkv", 100, height: 1080, sound: "ac3", hdr: "bt709", bytes: 8_000_000_000), video("Film (1990).mkv", 100, sound: "dts", profile: "DTS-HD MA + DTS:X"), video("Film (2020) (test 60 s).mkv", 1), broken,
    ]
    let rows = Library.rows(files), all = Library.overview(rows)
    func text(_ shares: [Library.Overview.Share]) -> [String] { shares.map { "\($0.name) \($0.count)" } }
    check("overview: without tests and broken files", all.files == 5 && all.bytes == 68_000_000_000 && all.duration == 350 * 60, "\(all.files) \(all.bytes) \(all.duration)")
    check("overview: picture", text(all.resolutions) == ["4K 3", "1080p 2"] && text(all.ranges) == ["HDR10 3", "SDR 2"], "\(text(all.resolutions)) \(text(all.ranges))")
    check("overview: sound", text(all.sounds) == ["Dolby Atmos 1", "DTS:X 1", "Lossless 1", "Compressed 2"], "\(text(all.sounds))")
    check("overview: the biggest first", all.groups.map { "\($0.name) \($0.files) \($0.bytes / 1_000_000_000)" } == ["Show (2015) 3 55", "Movies 2 13"], "\(all.groups)")
    check("overview: lowest scores", all.lowest.first?.name == "Film (2020).mkv" && all.lowest.count == 4 && !all.lowest.contains { $0.name.contains("E02 - 1080p") } && Library.overview(rows, lowest: 2).lowest.count == 2, "\(all.lowest.map(\.name))")
    let none = Library.overview([])
    check("overview: empty list", none.files == 0 && none.score == 0 && none.groups.isEmpty && none.lowest.isEmpty)

    // Details for several files
    var s = JobSettings()
    (s.kind, s.series, s.season, s.episode, s.episodeTitle, s.genre, s.tmdbID) = (.tvShow, "Show (2015)", 1, 1, "Fog", "Drama", 7)
    let info = MediaInfo(url: file("/lib/Show (2015) - S01E01.mp4"), duration: 9, videoCodec: "hevc", width: 3840, height: 2160, isHDR: false, frameRate: 24, title: "Fog", tags: ["title": "Fog", "show": "Show (2015)", "media_type": "10", "season_number": "1", "episode_sort": "1", "episode_id": "S01E01", "genre": "Old"], audio: [], subtitles: [])
    let found = DetailsReload.rows(for: info, s)
    var item = DetailsReload.Item(url: info.url, rows: found)
    check("reload list: only missing ones are ticked", Set(item.chosen.map(\.label)) == ["TMDB ID", "HD/4K flag"] && item.different.map(\.label) == ["Genre"], "\(item.chosen.map(\.label)) \(item.different.map(\.label))")
    item.tick(item.different, true)
    check("reload list: a different one is added", item.chosen.count == 3)
    item.tick(item.missing, false)
    check("reload list: missing ones are taken away", item.chosen.map(\.label) == ["Genre"])
    item.tick(.all)
    let everything = item.chosen.count
    item.tick(.none)
    check("reload list: all or none", everything == 3 && item.chosen.isEmpty)
    var unsure = DetailsReload.Item(url: info.url, rows: found, note: "?", isUnsure: true)
    unsure.tick(.all)
    check("reload list: unsure files only by hand", unsure.chosen.isEmpty)
    unsure.tick(unsure.missing, true)
    check("reload list: unsure files can be ticked", unsure.chosen.count == 2)
    let double = Library.rows([try video("Show - S01E01-E02.mkv")])[0], test = Library.rows([try video("Film (2020) (test 60 s).mkv")])[0], fine = Library.rows([files[0]])[0]
    check("reload list: files with a warning", double.reloadWarning?.contains("several episodes") == true && fine.reloadWarning == nil && double.canReload && fine.canReload && !test.canReload && !Library.rows([broken])[0].canReload)
}

/// The disk image of a new version
func checkUpdate(in folder: URL) async throws {
    let fm = FileManager.default, target = folder.appendingPathComponent("Updates")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    func release(_ url: String, digest: String = "\"sha256:" + String(repeating: "a", count: 64) + "\"", name: String = "Remuse.dmg", size: Int = 9) throws -> Release {
        try Release.parse(Data(#"{"tag_name":"2026.12.abc","html_url":"https://github.com/oll1/Remuse/releases/tag/x","created_at":"2026-12-26T10:00:00Z","assets":[{"name":"\#(name)","size":\#(size),"browser_download_url":"\#(url)","digest":\#(digest)}]}"#.utf8))
    }
    let good = "https://github.com/oll1/Remuse/releases/download/2026.12.abc/Remuse.dmg"
    let refused = try [release("http" + good.dropFirst(5)), release("https://example.com/oll1/Remuse/releases/download/x/Remuse.dmg"), release("https://github.com/other/Remuse/releases/download/x/Remuse.dmg"), release(good, digest: "null"), release(good, digest: "\"md5:1\""), release(good, name: "Other.dmg"), release(good, size: 0)]
    check("update: only the disk image of Remuse with a checksum", try release(good).hasInstaller && refused.allSatisfy { !$0.hasInstaller })
    await fails("update: message without a disk image", containing: "download page") { _ = try await refused[3].download(to: target) { _ in } }

    let source = folder.appendingPathComponent("source.dmg"), data = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    try data.write(to: source)
    let digest = "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    func asset(_ digest: String, size: Int = 300_000, url: URL? = nil) -> Release.Asset { .init(name: "Remuse.dmg", size: Int64(size), url: url ?? source, digest: digest) }
    let file = try await Release.download(asset(digest), version: "2026.12.a/b", to: target) { _ in }
    let quarantine = try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
    check("update: downloaded and checked", try Data(contentsOf: file) == data && file.lastPathComponent == "Remuse 2026.12.a_b.dmg")
    check("update: macOS checks it like any download", quarantine?[kLSQuarantineAgentNameKey as String] as? String == "Remuse", "\(quarantine ?? [:])")
    let again = try await Release.download(asset(digest, url: folder.appendingPathComponent("gone")), version: "2026.12.a/b", to: target) { _ in }
    check("update: not downloaded twice", again == file)
    let wrong = "sha256:" + String(repeating: "0", count: 64)
    await fails("update: wrong checksum", containing: "damaged") { _ = try await Release.download(asset(wrong), version: "2", to: target) { _ in } }
    await fails("update: wrong size", containing: "damaged") { _ = try await Release.download(asset(digest, size: 5), version: "2", to: target) { _ in } }
    let left = try fm.contentsOfDirectory(atPath: target.path)
    check("update: nothing is left behind", left == [file.lastPathComponent], "\(left)")
    let stopped = Task { try await Release.download(asset(digest), version: "3", to: target) { _ in } }
    stopped.cancel()
    let result = await stopped.result, rest = try fm.contentsOfDirectory(atPath: target.path)
    check("update: cancelled", (try? result.get()) == nil && rest.count == 1, "\(result)")
}

/// "Director's Cut" and other versions of a film
func checkEditions(in folder: URL) async throws {
    let fm = FileManager.default
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, want) in [
        ("Blade Runner (1982) - Director's Cut", "Blade Runner|1982|Director's Cut|"), ("Blade Runner (1982) - Director’s Cut - 2160p", "Blade Runner|1982|Director's Cut|2160p"),
        ("Film (2020) - 1080p - Extended", "Film|2020|Extended|1080p"), ("Film (2020) Extended Cut", "Film|2020|Extended Cut|"), ("Film (2020) [Unrated]", "Film|2020|Unrated|"),
        ("Film.2003.EXTENDED.1080p.BluRay", "Film|2003|Extended|"), ("Blade.Runner.The.Final.Cut.1982.UHD", "Blade Runner|1982|Final Cut|"), ("Film - Directors Cut (2005)", "Film|2005|Director's Cut|"),
        ("Film (Extended Edition) (2001) - 2160p", "Film|2001|Extended Edition|2160p"), ("Film - Theatrical Version", "Film||Theatrical Version|"), ("Film - IMAX - 2160p", "Film||IMAX|2160p"),
        ("Film (1982) {edition-Black and Chrome}", "Film|1982|Black and Chrome|"), ("Film (1982) {edition-Director's Cut} - 2160p", "Film|1982|Director's Cut|2160p"),
        // Titles, not versions
        ("The Final Cut (2004)", "The Final Cut|2004||"), ("Urban Legends - Final Cut (2000)", "Urban Legends - Final Cut|2000||"), ("Final Cut (2022)", "Final Cut|2022||"), ("Uncut Gems (2019)", "Uncut Gems|2019||"),
        ("Extended Family (2023) - 1080p", "Extended Family|2023||1080p"), ("Unrated (2009)", "Unrated|2009||"), ("Suzume (2022) - 4K HDR Remux", "Suzume|2022||4K HDR Remux"), ("The Ultimate Gift (2006)", "The Ultimate Gift|2006||"),
    ] {
        let s = JobSettings.named(URL(fileURLWithPath: "/x/\(name).mkv")), found = [s.title, s.year, s.edition, s.quality].joined(separator: "|")
        check("version: \(name)", found == want, found)
    }
    let show = JobSettings.named(URL(fileURLWithPath: "/x/Show (2015) - S01E02 - Extended.mkv"))
    check("version: not for episodes", show.episodeTitle == "Extended" && show.edition.isEmpty)
    var s = JobSettings()
    (s.title, s.year, s.quality, s.edition) = ("Blade Runner", "1982", "2160p", " Director's Cut ")
    check("version: name and title", s.name == "Blade Runner (1982) - Director's Cut - 2160p" && s.tags.contains("title=Blade Runner (1982) - Director's Cut"), s.name)
    check("version: read again from its own name", JobSettings.named(URL(fileURLWithPath: "/x/\(s.fileName)")).name == s.name)
    check("version: same one", Edition.key("Extended") == Edition.key("The Extended Edition") && Edition.key("Director’s Cut") == Edition.key("directors cut") && Edition.key("Final Cut") != Edition.key("Director's Cut") && Edition.key("") == "" && !Edition.key("The Cut").isEmpty)
    func title(_ text: String, _ start: JobSettings = .init()) -> String { var s = start; s.useMovieTitle(text); return [s.title, s.year, s.edition].joined(separator: "|") }
    check("version: titles in files", title("Mad Max (2015) - Black and Chrome") == "Mad Max|2015|Black and Chrome" && title("Film (2020) - 1080p") == "Film (2020) - 1080p||" && title("Film (2020)") == "Film|2020|" && title("Film (2020)", s) == "Film|2020| Director's Cut ")

    // In a real MP4 and MKV
    let mp4 = folder.appendingPathComponent("a.mp4"), mkv = folder.appendingPathComponent("a.mkv")
    for file in [mp4, mkv] {
        _ = try await ProcessRunner.output(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=24:d=1", "-f", "lavfi", "-i", "anoisesrc=d=1", "-c:v", "libx264", "-c:a", "aac", "-metadata", "title=Fog (2015)", file.path])
    }
    var info = try await MediaInfo.read(mp4)
    let base = Metadata.settings(of: info)
    var new = base
    new.edition = "Black and Chrome"
    let changes = Metadata.changes(for: info, settings: new, base: base)
    info = try await Metadata.update(mp4, changes)
    check("version: added to a finished MP4", info.tags["title"] == "Fog (2015) - Black and Chrome" && Metadata.known(info).settings.edition == "Black and Chrome" && Metadata.known(info).settings.title == "Fog", info.tags["title"] ?? "")
    if MKVTags.hasTools {
        try await MKVDetails.copy(from: mp4, to: mkv)
        let read = Metadata.known(try await MediaInfo.read(mkv)).settings
        check("version: copied to the MKV", read.edition == "Black and Chrome" && read.title == "Fog" && read.year == "2015", "\(read)")
    }
    let link = { (name: String) in URL(fileURLWithPath: "/x/\(name).mp4") }
    check("version: new names", Renaming.name(for: link("Blade Runner (1982)"), s) == "Blade Runner (1982) - Director's Cut" || Renaming.name(for: link("Blade Runner (1982)"), s) == s.name)
    check("version: other ways to write it stay", ["Blade Runner (1982) {edition-Director's Cut} - 2160p", "Blade Runner (1982) - 2160p - Directors Cut"].allSatisfy { Renaming.name(for: link($0), s) == nil })

    // In a list
    func video(_ name: String, _ minutes: Double = 110, _ height: Int = 2160) throws -> Library.File {
        var f = Library.File(URL(fileURLWithPath: "/lib/\(name)"))
        let json = #"{"streams":[{"codec_type":"video","codec_name":"hevc","width":\#(height * 16 / 9),"height":\#(height)},{"codec_type":"audio","codec_name":"ac3","channels":6,"tags":{"language":"eng"}}],"format":{"format_name":"matroska","duration":"\#(minutes * 60)"}}"#
        f.report = try FileReport.parse(Data(json.utf8), bytes: 5_000_000_000, url: f.url)
        f.canConvert = f.url.pathExtension == "mkv"
        return f
    }
    let rows = Library.rows(try [video("Film (2020).mp4"), video("Film (2020) - Extended.mkv", 130), video("Film (2020) - Extended Cut.mp4", 130, 1080), video("Film (2020) - Director's Cut.mkv", 125), video("Fog (2015).mkv", 100), video("Fog (2015) - 1080p.mkv", 118, 1080)])
    func row(_ name: String) -> Library.Row { rows.first { $0.name == name }! }
    check("version: only the same version is a copy", row("Film (2020).mp4").others.isEmpty && row("Film (2020) - Director's Cut.mkv").others.isEmpty && row("Film (2020) - Extended.mkv").others.map(\.lastPathComponent) == ["Film (2020) - Extended Cut.mp4"])
    check("version: each one needs its own MP4", row("Film (2020) - Director's Cut.mkv").needsMP4 && !row("Film (2020) - Extended.mkv").needsMP4)
    check("version: copies with another length are marked", row("Fog (2015).mkv").copyText?.contains("another version") == true && row("Film (2020) - Extended.mkv").copyText?.contains("another version") == false, row("Fog (2015).mkv").copyText ?? "")
    var theatrical = s, plain = s
    (theatrical.edition, plain.edition) = ("Theatrical", "")
    check("version: not used to repair another one", !Library.isSame(s, theatrical) && Library.isSame(s, plain))

    func disc(_ name: String) -> String { var d = Disc(); d.volume = name; return d.suggestedName + "|" + d.suggestedEdition }
    check("version: name of a disc", disc("BLADE_RUNNER_DIRECTORS_CUT") == "Blade Runner|Director's Cut" && disc("SUZUME") == "Suzume|" && disc("THE_FINAL_CUT") == "The Final Cut|", disc("BLADE_RUNNER_DIRECTORS_CUT"))
}
