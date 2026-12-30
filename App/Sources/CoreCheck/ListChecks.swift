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
