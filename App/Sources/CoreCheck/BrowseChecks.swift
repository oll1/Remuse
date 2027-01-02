import Foundation
@testable import RemuxCore

/// Search, groups, covers and upgrades in the list of a folder
func checkBrowse(in folder: URL) async throws {
    func video(_ name: String, height: Int = 2160, hdr: String = "smpte2084", sound: String = "truehd", channels: Int = 6, spoken: [String] = ["eng"], written: [String] = ["eng"], chapters: Int = 2, minutes: Int = 50, bytes: Int64 = 20_000_000_000, cover: Bool = false, encoder: String = "") throws -> Library.File {
        var f = Library.File(URL(fileURLWithPath: "/lib/\(name)"))
        var streams = [#"{"codec_type":"video","codec_name":"hevc","width":\#(height * 16 / 9),"height":\#(height),"color_transfer":"\#(hdr)","avg_frame_rate":"24/1","r_frame_rate":"24/1","tags":{"ENCODER":"\#(encoder)"}}"#]
        streams += spoken.map { #"{"codec_type":"audio","codec_name":"\#(sound)","channels":\#(channels),"bit_rate":"640000","tags":{"language":"\#($0)"}}"# }
        streams += written.map { #"{"codec_type":"subtitle","codec_name":"subrip","tags":{"language":"\#($0)"}}"# }
        if cover { streams.append(#"{"codec_type":"video","codec_name":"mjpeg","disposition":{"attached_pic":1}}"#) }
        let marks = (0..<chapters).map { #"{"start_time":"\#($0 * 60)"}"# }
        f.report = try FileReport.parse(Data(#"{"streams":[\#(streams.joined(separator: ","))],"chapters":[\#(marks.joined(separator: ","))],"format":{"format_name":"matroska","duration":"\#(minutes * 60)"}}"#.utf8), bytes: bytes, url: f.url)
        return f
    }
    func row(_ rows: [Library.Row], _ name: String) -> Library.Row { rows.first { $0.name.hasPrefix(name) }! }

    // Differences within a season
    var season = try (1...6).map { try video(String(format: "Show (2015) - S01E%02d.mkv", $0), spoken: ["eng", "deu"], written: ["eng", "deu"]) }
    season += try [
        video("Show (2015) - S01E07.mkv", height: 720, hdr: "bt709", spoken: ["eng", "deu"], written: ["eng", "deu"]), video("Show (2015) - S01E08.mkv", sound: "ac3", channels: 2, spoken: ["eng"], written: ["eng", "deu"]),
        video("Show (2015) - S01E09.mkv", spoken: ["eng", "deu"], written: [], chapters: 0), video("Show (2015) - S01E10.mkv", height: 2160, channels: 8, spoken: ["eng", "deu", "fra"], written: ["eng", "deu"]),
    ]
    var rows = Library.rows(season)
    func odd(_ name: String) -> [String] { row(rows, name).problems.map(\.text).filter { $0.contains("most of the season") } }
    check("season: most of them are fine", (1...6).allSatisfy { !row(rows, "Show (2015) - S01E0\($0)").isOdd } && !row(rows, "Show (2015) - S01E10").isOdd, "\(rows.filter(\.isOdd).map(\.name))")
    check("season: smaller picture", odd("Show (2015) - S01E07") == ["720p, but most of the season is 4K", "SDR, but most of the season is HDR10"], "\(odd("Show (2015) - S01E07"))")
    check("season: other sound", odd("Show (2015) - S01E08") == ["The sound is Dolby Digital Stereo, but most of the season has TrueHD 5.1", "No German sound, but most of the season has it"] || odd("Show (2015) - S01E08").count == 2, "\(odd("Show (2015) - S01E08"))")
    print("       ", odd("Show (2015) - S01E08"))
    check("season: missing subtitles are only named once", odd("Show (2015) - S01E09") == ["No German subtitles, but most of the season has them"] && row(rows, "Show (2015) - S01E09").isOdd && row(rows, "Show (2015) - S01E09").problems.count { $0.text.contains("English subtitles") } == 1, "\(row(rows, "Show (2015) - S01E09").problems)")
    check("season: not while reading", Library.rows(season, isComplete: false).allSatisfy { !$0.isOdd })
    let few = try Library.rows([video("A - S01E01.mkv"), video("A - S01E02.mkv", height: 720)]), even = try Library.rows([video("A - S01E01.mkv"), video("A - S01E02.mkv"), video("A - S01E03.mkv", height: 1080), video("A - S01E04.mkv", height: 1080)])
    check("season: nothing without a clear majority", !few.contains(where: \.isOdd) && !even.contains(where: \.isOdd))
    let pairs = try Library.rows((1...4).flatMap { try [video("B - S01E0\($0).mkv"), video("B - S01E0\($0).mp4", sound: "aac", channels: 2)] } + [video("B - S01E01 - 720p.mkv", height: 720)] + (1...3).map { try video("B - S00E0\($0).mkv", height: $0 == 1 ? 480 : 2160) })
    check("season: not for MP4s next to MKVs, worse copies and specials", !pairs.contains(where: \.isOdd), "\(pairs.filter(\.isOdd).map(\.name))")

    // Search
    let all = try season + [
        video("Show (2015) - S03E01.mkv"), video("Show (2015) - S03E03.mp4"), video("Other - S01E01.mkv"), video("Other - S01E02.mkv"),
        video("Amélie (2001).mkv", height: 480, hdr: "bt709", sound: "ac3", channels: 2, bytes: 1_000_000_000, encoder: "Lavc61.3 libx264"), video("Dune (2021).mkv", cover: true), video("Dune (2021).mp4", sound: "aac", channels: 2, cover: true), video("Dune (1984) (test 60 s).mkv"),
    ]
    rows = Library.rows(all)
    func found(_ change: (inout Library.Search) -> Void) -> [String] { var s = Library.Search(); change(&s); return s.filter(rows).map(\.name) }
    check("search: nothing set", !Library.Search().isActive && Library.Search().filter(rows).count == rows.count)
    check("search: accents and several words", found { $0.text = "amelie" } == ["Amélie (2001).mkv"] && found { $0.text = " DUNE  mp4 " } == ["Dune (2021).mp4"] && found { $0.text = "show s03" }.count == 3 && found { $0.text = "xyz" }.isEmpty, "\(found { $0.text = "show s03" })")
    check("search: what is missing", found { $0.text = "missing" }.count == 2, "\(found { $0.text = "missing" })")
    check("search: picture", found { $0.resolutions = ["720p", "SD"] } == ["Amélie (2001).mkv", "Show (2015) - S01E07.mkv"] && found { $0.resolutions = ["SD"]; $0.ranges = ["HDR10"] }.isEmpty, "\(found { $0.resolutions = ["720p", "SD"] })")
    check("search: type and kind", found { $0.types = ["MP4"]; $0.isShow = false } == ["Dune (2021).mp4"] && found { $0.types = ["MP4"]; $0.isShow = true } == ["Show (2015) - S03E03.mp4"])
    check("search: score", found { $0.below = 50 } == ["Amélie (2001).mkv"], "\(rows.map { "\($0.name) \($0.points)" })")
    check("search: different from the season", found { $0.isOdd = true }.count == 3)
    check("search: tests only by name", !found { $0.resolutions = ["4K"] }.contains { $0.contains("test") } && found { $0.text = "test" }.count == 1)
    var s = Library.Search()
    (s.text, s.resolutions, s.ranges, s.below, s.isShow) = ("a", ["SD", "4K"], ["SDR"], 60, false)
    check("search: taken away one by one", s.parts.map(\.name) == ["Movies", "4K", "SD", "SDR", "Score below 60"] && s.parts[1].without.resolutions == ["SD"] && s.parts[4].without.below == nil && s.parts[4].without.text == "a", "\(s.parts.map(\.name))")
    // The numbers in the overview lead to the same files
    let overview = Library.overview(rows)
    check("search: fits the overview", overview.resolutions.allSatisfy { share in found { $0.resolutions = [share.name] }.count == share.count } && overview.ranges.allSatisfy { share in found { $0.ranges = [share.name] }.count == share.count } && overview.sounds.allSatisfy { share in found { $0.sounds = [share.name] }.count == share.count })
    check("search: series of the overview", overview.groups.allSatisfy { group in group.search.filter(rows).count { $0.file != nil && $0.file?.isTest == false } == group.files }, "\(overview.groups.map(\.name))")

    // Groups
    let tree = Library.tree(rows, of: rows)
    check("groups: order", tree.map(\.row.name) == ["Movies", "Other - Season 01", "Show (2015)"] && tree[2].branches.map(\.row.name) == ["Season 01", "Show (2015) - Season 02", "Season 03"], "\(tree.map(\.row.name)) \(tree.last!.branches.map(\.row.name))")
    check("groups: every row once", tree.flatMap { $0.branches.flatMap { $0.branches.isEmpty ? [$0.id] : $0.branches.map(\.id) } }.sorted() == rows.map(\.id).sorted())
    check("groups: what is in them", tree[2].row.heading?.members.count == 12 && tree[2].row.notes.hasPrefix("2 seasons, 12 of 13 episodes, 1 season missing") && tree[1].row.notes == "2 episodes" && tree[2].row.bytes == 12 * 20_000_000_000, "\(tree.map(\.row.notes))")
    check("groups: columns", tree[1].row.picture == "4K HDR10" && tree[2].row.picture == "Mostly 4K HDR10" && tree[0].row.picture == "Mostly 4K HDR10" && tree[2].row.apple == "No", "\(tree.map(\.row.picture)) \(tree.map(\.row.apple))")
    var details: [Int: TMDB.Details] = [:]
    for n in 1...2 { details[n] = TMDB.Details(); details[n]?.date = "2020-01-01" }
    let others = all.filter { $0.url.path.contains("Other") }, known = Library.rows(others, episodes: [Library.series(others)[0].season(1): details], today: "2026-01-01")
    check("groups: complete season", Library.tree(known, of: known)[0].row.notes == "2 episodes, complete", Library.tree(known, of: known)[0].row.notes)
    let part = Library.tree(rows.filter { $0.name.contains("S03E01") }, of: rows)
    check("groups: only a part of them", part.count == 1 && part[0].row.name == "Show (2015)" && part[0].row.notes == "1 of 12 files" && part[0].branches[0].row.notes == "1 of 2 files", "\(part.map(\.row.notes))")
    let whole = Library.tree(rows.filter { $0.key == row(rows, "Show (2015) - S01E01").key && $0.season != nil }, of: rows), files = Library.tree(rows.filter { $0.file != nil }, of: rows)
    check("groups: a whole series while searching", whole.count == 1 && whole[0].row.notes == tree[2].row.notes && files[2].row.notes.hasPrefix("12 of 12 files"), "\(whole.map(\.row.notes)) \(files.map(\.row.notes))")
    let sorted = Library.tree(rows, of: rows, sortedBy: [KeyPathComparator(\Library.Row.bytes, order: .reverse)])
    check("groups: sorted by size", sorted.map(\.row.name) == ["Show (2015)", "Movies", "Other - Season 01"] && sorted[1].branches.last?.row.name == "Amélie (2001).mkv", "\(sorted.map(\.row.name))")
    check("groups: empty list", Library.tree([], of: []).isEmpty)

    // Covers
    let tiles = Library.tiles(rows)
    check("covers: one for each", tiles.map(\.name) == ["Amélie", "Dune", "Other", "Show (2015)"], "\(tiles.map(\.name))")
    check("covers: from the MP4, the best file first", tiles[1].cover?.lastPathComponent == "Dune (2021).mp4" && tiles[1].files.map(\.lastPathComponent) == ["Dune (2021).mkv", "Dune (2021).mp4"] && tiles[1].detail == "2021 · 2 files" && tiles[0].cover == nil, "\(tiles[1])")
    check("covers: badges", tiles[1].badges == ["4K", "HDR10"] && tiles[0].badges == ["SD"] && tiles[3].missing == 2 && tiles[3].problems == 3, "\(tiles.map(\.badges)) \(tiles[3].problems) \(tiles[3].missing)")

    // Upgrades
    let weak = Library.upgrades(rows, below: 60)
    check("upgrades: weak film", weak.map(\.name) == ["Amélie (2001)"] && weak[0].reasons.prefix(3) == ["SD", "SDR", "re-encoded"] && weak[0].reasons.last?.hasPrefix("compressed sound") == true, "\(weak)")
    check("upgrades: seasons, lowest first", Library.upgrades(rows, below: 101).count == 5 && Library.upgrades(rows, below: 101).first?.name == "Amélie (2001)" && Library.upgrades(rows, below: 101).contains { $0.name == "Show (2015) - Season 01" && $0.reasons.allSatisfy { $0 == "low bit rate" } }, "\(Library.upgrades(rows, below: 101).map { "\($0.name) \($0.score) \($0.reasons)" })")
    check("upgrades: the best copy counts", !Library.upgrades(rows, below: 101).contains { $0.name.hasPrefix("Dune") && $0.reasons.contains { $0.contains("sound") } })
    check("upgrades: as text", Library.text(weak).split(separator: "\n").count == 2 && Library.text(weak).contains("\t\(weak[0].score)\t"))

    // Long lists while typing
    let many = Library.rows(try (0..<3000).map { try video("Long \($0 / 20) - S0\($0 % 20 / 10 + 1)E\(String(format: "%02d", $0 % 10 + 1)).mkv") }), start = Date()
    s = Library.Search(); s.text = "long s01e03"
    let hits = s.filter(many), branches = Library.tree(many, of: many)
    let time = Date().timeIntervalSince(start)
    check("search: 3000 files", hits.count == 150 && branches.count == 150 && time < 3, String(format: "%.2f s", time)); print(String(format: "        %.2f s", time))
}
