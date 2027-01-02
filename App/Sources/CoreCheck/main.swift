// Checks for RemuxCore. Run with: swift run CoreCheck
// Creates small test videos with ffmpeg; needs no other files.
import AVFoundation
import CryptoKit
import Foundation
@testable import RemuxCore

// Each part is a function: the compiler takes very long for one large block with "await"
setbuf(stdout, nil)  // shows the last check when something crashes
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    print(ok ? "  ok    \(name)" : "  FAIL  \(name) \(detail())")
    if !ok { failures += 1 }
}
func fails(_ name: String, containing text: String, _ body: () async throws -> Void) async {
    do { try await body(); check(name, false, "no error") } catch { check(name, error.localizedDescription.contains(text), "\(error)") }
}

let fm = FileManager.default
Original.trash = { try FileManager.default.removeItem(at: $0) }
func differences(_ a: Data, _ b: Data) -> Int { zip(a, b).count { $0 != $1 } }
let dir = fm.temporaryDirectory.appendingPathComponent("CoreCheck-\(UUID().uuidString)")
try fm.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: dir) }
func file(_ name: String) -> URL { dir.appendingPathComponent(name) }

// Only one part, while working on it: swift run CoreCheck details (or mkv, reload, earlier, repair, scenes, lists, update, editions, browse)
let parts: [(name: String, run: (URL) async throws -> Void)] = [("mkv", checkMKVs), ("details", checkMKVDetails), ("reload", checkReload), ("earlier", checkEarlier), ("repair", checkRepair), ("scenes", checkScenes), ("lists", checkLists), ("update", checkUpdate), ("editions", checkEditions), ("browse", checkBrowse)]
if case let chosen = parts.filter({ CommandLine.arguments.contains($0.name) }), !chosen.isEmpty {
    for part in chosen { try await part.run(file(part.name)) }
    print("\(failures) checks failed")
    try? fm.removeItem(at: dir)
    exit(failures == 0 ? 0 : 1)
}

if let i = CommandLine.arguments.firstIndex(of: "TRYSCENE") {
    let a = CommandLine.arguments[(i + 1)...].map { $0 }, l = try await FileReport.read(URL(fileURLWithPath: a[0])), r = try await FileReport.read(URL(fileURLWithPath: a[1]))
    for t in a[2...].compactMap(Double.init) {
        let start = Date()
        do {
            let s = try await SceneMatch.find(l, at: t, in: r)
            var same = "-"
            if let s { let x = try await Still.read(l, at: t), y = try await Still.read(r, at: t + s); same = "\(x.checksum == y.checksum)" }
            print("t \(t) shift \(String(describing: s)) same \(same) in \(Date().timeIntervalSince(start))")
        } catch { print("t \(t) \(error.localizedDescription)") }
    }
    exit(0)
}

// MARK: Suggestions from file names
print("Suggestions")
func info(_ name: String, title: String = "") throws -> MediaInfo {
    let json = """
        {"streams":[{"codec_type":"video","codec_name":"h264"},{"codec_type":"audio","codec_name":"dts"}],"format":{"duration":"10","tags":{"title":"\(title)"}}}
        """
    return try MediaInfo.parse(Data(json.utf8), url: URL(fileURLWithPath: "/x/\(name)"))
}
func suggestion(_ name: String, title: String = "") throws -> String {
    let s = JobSettings.suggested(for: try info(name, title: title))
    return s.kind == .movie ? "\(s.title)|\(s.year)|\(s.quality)" : "\(s.series)|\(s.season)|\(s.episode)|\(s.episodeTitle)"
}
for (name, title, expected) in [
    // The usual pattern
    ("Suzume (2022) - 2160p.mkv", "disc title", "Suzume|2022|2160p"), ("Suzume (2022).mkv", "", "Suzume|2022|"),
    ("Suzume (2022) - 4K HDR Remux.mkv", "", "Suzume|2022|4K HDR Remux"), ("2012 (2009) - 1080p.mkv", "", "2012|2009|1080p"),
    ("Spider-Man - No Way Home (2021) - 2160p.mkv", "", "Spider-Man - No Way Home|2021|2160p"), ("Blade Runner 2049 (2017) - UHD.mkv", "", "Blade Runner 2049|2017|UHD"),
    ("Show Name (2015) - S01E02 - The Title.mkv", "", "Show Name (2015)|1|2|The Title"), ("Show Name (2015) - S00E11.mkv", "", "Show Name (2015)|0|11|"),
    ("Mr. Robot (2015) - s02e03 - eps2.1_k3rnel - Part 2.mkv", "", "Mr. Robot (2015)|2|3|eps2.1_k3rnel - Part 2"),
    ("Show (2015) - S01E02 - The Title - 1080p.mkv", "", "Show (2015)|1|2|The Title"), ("Show (2015) - S01E02 - 1080p.mkv", "", "Show (2015)|1|2|"),
    ("Show (2015) - 1x02 - The Title.mkv", "", "Show (2015)|1|2|The Title"), ("Show (2015) - S01E02 – The Title.mkv", "", "Show (2015)|1|2|The Title"),
    // Without a year, release names and raw MakeMKV files
    ("Suzume - 2160p.mkv", "", "Suzume||2160p"), ("Movie - The Sequel.mkv", "", "Movie - The Sequel||"), ("Suzume.mkv", "Other", "Suzume||"),
    ("Suzume_t00.mkv", "Suzume Disc", "Suzume Disc||"), ("The.Matrix.1999.UHD.mkv", "", "The Matrix|1999|"),
    ("2012_t01.mkv", "", "2012||"), ("Show.Name.S02E11.1080p.mkv", "", "Show Name|2|11|"), ("Some_Show_s1e3_t04.mkv", "", "Some Show|1|3|"),
    ("S01E02.mkv", "", "|1|2|"), ("Movie 1920x1080.mkv", "", "Movie 1920x1080||"),
] { check(name, try suggestion(name, title: title) == expected, try! suggestion(name, title: title)) }
for name in ["Suzume (2022) - 2160p", "Show Name (2015) - S01E02 - The Title"] {
    check("same name again: \(name)", try JobSettings.suggested(for: info(name + ".mkv")).fileName == name + ".mp4")
}

var tv = JobSettings()
tv.kind = .tvShow; tv.series = "A: B?"; tv.season = 0; tv.episode = 3
check("TV file name", tv.fileName == "A B - S00E03.mp4", tv.fileName)
tv.episodeTitle = "What/If"
check("TV tags", tv.tags[0] == "title=What/If" && tv.fileName == "A B - S00E03 - WhatIf.mp4", tv.fileName)
check("title required", JobSettings().problem != nil)

// MARK: Files of a folder
@MainActor func part1() async throws {
    let folder = file("mixed")
    for name in ["E10.mkv", "E2.mkv", "E2.mp4", "Season 02/E1.mkv", "Season 02/E1.M4V", ".hidden.mp4", "a.srt", "Season 02/._E1.mkv"] {
        let f = folder.appendingPathComponent(name)
        try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: f)
    }
    let found = VideoFiles.find(folder).map { $0.path.components(separatedBy: "/mixed/")[1] }
    check("MKVs and MP4s of a folder", found == ["E2.mkv", "E2.mp4", "E10.mkv", "Season 02/E1.M4V", "Season 02/E1.mkv"] || found == ["E2.mkv", "E2.mp4", "E10.mkv", "Season 02/E1.mkv", "Season 02/E1.M4V"], "\(found)")
    check("single files", VideoFiles.find(file("x/missing.mkv")).count == 1 && VideoFiles.find(folder.appendingPathComponent("a.srt")).isEmpty)
}
try await part1()

// MARK: Track choice
print("Track choice")
func stream(_ type: String, _ codec: String, _ lang: String, _ extra: String = "", _ disposition: String = "") -> String {
    "{\"codec_type\":\"\(type)\",\"codec_name\":\"\(codec)\",\"tags\":{\"language\":\"\(lang)\"\(extra)},\"disposition\":{\(disposition)}}"
}
func parse(_ streams: String...) throws -> MediaInfo {
    try MediaInfo.parse(Data("{\"streams\":[\(([stream("video", "hevc", "und")] + streams).joined(separator: ","))]}".utf8), url: URL(fileURLWithPath: "/x/a.mkv"))
}
check("English before default", try parse(stream("audio", "dts", "jpn", "", "\"default\":1"), stream("audio", "dts", "eng")).preferredAudio == 1)
func dts(_ profile: String, _ channels: Int, _ lang: String = "eng", _ extra: String = "") -> String {
    stream("audio", "dts", lang, extra).replacingOccurrences(of: "\"tags\"", with: "\"profile\":\"\(profile)\",\"channels\":\(channels),\"tags\"")
}
check("best English track", try parse(dts("DTS", 6), dts("DTS-HD MA", 6), dts("DTS-HD MA", 8), dts("DTS-HD MA", 8, "ger")).preferredAudio == 2)
check("lossless before more channels", try parse(dts("DTS", 6), dts("DTS-HD MA", 2)).preferredAudio == 1)
check("first of equal tracks", try parse(dts("DTS-HD MA", 6), dts("DTS-HD MA", 6)).preferredAudio == 0)
check("better commentary avoided", try parse(dts("DTS-HD MA", 6, "eng", ",\"title\":\"Commentary\""), dts("DTS", 2)).preferredAudio == 1)
check("commentary avoided", try parse(stream("audio", "ac3", "eng", ",\"title\":\"Cast Commentary\""), stream("audio", "dts", "eng")).preferredAudio == 1)
check("default without English", try parse(stream("audio", "dts", "jpn"), stream("audio", "dts", "ger", "", "\"default\":1")).preferredAudio == 1)
let subs = try parse(
    stream("audio", "dts", "eng"), stream("subtitle", "hdmv_pgs_subtitle", "eng", ",\"NUMBER_OF_BYTES\":\"39529841\""),
    stream("subtitle", "hdmv_pgs_subtitle", "eng", ",\"NUMBER_OF_BYTES\":\"4102891\""), stream("subtitle", "hdmv_pgs_subtitle", "jpn"),
    stream("subtitle", "dvd_subtitle", "eng"))
check("signs track found", subs.subtitles.map(\.isSigns) == [false, true, false, false])
check("usable subtitles", subs.preferredSubtitles == [0, 1])

// MARK: TMDB with simulated replies
print("TMDB")
final class FakeServer: URLProtocol {
    nonisolated(unsafe) static var last: URLRequest?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.last = request
        let url = request.url!, bad = url.query?.contains("api_key=bad") == true
        let body = bad ? "{}" : url.path.hasSuffix("/tv/7/season/1") ? "{\"episodes\":[{\"episode_number\":1,\"name\":\"Pilot\",\"overview\":\"It begins.\",\"air_date\":\"2015-01-07\",\"runtime\":54},{\"episode_number\":2,\"name\":null}]}"
            : url.path.hasSuffix("/tv/7") ? "{\"genres\":[{\"name\":\"Animation\"},{\"name\":\"Drama\"}],\"networks\":[{\"name\":\"AT-X\"}],\"poster_path\":\"/s.jpg\"}"
            : url.path.hasSuffix("/movie/8") ? "{\"overview\":\"Film text\",\"release_date\":\"2022-11-11\",\"genres\":[{\"name\":\"Drama\"}],\"poster_path\":\"/m.jpg\"}"
            : url.path.hasSuffix("search/tv") ? "{\"results\":[{\"id\":7,\"name\":\"Show\",\"first_air_date\":\"2015-01-07\"}]}"
            : "{\"results\":[{\"id\":916224,\"title\":\"Suzume\",\"release_date\":\"2022-11-11\",\"poster_path\":\"/p.jpg\",\"overview\":\"x\"},{\"id\":2,\"title\":\"No date\",\"release_date\":\"\",\"poster_path\":null},{\"id\":3,\"title\":\"Twin\",\"release_date\":\"1990-01-01\"},{\"id\":4,\"title\":\"Twin\",\"release_date\":\"2001-01-01\"}]}"
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: bad ? 401 : 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
let config = URLSessionConfiguration.ephemeral
config.protocolClasses = [FakeServer.self]
let session = URLSession(configuration: config)
let movies = try await TMDB(key: "abc", session: session).search("Fast & Furious + 1", kind: .movie)
check("movie result", movies.first?.title == "Suzume" && movies.first?.year == "2022" && movies.first?.poster != nil && movies[1].year == "")
check("special characters", FakeServer.last?.url?.query?.contains("query=Fast%20%26%20Furious%20%2B%201") == true, FakeServer.last?.url?.query ?? "")
_ = try await TMDB(key: "abc", session: session).search("Show Name (2015)", kind: .tvShow)
check("year narrows the search", FakeServer.last?.url?.query?.contains("first_air_date_year=2015") == true && FakeServer.last?.url?.query?.contains("query=Show%20Name") == true && FakeServer.last?.url?.query?.contains("(") == false, FakeServer.last?.url?.query ?? "")
let shows = try await TMDB(key: String(repeating: "t", count: 100), session: session).search("Show", kind: .tvShow)
check("series result, token login", shows.first?.year == "2015" && FakeServer.last?.value(forHTTPHeaderField: "Authorization") != nil && FakeServer.last?.url?.query?.contains("api_key") == false)
let tmdb = TMDB(key: "abc", session: session)
let series = try await tmdb.series(7), film = try await tmdb.movie(8)
let wholeSeason = try await tmdb.season(series: 7, season: 1)
check("whole season", wholeSeason.count == 2 && wholeSeason[1]?.episodeTitle == "Pilot" && wholeSeason[1]?.description == "It begins." && wholeSeason[1]?.date == "2015-01-07" && wholeSeason[2]?.episodeTitle == "" && wholeSeason[1]?.minutes == 54 && wholeSeason[2]?.minutes == 0)
check("series details", series.genre == "Animation" && series.network == "AT-X" && series.poster == "/s.jpg" && film.poster == "/m.jpg")
check("movie details", film.description == "Film text" && film.date == "2022-11-11" && film.genre == "Drama" && film.network.isEmpty)
func matchID(_ name: String, _ kind: MediaKind) async throws -> Int? { try await tmdb.match(name, kind: kind)?.id }
check("match with year", try await matchID("SHOW! (2015)", .tvShow) == 7)
check("match with another spelling", try await matchID("The Show (2015)", .tvShow) == 7)
check("poster address", movies.first?.poster?.absoluteString == "https://image.tmdb.org/t/p/w92/p.jpg" && Poster.url("/a.jpg")?.absoluteString == "https://image.tmdb.org/t/p/w780/a.jpg" && Poster.url("") == nil)
await fails("poster that is no picture", containing: "could not be loaded") { _ = try await Poster.load("/s.jpg", session: session) }
check("wrong year is no match", try await matchID("Show (1999)", .tvShow) == nil)
check("other name without a year is no match", try await matchID("Shows", .tvShow) == nil)
check("same name twice needs the year", try await matchID("Twin", .movie) == nil)
check("same name twice with the year", try await matchID("Twin (2001)", .movie) == 4)
var described = JobSettings(); described.title = "M"
check("no description, no tag", !described.tags.contains { $0.contains("description") })
described.description = String(repeating: "Größe ", count: 60)
let short = described.tags.first { $0.hasPrefix("description=") }!.dropFirst(12)
check("short and long description", short.utf8.count <= 255 && short.hasSuffix("Größe…") && described.tags.last!.hasSuffix("Größe") && described.tags.last!.count > 350)
await fails("wrong key", containing: "API key") { _ = try await TMDB(key: "bad", session: session).search("x", kind: .movie) }

print("Checksums")
let sums = QualityCheck.Checksums(video: "aa", audio: "bb")
check("older ffmpeg", try QualityCheck.parse("0,v,aa\n1,a,bb\n") == sums)
check("ffmpeg 9.1", try QualityCheck.parse("#format: stream checksums\n#extradata 0,    2440, cc\n0,       26728, aa\n1,      144000, bb, S=1,        4, dd\n") == sums)
await fails("audio is missing", containing: "checksums") { _ = try QualityCheck.parse("0,       26728, aa\n") }

// MARK: Real conversions
print("Conversion")
try "1\n00:00:01,000 --> 00:00:03,000\nHello\n".write(to: file("a.srt"), atomically: true, encoding: .utf8)
_ = try await ProcessRunner.output(
    Tools.locate("ffmpeg"),
    ["-v", "error", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=24000/1001:d=20", "-f", "lavfi", "-i", "anoisesrc=d=20:r=48000",
     "-i", file("a.srt").path, "-filter_complex", "[1:a]pan=7.1|c0=c0|c1=c0|c2=c0|c3=c0|c4=c0|c5=c0|c6=c0|c7=c0[a]", "-map", "0:v", "-map", "[a]", "-map", "2",
     "-c:v", "libx265", "-x265-params", "log-level=none", "-preset", "ultrafast", "-c:a", "pcm_s24le", "-c:s", "srt",
     "-metadata:s:a:0", "language=eng", "-metadata:s:a:0", "title=DTS-HD MA 7.1", "-metadata:s:s:0", "language=eng", file("Movie_t00.mkv").path])
let source = try await MediaInfo.read(file("Movie_t00.mkv"))
var settings = JobSettings.suggested(for: source)
settings.year = "2020"
settings.description = "What it is about"
settings.genre = "Drama"; settings.date = "2020-02-03"
final class Steps: @unchecked Sendable { var all: [ConversionProgress] = [] }
let steps = Steps()
func converter(_ s: JobSettings, replace: Bool = false) -> Converter {
    Converter(info: source, settings: s, outputFolder: dir, replaceExisting: replace) { steps.all.append($0) }
}
let first = try await converter(settings).run()
let output = first.file
check("quality check", first.quality == QualityCheck(video: .identical, audio: .mixedDown), first.quality.text)
let result = try await MediaInfo.read(output)
check("file name", output.lastPathComponent == "Movie (2020).mp4", output.lastPathComponent)
check("5.1 ALAC", result.audio.first?.codec == "alac" && result.audio.first?.channels == 6)
check("subtitle included", result.subtitles.first?.codec == "mov_text" && result.subtitles.first?.language == "eng")
let tag = try await ProcessRunner.output(Tools.locate("ffprobe"), ["-v", "error", "-select_streams", "v", "-show_entries", "stream=codec_tag_string:format_tags=title,media_type", "-of", "csv=p=0", output.path])
check("hvc1 and tags", tag.contains("hvc1") && tag.contains("Movie (2020)") && tag.contains("9"), tag)
let names = try await ProcessRunner.output(Tools.locate("ffprobe"), ["-v", "error", "-show_entries", "stream_tags=name,handler_name:format_tags=description,synopsis,genre,date,hd_video", "-of", "json", output.path])
check("new audio name and description", names.contains("ALAC 5.1") && !names.contains("DTS") && ["\"synopsis\": \"What it is about\"", "\"genre\": \"Drama\"", "\"date\": \"2020-02-03\"", "\"hd_video\": \"0\""].allSatisfy { names.contains($0) }, names)
@MainActor func part2() async throws {
    // The picture of the MP4
    let folder = file("poster")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    func picture(_ name: String, _ color: String) async throws -> Poster {
        try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", "color=c=\(color):s=200x300", "-frames:v", "1", "-update", "1", file(name).path]) { _ in }
        return Poster(try Data(contentsOf: file(name)))!
    }
    func stored(_ u: URL) async throws -> Data? {
        for m in try await AVURLAsset(url: u).load(.commonMetadata) where m.commonKey == .commonKeyArtwork { return try await m.load(.dataValue) }
        return nil
    }
    let jpg = try await picture("poster.jpg", "red"), png = try await picture("poster.png", "blue")
    check("poster types", !jpg.isPNG && png.isPNG && Poster(Data("<html>".utf8)) == nil)
    for (name, poster) in [("jpg", jpg), ("png", png)] {
        let made = try await Converter(info: source, settings: settings, outputFolder: folder, replaceExisting: true, poster: poster) { _ in }.run()
        let info = try await MediaInfo.read(made.file), inside = try await stored(made.file)
        check("converted with a poster: \(name)", info.hasCover && inside == poster.data && made.quality == first.quality && info.videoCodec == result.videoCodec && info.audio == result.audio && info.subtitles.count == result.subtitles.count && info.tags["title"] == result.tags["title"], "\(made.quality.text) \(inside?.count ?? 0)")
        let tag = try await ProcessRunner.output(Tools.locate("ffprobe"), ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=codec_tag_string", "-of", "csv=p=0", made.file.path])
        let index = try MP4Index.read(FileHandle(forReadingFrom: made.file)).1
        check("still hvc1 and ready for streaming: \(name)", tag.contains("hvc1") && index < 100, "\(tag) \(index)")
    }
    let late = folder.appendingPathComponent("late.mp4")
    try fm.copyItem(at: output, to: late)
    check("no poster before", !result.hasCover)
    let updated = try await Metadata.update(late, [], poster: jpg), inside = try await stored(late)
    check("poster is added to a finished MP4", updated.hasCover && inside == jpg.data && updated.tags == result.tags && updated.audio == result.audio)
    let again = try await Metadata.update(late, [.init(key: "genre", value: "Horror")]), kept = try await stored(late)
    check("poster stays when details change", again.hasCover && kept == jpg.data && again.tags["genre"] == "Horror")
}
try await part2()
check("progress reported", steps.all.contains { $0.step == "Writing MP4" && $0.fraction > 0.9 })

@MainActor func part3() async throws {
    // As with an original on a slow drive
    let base = file("from nas")
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    func run(_ s: JobSettings, checked: [Int: [SubtitleCue]] = [:], speed: Double = 110) async throws -> (ConversionResult, [String]) {
        let seen = Steps()
        var c = Converter(info: source, settings: s, outputFolder: base, replaceExisting: true, checkedSubtitles: checked) { seen.all.append($0) }
        c.pretendedSpeed = speed
        let result = try await c.run()
        return (result, seen.all.map(\.step).reduce(into: []) { if $0.last != $1 { $0.append($1) } })
    }
    let step = "Copying original to this Mac"
    let (copied, steps) = try await run(settings)
    check("slow drive: original is copied first", steps.first == step && steps.contains("Extracting subtitles") && copied.quality == first.quality, "\(steps)")
    let same = try await MediaInfo.read(copied.file)
    check("same result from the copy", same.subtitles.count == result.subtitles.count && same.duration == result.duration && fm.fileExists(atPath: source.url.path))
    let id = source.subtitles[0].id
    let (_, checkedSteps) = try await run(settings, checked: [id: [SubtitleCue(start: 1, end: 2, text: "Hi", original: "Hi")]])
    var silent = settings; silent.subtitles = []
    let (_, silentSteps) = try await run(silent)
    let (fast, fastSteps) = try await run(settings, speed: 900)
    check("fast drive: nothing is copied", !fastSteps.contains { $0.hasPrefix("Copying") } && fast.quality == first.quality, "\(fastSteps)")
    check("no copy when it is read only once", !checkedSteps.contains(step) && !silentSteps.contains(step), "\(checkedSteps) \(silentSteps)")
}
try await part3()

try Data("keep".utf8).write(to: output)
await fails("existing file is not replaced", containing: "already exists") { _ = try await converter(settings).run() }
/// Says that the file has a track which ffmpeg won't find
func withMissingTrack(_ i: MediaInfo, _ id: Int) -> MediaInfo {
    MediaInfo(url: i.url, duration: i.duration, videoCodec: i.videoCodec, width: i.width, height: i.height, isHDR: i.isHDR, frameRate: i.frameRate, title: i.title, tags: i.tags,
        audio: i.audio + [AudioTrack(id: id, codec: "dts", language: "eng", title: "", channels: 6, isDefault: false, isCommentary: false, rank: 1)], subtitles: i.subtitles)
}
settings.audioTrack = 5
await fails("failed run", containing: "ffmpeg failed") {
    _ = try await Converter(info: withMissingTrack(source, 5), settings: settings, outputFolder: dir, replaceExisting: true) { _ in }.run()
}
check("old file survives a failed run", try Data(contentsOf: output) == Data("keep".utf8))
settings.audioTrack = 0
let running = Task { try await converter(settings, replace: true).run() }
try await Task.sleep(for: .milliseconds(150))
running.cancel()
do { _ = try await running.value; check("cancel", false) } catch { check("cancel", error is CancellationError, "\(error)") }
check("old file survives cancelling", try Data(contentsOf: output) == Data("keep".utf8))
_ = try await converter(settings, replace: true).run()
check("replace works", try await MediaInfo.read(output).duration > 19)
let left = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.contains("partial") }
check("no leftovers", left.isEmpty, "\(left)")

// MARK: Discs, with a simulated MakeMKV
print("Discs")
func title(_ id: Int, _ minutes: Double, _ segments: [Int]) -> Disc.Title {
    var t = Disc.Title(id: id)
    t.seconds = minutes * 60; t.bytes = Int64(minutes * 1e8); t.segments = segments
    return t
}
func suggested(_ name: String, _ titles: Disc.Title...) -> String {
    var d = Disc()
    d.name = name; d.titles = titles
    return "\(d.suggestion.kind == .movie ? "movie" : "show") \(d.suggestion.titles)"
}
check("disc: episodes", suggested("Show", title(0, 5, [1]), title(1, 53, [2]), title(2, 60, [3]), title(3, 56, [4])) == "show [1, 2, 3]")
check("disc: play all and duplicates", suggested("Show", title(0, 169, [2, 3, 4]), title(1, 53, [2]), title(2, 60, [3]), title(3, 56, [4]), title(4, 56, [4])) == "show [1, 2, 3]")
check("disc: movie with extras", suggested("Movie", title(0, 122, [1, 2]), title(1, 45, [3]), title(2, 122, [1, 2])) == "movie [0]")
check("disc: two versions of a movie", suggested("Movie", title(0, 122, [1, 2]), title(1, 140, [1, 5, 2])) == "movie [1]")
check("disc: last episode alone", suggested("Show Season 2 Disc 4", title(0, 50, [1]), title(1, 12, [3])) == "show [0]")
check("disc: long episodes", suggested("Show: Season 1", title(0, 90, [1]), title(1, 88, [3])) == "show [0, 1]")
check("disc: empty", suggested("x") == "movie []")
for (name, volume, expected) in [
    ("Euphoria The Complete Series: Disc 1", "", "Euphoria|nil"), ("", "EUPHORIA_COMPLETE_SERIES_D1", "Euphoria|nil"), ("Some Show: Season 2 - Disc 3", "", "Some Show|2"),
    ("", "SOME_SHOW_S03_D2", "Some Show|3"), ("Suzume", "", "Suzume|nil"), ("Season of the Witch", "", "Season of the Witch|nil"), ("Blade Runner 2049 4K Ultra HD", "", "Blade Runner 2049|nil"),
    ("The Office (UK) Series 1", "", "The Office (UK)|1"), ("", "DISC_1", "Disc 1|nil"),
] {
    var d = Disc()
    d.name = name; d.volume = volume
    let got = "\(d.suggestedName)|\(d.suggestedSeason.map(String.init) ?? "nil")"
    check("disc name: \(name)\(volume)", got == expected, got)
}
check("output fields", MakeMKVOutput.fields(#"1,"a, \"b\"",,2"#) == ["1", "a, \"b\"", "", "2"])

@MainActor func part4() async throws {
    // As MakeMKV lists real discs: number, source, minutes, pieces, languages of the sound
    func listed(_ rows: [(Int, String, Double, [Int], [String])]) -> Disc {
        var d = Disc()
        d.name = "Show Season 1"
        d.titles = Disc.sorted(rows.map { id, source, minutes, segments, languages in
            var t = Disc.Title(id: id)
            (t.source, t.seconds, t.segments) = (source, minutes * 60, segments)
            t.audio = languages.map { .init(label: $0, language: $0, type: "TRUEHD-multi", rank: 1) }
            return t
        })
        return d
    }
    let files = listed([(0, "00020.mpls", 3.5, [40, 41], ["eng"]), (3, "00099.m2ts", 8.7, [99], ["eng"]), (6, "00065.m2ts", 47, [65], ["eng"]), (7, "00064.m2ts", 40.3, [64], ["eng"]), (8, "00062.m2ts", 39.2, [62], ["eng"]), (9, "00063.m2ts", 35.7, [63], ["eng"])])
    check("episodes that are listed backwards", files.titles.map(\.id) == [8, 9, 7, 6, 0, 3], "\(files.titles.map(\.id))")
    let all = ["eng", "fra", "deu"]
    let copies = listed([(0, "00852.mpls", 64, [15], ["eng"]), (1, "00851.mpls", 65.7, [14], ["eng"]), (2, "00802.mpls", 64, [15], all), (3, "00801.mpls", 65.7, [14], all), (4, "00203.mpls", 33.2, [63], ["eng"]), (17, "00014.m2ts", 65.7, [14], all), (18, "00015.m2ts", 64, [15], all)])
    check("copies: the one with all languages", copies.suggestion.titles == [3, 2], "\(copies.suggestion.titles)")
    check("copies stay together, extras last", copies.titles.map(\.id) == [3, 17, 1, 2, 18, 0, 4], "\(copies.titles.map(\.id))")
    let swapped = listed([(1, "00801.mpls", 53, [1216], ["eng"]), (2, "00802.mpls", 60, [1156], ["eng"])])
    check("playlists count more than pieces", swapped.titles.map(\.id) == [1, 2])
    let mixed = listed([(1, "00900.mpls", 53, [11], ["eng"]), (2, "00010.m2ts", 60, [10], ["eng"])])
    check("playlists and files mixed: by pieces", mixed.titles.map(\.id) == [2, 1])
    let dvd = listed([(0, "2", 45, [1, 2], ["eng"]), (1, "1", 50, [1, 2], ["eng"])])
    check("DVD keeps its order and both episodes", dvd.titles.map(\.id) == [0, 1] && dvd.suggestion.titles == [0, 1], "\(dvd.suggestion.titles)")
}
try await part4()

let discVideo = file("disc.mkv"), fake = file("makemkvcon"), mode = file("mode"), calls = file("calls")
try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=24:duration=3", "-f", "lavfi", "-i", "sine=duration=3", "-c:v", "libx264", "-c:a", "ac3", discVideo.path]) { _ in }
// Prints what the real tool prints, taken from a series on Blu-ray
try """
    #!/bin/bash
    mode=$(cat "\(mode.path)"); echo "$*" >> "\(calls.path)"
    echo 'MSG:1005,0,1,"MakeMKV v2 started","%1 started","MakeMKV v2"'
    echo 'PRGT:5018,0,"Scanning CD-ROM devices"'
    if [ $mode = starting ]; then echo info > "\(mode.path)"; echo 'DRV:0,256,999,0,"","",""'; echo 'MSG:5010,0,0,"Failed to open disc","Failed to open disc"'; echo 'TCOUNT:0'; exit 0; fi
    if [ $mode = hanging ]; then trap '' TERM; while true; do sleep 1; done; fi
    volume=SHOW_D1; [ $mode = other ] && volume=OTHER
    echo "DRV:0,2,999,12,\\"BD-RE\\",\\"$volume\\",\\"/dev/rdisk2\\""
    if [ $mode = unreadable ]; then echo 'MSG:4001,0,0,"The disc is scratched","x"'; echo 'TCOUNT:0'; exit 0; fi
    echo 'PRGT:3404,0,"Opening Blu-ray disc"'; echo 'PRGV:0,32768,65536'
    # A disc with an episode twice: the first one is dropped at the end, and the second one gets its number
    [ $mode = twice ] && echo 'MSG:3307,0,2,"File 00901.mpls was added as title #1","x","00901.mpls","1"'
    playlist=00801; [ $mode = otherlist ] && playlist=00055
    echo "MSG:3307,0,2,\\"File $playlist.mpls was added as title #1\\",\\"x\\",\\"$playlist.mpls\\",\\"1\\""
    [ $mode = twice ] && echo 'MSG:3309,0,2,"Title 00901.mpls is equal to title 00801.mpls and was skipped","x","00901.mpls","00801.mpls"'
    for last; do :; done
    if [ -d "$last" ]; then
        echo 'PRGT:5024,0,"Saving all titles to MKV files"'; echo 'PRGV:0,16384,65536'
        cp "\(discVideo.path)" "$last/Show_t01.mkv"
        [ $mode = slow ] && exec sleep 30
        [ $mode = broken ] && echo 'MSG:2003,0,3,"Error while reading","x"' && echo 'MSG:5037,0,2,"Copy complete. 0 titles saved, 1 failed.","x","0","1"' && exit 0
        echo 'MSG:5005,128,1,"1 titles saved","%1 titles saved","1"'; echo 'MSG:5036,260,1,"Copy complete. 1 titles saved.","Copy complete. %1 titles saved.","1"'
        exit 0
    fi
    cat <<'END'
    CINFO:2,0,"Some Show The Complete Series: Disc 1"
    CINFO:32,0,"SHOW_D1"
    TINFO:1,8,0,"8"
    TINFO:1,9,0,"0:53:39"
    TINFO:1,11,0,"13370456064"
    TINFO:1,16,0,"00801.mpls"
    TINFO:1,26,0,"1156,1160-1162"
    SINFO:1,0,5,0,"V_MPEG4/ISO/AVC"
    SINFO:1,0,19,0,"1920x1080"
    SINFO:1,1,3,0,"eng"
    SINFO:1,1,4,0,"English"
    SINFO:1,1,14,0,"6"
    SINFO:1,1,5,0,"A_DTS"
    SINFO:1,1,6,0,"DTS-HD MA"
    SINFO:1,1,22,0,"1024"
    SINFO:1,1,40,0,"5.1(side)"
    SINFO:1,2,4,0,"English"
    SINFO:1,2,5,0,"A_DTS"
    SINFO:1,2,6,0,"DTS"
    SINFO:1,2,22,0,"2304"
    SINFO:1,5,3,0,"eng"
    SINFO:1,5,4,0,"English"
    SINFO:1,5,5,0,"A_AC3"
    SINFO:1,5,6,0,"DD"
    SINFO:1,5,14,0,"2"
    SINFO:1,5,40,0,"2.0"
    SINFO:1,6,3,0,"deu"
    SINFO:1,6,4,0,"German"
    SINFO:1,6,5,0,"A_AC3"
    SINFO:1,6,6,0,"DD"
    SINFO:1,6,14,0,"6"
    SINFO:1,6,40,0,"5.1(side)"
    SINFO:1,3,4,0,"English"
    SINFO:1,3,5,0,"S_HDMV/PGS"
    SINFO:1,4,4,0,"English"
    SINFO:1,4,5,0,"S_HDMV/PGS"
    END
    """.write(to: fake, atomically: true, encoding: .utf8)
try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
func use(_ m: String) throws { try m.write(to: mode, atomically: true, encoding: .utf8) }
var makeMKV = MakeMKV(tool: fake)
makeMKV.retryDelay = 0.1
try use("starting")
let disc = try await makeMKV.read("disk2") { _ in }
check("disc read after the drive started", disc.titles.count == 1 && disc.volume == "SHOW_D1" && disc.suggestedName == "Some Show", "\(disc)")
var episodeTitle = disc.titles[0]
check("disc title", episodeTitle.seconds == 3219 && episodeTitle.bytes == 13_370_456_064 && episodeTitle.chapters == 8 && episodeTitle.segments == [1156, 1160, 1161, 1162] && episodeTitle.quality == "1080p")
check("disc tracks", episodeTitle.audio.map(\.label) == ["English DTS-HD MA 5.1", "English DD 2.0", "German DD 5.1"] && episodeTitle.bestAudio?.type == "DTSHDMA-multi" && episodeTitle.subtitles == ["English"], "\(episodeTitle.audio)")
let profile = MakeMKV.profile(for: episodeTitle) ?? ""
check("rip profile", (try? XMLDocument(xmlString: profile)) != nil && profile.contains("input=\"AC3-stereo\"><output outputSettingsName=\"copy\" defaultSelection=\"$app_DefaultSelectionString,-sel:audio\"") && !profile.contains("DTSHDMA") && !profile.contains("AC3-multi"), profile)
var noEnglish = episodeTitle
noEnglish.audio.removeAll { $0.language == "eng" }
check("rip without English audio", MakeMKV.profile(for: noEnglish) == nil && MakeMKV.profile(for: noEnglish, languages: ["deu"]) == nil)
@MainActor func part5() async throws {
    /// The selection for a format in a profile
    func rule(_ profile: String?, _ format: String) -> String? {
        profile.flatMap { $0.components(separatedBy: "input=\"\(format)\"").dropFirst().first?.components(separatedBy: "defaultSelection=\"$app_DefaultSelectionString,-sel:audio").dropFirst().first?.components(separatedBy: "\"").first }
    }
    // As on Euphoria S1 D2, and with a second German track
    func track(_ language: String, _ type: String, _ rank: Int) -> Disc.Audio { .init(label: "\(language) \(type)", language: language, type: type, rank: rank) }
    var title = episodeTitle
    title.audio = [track("eng", "DTSHDMA-multi", 9), track("eng", "DTS-multi", 5), track("fra", "AC3-multi", 4), track("deu", "AC3-multi", 4)]
    let german = MakeMKV.profile(for: title, languages: ["deu", "ita"])
    check("English and German profile", german.map { (try? XMLDocument(xmlString: $0)) != nil } == true && rule(german, "default") == ",+sel:(audio&amp;(eng|deu)),-sel:core" && rule(german, "DTS-multi") == "" && rule(german, "AC3-multi") == nil, german ?? "")
    check("names of the tracks", title.ripped(with: ["deu", "ita"]).map(\.language) == ["eng", "deu"] && title.ripped(with: []).map(\.language) == ["eng"])
    title.audio = [track("eng", "AC3-multi", 4), track("eng", "LPCM-stereo", 9), track("deu", "DTSHDMA-multi", 9), track("deu", "AC3-multi", 4), track("deu", "LPCM-stereo", 3), track("fra", "AC3-multi", 4)]
    let mixed = MakeMKV.profile(for: title, languages: ["deu", "fra"])
    check("a format that is best for one language only", rule(mixed, "AC3-multi") == ",+sel:(audio&amp;fra),-sel:core" && rule(mixed, "LPCM-stereo") == ",+sel:(audio&amp;eng),-sel:core" && mixed!.contains("input=\"LPCM-stereo\"><output outputSettingsName=\"lpcm\"") && rule(mixed, "DTSHDMA-multi") == nil, mixed ?? "")
    var both = disc; both.titles[0].audio = title.audio
    check("languages of the disc", both.otherLanguages == ["deu", "fra"] && Disc.name(ofLanguage: "deu") == "German")
}
try await part5()
try use("unreadable")
await fails("disc unreadable", containing: "scratched") { _ = try await makeMKV.read("disk2") { _ in } }

episodeTitle.seconds = 3; episodeTitle.bytes = 1000
var episodeSettings = JobSettings()
episodeSettings.kind = .tvShow; episodeSettings.series = "Some Show (2019)"; episodeSettings.episodeTitle = "Pilot"
let rips = file("rips"), ripTarget = MakeMKV.target(for: episodeSettings, in: rips, useSeasonFolders: true)
check("rip name", ripTarget.path.hasSuffix("rips/Some Show (2019)/Season 01/Some Show (2019) - S01E01 - Pilot.mkv"), ripTarget.path)
func rip(_ m: String) async throws -> MakeMKV.Rip { try use(m); return try await makeMKV.rip(episodeTitle, of: disc, in: "disk2", to: ripTarget) { _ in } }
await fails("rip: other disc", containing: "Another disc") { _ = try await rip("other") }
await fails("rip: other titles", containing: "Another disc") { _ = try await rip("otherlist") }
await fails("rip: read error", containing: "Error while reading") { _ = try await rip("broken") }
makeMKV.patience = 1
await fails("rip: MakeMKV hangs", containing: "did not respond") { _ = try await rip("hanging") }
makeMKV.patience = 180
let slow = Task { try await rip("slow") }
try await Task.sleep(for: .seconds(1))
slow.cancel()
check("rip cancelled", await { if case .failure(let e) = await slow.result { e is CancellationError } else { false } }())
check("nothing is left behind", !fm.fileExists(atPath: rips.path))
let ripped = try await rip("info")
check("rip", ripped.isComplete && ripped.warning == nil && fm.contentsEqual(atPath: ripped.file.path, andPath: discVideo.path), ripped.warning ?? "")
check("rip: only the file remains", try fm.contentsOfDirectory(atPath: ripTarget.deletingLastPathComponent().path) == [ripTarget.lastPathComponent])
check("rip: same title numbers", try String(contentsOf: calls, encoding: .utf8).split(separator: "\n").allSatisfy { $0.contains("--minlength=120") })
try fm.removeItem(at: ripTarget)
try use("fine")
let withoutGerman = try await makeMKV.rip(episodeTitle, of: disc, in: "disk2", to: ripTarget, languages: ["deu"]) { _ in }
check("rip: missing language is reported", withoutGerman.warning == "German audio is missing in the file.", withoutGerman.warning ?? "-")
try fm.removeItem(at: ripTarget)
check("rip: episode twice on the disc", try await rip("twice").isComplete)
await fails("rip: file exists", containing: "already exists") { _ = try await rip("info") }
try fm.removeItem(at: ripTarget)
episodeTitle.seconds = 3219
let cutOff = try await rip("info")
check("rip: too short", !cutOff.isComplete && cutOff.warning?.contains("53:39") == true, cutOff.warning ?? "")
check("rip: space", MakeMKV.missingSpace(for: [title(0, 1e7, [])], in: rips) != nil && MakeMKV.missingSpace(for: [title(0, 0, [])], in: rips) == nil)

// MARK: Lengths of episodes
print("Episode lengths")
@MainActor func part6() async throws {
    // Real season on two discs. The second one is only found because it fits to the minute.
    let real = [1: 54, 2: 61, 3: 57, 4: 56, 5: 53, 6: 51, 7: 60, 8: 65], second = [3321.0, 3169, 3017]
    for start in [1, 3, 5, 7] {
        let result = EpisodeLengths.compare(second, numbers: Array(start..<(start + 3)), minutes: real)
        check("second disc from episode \(start)", result == .better([4, 5, 6]), "\(result)")
    }
    check("second disc with the right numbers", EpisodeLengths.compare(second, numbers: [4, 5, 6], minutes: real) == .fits)
    // The first three are real, the others are made up
    let season = [1: 54, 2: 61, 3: 57, 4: 49, 5: 65, 6: 52], disc = [3219.0, 3605, 3397]
    func c(_ t: [Double], _ n: [Int], _ m: [Int: Int]) -> EpisodeLengths.Result { EpisodeLengths.compare(t, numbers: n, minutes: m) }
    check("right numbers", c(disc, [1, 2, 3], season) == .fits, "\(c(disc, [1, 2, 3], season))")
    check("wrong first episode", c(disc, [4, 5, 6], season) == .better([1, 2, 3]), "\(c(disc, [4, 5, 6], season))")
    check("episode beyond the season", c(disc, [5, 6, 7], season) == .better([1, 2, 3]), "\(c(disc, [5, 6, 7], season))")
    check("wrong order", c([3219, 3397, 3605], [1, 2, 3], season) == .better([1, 3, 2]), "\(c([3219, 3397, 3605], [1, 2, 3], season))")
    for offset in [-3, 4, 8] { check("all off by \(offset) minutes", c(disc, [1, 2, 3], season.mapValues { $0 + offset }) == .fits, "\(c(disc, [1, 2, 3], season.mapValues { $0 + offset }))") }
    let same = Dictionary(uniqueKeysWithValues: (1...12).map { ($0, 24) })
    check("same lengths", c([1421, 1420, 1422, 1421], [5, 6, 7, 8], same) == .unclear)
    check("one episode", c([3895], [4], season) == .better([5]) && c([3895], [5], season) == .fits, "\(c([3895], [4], season)) \(c([3895], [5], season))")
    check("two similar episodes", c([3219, 3230, 3605], [1, 2, 3], [1: 54, 2: 54, 3: 61]) == .unclear)
    check("other series", c([1300, 2800, 1500], [1, 2, 3], season) == .different, "\(c([1300, 2800, 1500], [1, 2, 3], season))")
    check("no lengths", c(disc, [1, 2, 3], [1: 0, 2: 0, 3: 0]) == .unknown && c(disc, [1, 2, 3], [1: 54, 2: 0, 3: 57]) == .unknown && c([], [], season) == .unknown)
    let many = [50, 59, 47, 62, 53, 66, 44, 56], t = many.map { Double($0) * 60 - 20 }
    let long = Dictionary(uniqueKeysWithValues: many.enumerated().map { ($0 + 1, $1) })
    check("eight episodes", c(t, Array(1...8), long) == .fits && c([t[1], t[0]] + t[2...], Array(1...8), long) == .better([2, 1, 3, 4, 5, 6, 7, 8]))
    check("marked titles", EpisodeLengths.outliers(disc, numbers: [1, 2, 3], minutes: season).isEmpty && EpisodeLengths.outliers(disc, numbers: [1, 4, 3], minutes: season) == [1]
        && EpisodeLengths.outliers([3219], numbers: [2], minutes: season) == [0])
}
try await part6()

// MARK: Files with the number of another episode
@MainActor func part7() async throws {
    let season = [1: 54, 2: 61, 3: 57, 4: 49, 5: 65, 6: 52]
    func o(_ files: [(Int, Double)], _ m: [Int: Int]) -> [[Int]] { EpisodeLengths.others(files.map { (number: $0.0, seconds: $0.1 * 60) }, minutes: m) }
    check("file: right number", o([(1, 53.6)], season) == [[]] && o([(1, 53.6), (2, 60.1), (3, 56.6)], season) == [[], [], []])
    check("file: wrong number", o([(4, 64.4)], season) == [[5]], "\(o([(4, 64.4)], season))")
    check("file: two possible numbers", o([(5, 52.8)], season) == [[1, 6]], "\(o([(5, 52.8)], season))")
    check("file: number beyond the season", o([(9, 48.6)], season) == [[4]], "\(o([(9, 48.6)], season))")
    check("file: MKV and MP4 count once", o([(1, 60.4), (1, 60.41)], [1: 54, 2: 61]) == [[2], [2]], "\(o([(1, 60.4), (1, 60.41)], [1: 54, 2: 61]))")
    check("file: the same episode twice", o([(1, 60.3), (2, 60.4), (3, 56.6), (4, 48.7)], season) == [[2], [], [], []], "\(o([(1, 60.3), (2, 60.4), (3, 56.6), (4, 48.7)], season))")
    check("files: order", o([(1, 53.6), (2, 56.6), (3, 60.2)], season) == [[], [3], [2]], "\(o([(1, 53.6), (2, 56.6), (3, 60.2)], season))")
    check("files: TMDB is off by 8 minutes", o([(1, 45.6), (2, 52.1), (3, 48.6)], season) == [[], [], []], "\(o([(1, 45.6), (2, 52.1), (3, 48.6)], season))")
    check("files: tests and unknown lengths", o([(5, 1)], season) == [[]] && o([(2, 53)], [1: 54, 2: 0]) == [[]] && o([(1, 50)], [:]) == [[]] && o([], season).isEmpty)
    check("files: all the same length", o([(1, 23.7), (7, 23.7)], Dictionary(uniqueKeysWithValues: (1...12).map { ($0, 24) })) == [[], []])
    check("suggestion as text", EpisodeLengths.text([2]) == "The length fits episode 2 better" && EpisodeLengths.text([2, 5]) == "The length fits episodes 2 or 5 better")
}
try await part7()

// MARK: Names of finished files
print("Renaming")
@MainActor func part8() async throws {
    func s(_ series: String, _ season: Int, _ episode: Int, _ title: String = "") -> JobSettings {
        var s = JobSettings()
        (s.kind, s.series, s.season, s.episode, s.episodeTitle) = (.tvShow, series, season, episode, title)
        return s
    }
    func n(_ name: String, _ s: JobSettings) -> String? { Renaming.name(for: URL(fileURLWithPath: "/x/\(name)"), s) }
    var film = JobSettings()
    (film.title, film.year) = ("Suzume", "2022")
    for (name, settings, expected) in [
        ("A - S03E01 - Old.mp4", s("A", 3, 2, "New"), "A - S03E02 - New"), ("A - S03E02 - New.mp4", s("A", 3, 2, "New"), nil), ("A (2011) - S01E01.mp4", s("A", 1, 1, "Pilot"), "A (2011) - S01E01 - Pilot"),
        ("A - S01E01 - Old - 1080p.mp4", s("A (2011)", 1, 1, "New"), "A - S01E01 - New - 1080p"), ("A - S01E01 - What If.mp4", s("A", 1, 1, "What/If?"), nil), ("A - S01E01.mkv", s("A", 1, 2), nil),
        ("A - S01E01 (test 60 s).mp4", s("A", 1, 2), nil), ("title_t00.mp4", film, "Suzume (2022)"), ("Suzume (2022).mp4", film, nil), ("A - S01E01.mp4", s("", 1, 2), nil),
    ] as [(String, JobSettings, String?)] { check("name for \(name)", n(name, settings) == expected, n(name, settings) ?? "nil") }

    let folder = file("names")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    func at(_ name: String) -> URL { folder.appendingPathComponent(name) }
    func put(_ names: String...) throws { for n in names { try Data(n.utf8).write(to: at(n)) } }
    func text(_ name: String) -> String? { try? String(contentsOf: at(name), encoding: .utf8) }
    try put("A - S01E01.mp4", "A - S01E01.en.srt", "A - S01E02.mp4", "A - S01E02.en.srt", "A - S01E03.mp4", "A - S01E04.mp4", "A - S01E04.mkv", "A - S01E04.srt", "b - S01E01.mp4")
    let swap = [Renaming.suggestion(for: at("A - S01E01.mp4"), s("A", 1, 2))!, Renaming.suggestion(for: at("A - S01E02.mp4"), s("A", 1, 1))!]
    check("subtitles belong to it", swap[0].others.map(\.to.lastPathComponent) == ["A - S01E02.en.srt"], "\(swap[0].others)")
    let swapped = Renaming.run(swap)
    check("two files swap their names", swapped.errors.isEmpty && swapped.done.count == 2 && text("A - S01E01.mp4") == "A - S01E02.mp4" && text("A - S01E02.mp4") == "A - S01E01.mp4" && text("A - S01E02.en.srt") == "A - S01E01.en.srt" && text("A - S01E01.en.srt") == "A - S01E02.en.srt", "\(swapped)")
    let back = Renaming.run(swapped.done.reversed().map(\.reversed))
    check("renaming is undone", back.errors.isEmpty && ["A - S01E01.mp4", "A - S01E01.en.srt", "A - S01E02.mp4", "A - S01E02.en.srt"].allSatisfy { text($0) == $0 }, "\(back)")
    let taken = Renaming.run([Renaming.suggestion(for: at("A - S01E03.mp4"), s("A", 1, 1))!])
    check("no file is replaced", taken.done.isEmpty && taken.errors.count == 1 && text("A - S01E01.mp4") == "A - S01E01.mp4" && text("A - S01E03.mp4") == "A - S01E03.mp4")
    // A chain: 1 to 2, 2 to 3, 3 is taken by a file that stays
    let chain = Renaming.run([Renaming.suggestion(for: at("A - S01E01.mp4"), s("A", 1, 2))!, Renaming.suggestion(for: at("A - S01E02.mp4"), s("A", 1, 3))!])
    check("a chain that is blocked", chain.done.isEmpty && chain.errors.count == 2 && text("A - S01E01.mp4") == "A - S01E01.mp4" && text("A - S01E02.mp4") == "A - S01E02.mp4", "\(chain)")
    let circle = Renaming.run([(1, 2), (2, 3), (3, 1)].map { Renaming.suggestion(for: at("A - S01E0\($0.0).mp4"), s("A", 1, $0.1))! })
    check("three files in a circle", circle.errors.isEmpty && text("A - S01E01.mp4") == "A - S01E03.mp4" && text("A - S01E02.mp4") == "A - S01E01.mp4" && text("A - S01E03.mp4") == "A - S01E02.mp4" && text("A - S01E03.en.srt") == "A - S01E02.en.srt", "\(circle)")
    check("subtitles of another video stay", Renaming.suggestion(for: at("A - S01E04.mp4"), s("A", 1, 5))!.others.isEmpty)
    let upper = Renaming.run([Renaming(file: .init(from: at("b - S01E01.mp4"), to: at("B - S01E01.mp4")), others: [], isUnsure: false)])
    check("only upper case", try upper.errors.isEmpty && fm.contentsOfDirectory(atPath: folder.path).contains("B - S01E01.mp4"), "\(upper)")
    check("nothing is left aside", try fm.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasSuffix(".renaming") })
    check("a film with another title is unsure", Renaming.suggestion(for: at("title_t00.mp4"), film)!.isUnsure && !swap[0].isUnsure)
}
try await part8()

// MARK: Damaged files
print("Damage")
@MainActor func part9() async throws {
    let video = file("big.bin"), saved = file("sums.json"), size = 40 << 20
    try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 7) }).write(to: video)
    let day = Date(timeIntervalSince1970: 1_700_000_000)
    func touch(_ date: Date) throws { try fm.setAttributes([.modificationDate: date], ofItemAtPath: video.path) }
    /// Changes one byte without changing the date
    func flip(_ place: Int) throws {
        let date = try fm.attributesOfItem(atPath: video.path)[.modificationDate] as! Date
        let handle = try FileHandle(forUpdating: video)
        try handle.seek(toOffset: UInt64(place))
        let byte = try handle.read(upToCount: 1)![0]
        try handle.seek(toOffset: UInt64(place))
        try handle.write(contentsOf: Data([byte ^ 1]))
        try handle.close()
        try touch(date)
    }
    try touch(day)
    var sums = DamageCheck(saved)
    check("damage: first time", try await sums.check(video, full: false) == .new)
    check("damage: unchanged, first full check", try await sums.check(video, full: true) == .same)
    // Read again from the disk
    await sums.save()
    sums = DamageCheck(saved)
    check("damage: still known", try await sums.check(video, full: true) == .same)
    let between = 300 << 10  // not in one of the samples
    try flip(between)
    let quick = try await sums.check(video, full: false), all = try await sums.check(video, full: true)
    check("damage: one byte is only found by the full check", quick == .same && all == .damaged, "\(quick) \(all)")
    check("damage: found again", try await sums.check(video, full: true) == .damaged)
    try flip(between)
    check("damage: repaired", try await sums.check(video, full: true) == .same)
    try flip(size - 5)
    check("damage: found by the quick check", try await sums.check(video, full: false) == .damaged)
    try flip(size - 5)
    // Records of older versions with SHA-256
    var text = try JSONDecoder().decode([String: DamageCheck.Record].self, from: Data(contentsOf: saved))
    text[video.path]!.all = Data(SHA256.hash(data: try Data(contentsOf: video)))
    try JSONEncoder().encode(text).write(to: saved)
    let older = DamageCheck(saved)
    try flip(between)
    check("damage: found with an old checksum", try await older.check(video, full: true) == .damaged)
    try flip(between)
    check("damage: old checksum is still right", try await older.check(video, full: true) == .same)
    let renewed = try JSONDecoder().decode([String: DamageCheck.Record].self, from: Data(contentsOf: saved))
    check("damage: and is replaced", renewed[video.path]?.all?.count == 16)
    try flip(9)
    try touch(day + 100)
    check("damage: an edited file is only changed", try await sums.check(video, full: true) == .changed)
    check("damage: known from now on", try await sums.check(video, full: true) == .same)
    let recent = await sums.checked([video], since: .now - 60), old = await sums.checked([video], since: .now + 60)
    check("damage: recently checked", recent == [video] && old.isEmpty)
    let order = await sums.sorted([video, file("never.mkv")]).map(\.lastPathComponent)
    check("damage: unchecked files first", order == ["never.mkv", "big.bin"], "\(order)")
    let moved = file("moved.bin")
    try fm.moveItem(at: video, to: moved)
    await sums.move([.init(from: video, to: moved)])
    check("damage: renamed file is known", try await sums.check(moved, full: true) == .same)
    try fm.setAttributes([.modificationDate: day], ofItemAtPath: moved.path)
    let handle = try FileHandle(forWritingTo: moved)
    try handle.truncate(atOffset: 1000)
    try handle.close()
    check("damage: cut off", try await sums.check(moved, full: false) == .changed)
    await fails("damage: no file", containing: "not found") { _ = try await sums.check(file("never.mkv"), full: false) }
}
try await part9()

// MARK: Checksums inside the MP4
print("Stored checksums")
try await checkStoredHashes(output, source: source.url, in: file("hash"))
print("dovi_tool")
try await checkDoviTool(in: file("dovi"))
print("Checksums in MKVs")
try await checkMKVs(in: file("mkv"))
try await checkMKVDetails(in: file("details"))
try await checkReload(in: file("reload"))
try await checkEarlier(in: file("earlier"))
try await checkRepair(in: file("repair"))
try await checkScenes(in: file("scenes"))
try await checkLists(in: file("lists"))
try await checkUpdate(in: file("update"))
try await checkEditions(in: file("editions"))
try await checkBrowse(in: file("browse"))
try await checkMKVReader(source.url, "source of a conversion")

// MARK: Installed programs
print("Programs")
@MainActor func part10() async throws {
    func tool(_ name: String, _ text: String) throws -> URL {
        let url = file(name)
        try "#!/bin/sh\n\(text)\n".write(to: url, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
    let good = try tool("good", "echo 'ffmpeg version 9.0.1 Copyright'"), broken = try tool("broken", "echo 'Library not loaded: libx265' >&2; exit 134")
    let found = await ToolStatus.ffmpeg { _ in good }, half = await ToolStatus.ffmpeg { $0 == "ffprobe" ? good : nil }, bad = await ToolStatus.ffmpeg { _ in broken }
    check("ffmpeg found", found.state == .found(version: "9.0.1") && found.path == good.path, "\(found)")
    check("only ffprobe there", half.state == .missing && half.name == "ffmpeg", "\(half)")
    check("ffmpeg does not start", { if case .broken(let text) = bad.state { text.contains("libx265") } else { false } }(), "\(bad)")
    check("commands to install", ToolStatus.commands(for: [.init(name: "ffprobe", state: .missing, path: ""), .init(name: "MakeMKV", state: .missing, path: ""), .init(name: "MKVToolNix", state: .missing, path: "")]) == ["brew install ffmpeg mkvtoolnix"])
    let cellar = ToolStatus(name: "ffmpeg", state: .broken("x"), path: "/nowhere/Cellar/ffmpeg-full/9.1/bin/ffmpeg")
    check("command to repair", ToolStatus.commands(for: [cellar, .init(name: "MKVToolNix", state: .missing, path: "")]) == ["brew install mkvtoolnix", "brew reinstall ffmpeg-full"])
    check("no command when all work", ToolStatus.commands(for: [found, .init(name: "MakeMKV", state: .missing, path: "")]).isEmpty)
    check("installed ffmpeg", await ToolStatus.ffmpeg().works)
    let app = file("MakeMKV.app"), contents = app.appendingPathComponent("Contents")
    try fm.createDirectory(at: contents, withIntermediateDirectories: true)
    try (["CFBundleShortVersionString": "v2.1.0"] as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"))
    let makeMKV = ToolStatus.makeMKV(at: contents.appendingPathComponent("MacOS/makemkvcon"))
    check("MakeMKV version", makeMKV.state == .found(version: "2.1.0") && makeMKV.path == app.path, "\(makeMKV)")
    check("MakeMKV missing", !ToolStatus.makeMKV(at: nil).works)
}
try await part10()

// MARK: Subtitle editor
print("Checked subtitles")
let sample = "1\n00:00:01,000 --> 00:00:03,500\nTwo\nlines\n\n2\n01:02:03,004 --> 01:02:04,000\nEnd\n"
check("SRT round trip", SRT.write(SRT.parse(sample)) == sample, SRT.write(SRT.parse(sample)))
var cues = SRT.parse(sample)
cues[0].text = "  \n"
check("empty subtitles left out", SRT.write(cues).hasPrefix("1\n01:02:03,004"))
cues[0].text = "A\n\nB"
check("no empty lines inside", SRT.write(cues, limit: 60) == "1\n00:00:01,000 --> 00:00:03,500\nA\nB\n")
let store = SubtitleStore(video: source.url, root: file("store"))
try await SubtitleReader.check(source.subtitles, of: source, store: store) { _ in }
var checked = store.load(track: 0) ?? []
check("read into the store", checked.map(\.text) == ["Hello"], "\(checked)")
let version = store.folder.appendingPathComponent("track-0.version")
try fm.removeItem(at: version)
check("old reading without corrections is not used", store.load(track: 0) == nil)
checked[0].text = "Corrected"
try store.save(checked, track: 0)
check("old reading with corrections is kept", store.load(track: 0)?.first?.text == "Corrected")
let edited = try await Converter(info: source, settings: settings, outputFolder: dir, replaceExisting: true, checkedSubtitles: [0: store.load(track: 0)!]) { _ in }.run().file
let text = try await ProcessRunner.output(Tools.locate("ffmpeg"), ["-v", "error", "-i", edited.path, "-map", "0:s:0", "-f", "srt", "-"])
check("correction is in the MP4", text.contains("Corrected") && !text.contains("Hello"), text)
SubtitleStore.removeOld(root: file("store"))
check("new corrections are kept", store.load(track: 0) != nil)
SubtitleStore.removeOld(root: file("store"), days: -1)
check("old corrections are removed", store.load(track: 0) == nil)

// MARK: Chapters of a long file with subtitles
print("Chapters")
@MainActor func part11() async throws {
    let starts = [0.0, 122.998, 214.756, 617.575, 1187.061, 1422.338], length = 5000.0
    var meta = ";FFMETADATA1\n"
    for (n, s) in starts.enumerated() {
        meta += "[CHAPTER]\nTIMEBASE=1/1000\nSTART=\(Int((s * 1000).rounded()))\nEND=\(Int(((n + 1 < starts.count ? starts[n + 1] : length) * 1000).rounded()))\ntitle=Part \(n + 1)\n"
    }
    try meta.write(to: file("chapters.txt"), atomically: true, encoding: .utf8)
    try "1\n00:00:05,000 --> 00:00:07,000\nA\n\n2\n01:20:05,000 --> 01:20:07,000\nB\n".write(to: file("long.srt"), atomically: true, encoding: .utf8)
    try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", "color=s=64x64:r=1:d=5000", "-f", "lavfi", "-i", "anullsrc=r=48000:d=5000", "-i", file("long.srt").path, "-i", file("chapters.txt").path, "-map", "0:v", "-map", "1:a", "-map", "2:s", "-map_chapters", "3", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "flac", "-metadata:s:s:0", "language=eng", file("long.mkv").path]) { _ in }
    let info = try await MediaInfo.read(file("long.mkv"))
    var s = JobSettings.suggested(for: info); s.title = "Long chapters"
    let mp4 = try await Converter(info: info, settings: s, outputFolder: dir, replaceExisting: true) { _ in }.run().file
    let asset = AVURLAsset(url: mp4)
    let locale = try await asset.load(.availableChapterLocales).first ?? Locale(identifier: "und")
    let groups = try await asset.loadChapterMetadataGroups(withTitleLocale: locale, containingItemsWithCommonKeys: [])
    var found: [String] = []
    for g in groups { for m in g.items { if let t = try await m.load(.stringValue) { found.append(String(format: "%@ %.2f", t, g.timeRange.start.seconds)) } } }
    check("all chapters in Apple's player", found == starts.enumerated().map { String(format: "Part %d %.2f", $0 + 1, $1) }, "\(found)")
    let last = try await ProcessRunner.output(Tools.locate("ffmpeg"), ["-v", "error", "-i", mp4.path, "-map", "0:s:0", "-f", "srt", "-"])
    check("good chapters are left alone", await ChapterRepair.needed(for: mp4) == nil)

    // As written by the old version
    func read(_ u: URL) async throws -> String {
        try await ProcessRunner.output(Tools.locate("ffmpeg"), ["-v", "error", "-i", u.path, "-map", "0:v", "-map", "0:a", "-map", "0:s", "-c", "copy", "-f", "framemd5", "-"])
    }
    for (label, more) in [("index first", ["-movflags", "+faststart"]), ("index last", [])] {
        let old = file("old.mp4")
        try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "fatal", "-y", "-i", file("long.mkv").path, "-map", "0:v", "-map", "0:a", "-map", "0:s", "-c:v", "copy", "-c:a", "alac", "-c:s", "mov_text", "-metadata:s:a:0", "title=DTS-HD MA 5.1"] + more + [old.path]) { _ in }
        func chapters() async throws -> [String] {
            let asset = AVURLAsset(url: old)
            var found: [String] = []
            for g in try await asset.loadChapterMetadataGroups(withTitleLocale: asset.load(.availableChapterLocales)[0], containingItemsWithCommonKeys: []) {
                for m in g.items { if let t = try await m.load(.stringValue) { found.append(String(format: "%@ %.2f", t, g.timeRange.start.seconds)) } }
            }
            return found
        }
        let right = starts.enumerated().map { String(format: "Part %d %.2f", $0 + 1, $1) }
        let wrong = try await chapters(), packets = try await read(old), bytes = try Data(contentsOf: old)
        check("\(label): broken chapters are found", await ChapterRepair.needed(for: old)?.map(\.title) == ["Part 1", "Part 2", "Part 3", "Part 4", "Part 5", "Part 6"] && wrong != right, "\(wrong)")
        _ = try await AudioNames.fix(MediaInfo.read(old))
        let renamed = try Data(contentsOf: old)
        _ = try await Metadata.update(old, [])
        let now = try await chapters(), after = try await read(old), new = try Data(contentsOf: old)
        check("\(label): chapters repaired", now == right, "\(now)")
        check("\(label): video, audio and subtitles unchanged", after == packets)
        check("\(label): existing data stays in place", bytes.count < new.count && differences(renamed, new) == 4)
        check("\(label): nothing left to repair", await ChapterRepair.needed(for: old) == nil)
        let ff = try await ProcessRunner.output(Tools.locate("ffprobe"), ["-v", "error", "-show_entries", "chapter=start_time:format_tags=title:stream_tags=name", "-of", "csv=p=0", old.path])
        check("\(label): same chapters in ffmpeg, name still right", ff.contains("1422.338") && ff.contains("ALAC") && !ff.contains("DTS"), ff)
        // Can still be renamed afterwards, and an error leaves the file as it was
        try bytes.write(to: old)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: old.path)
        await fails("\(label): write-protected", containing: "permission") { _ = try await Metadata.update(old, []) }
        check("\(label): write-protected file unchanged", try Data(contentsOf: old) == bytes)
        try fm.removeItem(at: old)
    }
    check("late subtitles keep their time", last.contains("01:20:05,000 --> 01:20:07,000"), last)
}
try await part11()

print("Drives")
@MainActor func part12() async throws {
    let gb: Int64 = 1_000_000_000
    func plan(_ original: Bool, _ output: Bool, same: Bool = true, twice: Bool = true, _ speed: Double?, free: Int64 = 400) -> Drive.Plan {
        Drive.plan(original: original, output: output, sameDrive: same, readsTwice: twice, speed: speed, size: 30 * gb, free: free * gb)
    }
    let nothing = Drive.Plan(), both = Drive.Plan(copiesOriginal: true, writesLocally: true), onlyOutput = Drive.Plan(writesLocally: true)
    check("own disk", plan(false, false, nil) == nothing)
    check("slow and fast", plan(true, true, 499) == both && plan(true, true, 500) == nothing)
    check("output on another drive of unknown speed", plan(true, true, same: false, 900) == onlyOutput && plan(false, true, same: false, nil) == onlyOutput)
    check("from a slow drive to the own disk", plan(true, false, same: false, 100) == Drive.Plan(copiesOriginal: true))
    check("read only once", plan(true, true, twice: false, 100) == onlyOutput)
    check("little space on this Mac", plan(true, true, 100, free: 50) == onlyOutput && plan(true, true, 100, free: 30) == nothing)

    let one = file("one"), two = file("two")
    do {
        let base = file("spelling"), lower = base.appendingPathComponent("movie (2020).mp4")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-i", source.url.path, "-map", "0:v", "-map", "0:a", "-c:v", "copy", "-af", "aformat=channel_layouts=5.1", "-c:a", "alac", lower.path]) { _ in }
        var s = settings; s.audioTrack = 0; s.subtitles = []
        let info = try await MediaInfo.read(lower)
        await fails("original with another spelling is not replaced", containing: "would replace the source") {
            _ = try await Converter(info: info, settings: s, outputFolder: base, replaceExisting: true, removesOriginal: true) { _ in }.run()
        }
        check("and still there", fm.fileExists(atPath: lower.path) && !Original.isSameFile(lower, source.url))
    }
    var bytes = Data(count: 20 << 20)
    try bytes.write(to: one); try bytes.write(to: two)
    check("same copy", try Drive.looksSame(one, two))
    bytes[bytes.count - 1] = 1; try bytes.write(to: two)
    check("damaged copy", try !Drive.looksSame(one, two))
    check("no Trash: deleted", Original.remove(one) { _ in throw CocoaError(.featureUnsupported) } == .deleted && !fm.fileExists(atPath: one.path))
    let refused = Original.remove(two) { _ in throw CocoaError(.fileWriteNoPermission) }
    check("other problem: kept", !refused.isRemoved && refused.text != nil && fm.fileExists(atPath: two.path))

    // A real second drive
    let image = file("disk.dmg"), mount = file("disk")
    try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["create", "-quiet", "-size", "120m", "-fs", "HFS+", "-volname", "RemuseCheck", image.path]) { _ in }
    try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image.path]) { _ in }
    var problem: Error?
    do {
        let copy = mount.appendingPathComponent("Movie_t00.mkv")
        try fm.copyItem(at: source.url, to: copy)
        check("other drive is noticed", !Drive.areSame(copy, dir) && Drive.areSame(source.url, dir) && Drive.areSame(copy, mount))
        let speed = try await Drive.speed(of: copy)
        check("speed is measured", speed > 1, "\(speed)")
        let seen = Steps()
        var s = settings; s.audioTrack = 0
        let made = try await Converter(info: MediaInfo.read(copy), settings: s, outputFolder: mount, replaceExisting: true) { seen.all.append($0) }.run()
        let left = try fm.contentsOfDirectory(atPath: mount.path).filter { $0.hasSuffix(".partial") }
        check("conversion on another drive", seen.all.contains { $0.step == "Checking drive speed" } && made.quality == first.quality && left.isEmpty, "\(made.quality) \(left)")

        // Removing originals. The Trash of this drive goes away with it.
        func convert(_ s: JobSettings, removes: Bool = true, speed: Double? = nil) async throws -> ConversionResult {
            var c = Converter(info: try await MediaInfo.read(copy), settings: s, outputFolder: mount, replaceExisting: true, removesOriginal: removes) { _ in }
            c.pretendedSpeed = speed
            return try await c.run()
        }
        let mixed = try await convert(s)
        check("7.1: original is kept", mixed.original == .keptNotIdentical && fm.fileExists(atPath: copy.path))
        try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-i", source.url.path, "-map", "0", "-c", "copy", "-af", "aformat=channel_layouts=5.1", "-c:a", "pcm_s24le", copy.path]) { _ in }
        var short = s; short.testSeconds = 3
        let tested = try await convert(short)
        check("test: original is kept", tested.quality.isIdentical && tested.original == .kept && fm.fileExists(atPath: copy.path))
        let off = try await convert(s, removes: false)
        check("switch is off: original is kept", off.quality.isIdentical && off.original == .kept && fm.fileExists(atPath: copy.path))
        let removed = try await convert(s, speed: 100)
        check("original is removed", removed.quality.isIdentical && removed.original.isRemoved && !fm.fileExists(atPath: copy.path) && fm.fileExists(atPath: removed.file.path), "\(removed.original)")

        // Full check of the copy, which also decides about the original
        func prepare() async throws -> CopyCheck? {
            try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-i", source.url.path, "-map", "0", "-c", "copy", "-af", "aformat=channel_layouts=5.1", "-c:a", "pcm_s24le", copy.path]) { _ in }
            var c = Converter(info: try await MediaInfo.read(copy), settings: s, outputFolder: mount, replaceExisting: true, removesOriginal: true, checksCopy: true) { _ in }
            c.pretendedSpeed = 100
            let made = try await c.run()
            check("original waits for the full check", made.original == .waitsForCheck && made.copyCheck != nil && fm.fileExists(atPath: copy.path), "\(made.original)")
            return made.copyCheck
        }
        if let full = try await prepare() {
            // One changed byte between the 16 parts that are compared otherwise
            let handle = try FileHandle(forUpdating: full.file), place = full.size / 3
            try handle.seek(toOffset: UInt64(place))
            let byte = try handle.read(upToCount: 1)![0]
            try handle.seek(toOffset: UInt64(place)); try handle.write(contentsOf: Data([byte ^ 1])); try handle.close()
            let damaged = try await full.run { _ in }
            check("full check: one wrong byte is found", damaged == .different && fm.fileExists(atPath: copy.path))
            try fm.removeItem(at: full.file)
            await fails("full check: missing file is no damage", containing: "was not found") { _ = try await full.run { _ in } }
        }
        if let full = try await prepare() {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: copy.path)
            let changed = try await full.run { _ in }
            check("full check: changed original is kept", changed == .same(.notRemoved("It was changed after converting.")) && fm.fileExists(atPath: copy.path), "\(changed)")
        }
        if let full = try await prepare() {
            let cancelled = Task { try await full.run { _ in } }
            cancelled.cancel()
            let stopped = await cancelled.result
            check("full check: stopping keeps the original", { if case .failure(is CancellationError) = stopped { true } else { false } }() && fm.fileExists(atPath: copy.path))
            let passed = try await full.run { _ in }
            check("full check: original is removed afterwards", { if case .same(let o) = passed { o.isRemoved } else { false } }() && !fm.fileExists(atPath: copy.path) && fm.fileExists(atPath: full.file.path), "\(passed)")
        }
    } catch { problem = error }
    try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["detach", "-quiet", "-force", mount.path]) { _ in }
    if let problem { throw problem }
}
try await part12()

print("Sound that starts later than the picture")
@MainActor func part13() async throws {
    let late = file("late.mkv"), base = file("late")
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=d=5:s=320x180:r=24", "-itsoffset", "0.002", "-f", "lavfi", "-i", "anoisesrc=d=5:r=48000:a=0.3", "-map", "0:v", "-map", "1:a", "-af", "aformat=channel_layouts=5.1", "-c:v", "libx264", "-c:a", "dca", "-strict", "-2", "-metadata:s:a:0", "language=eng", late.path]) { _ in }
    var s = JobSettings()
    s.title = "Late"
    let result = try await Converter(info: MediaInfo.read(late), settings: s, outputFolder: base, replaceExisting: true) { _ in }.run()
    check("is bit-identical", result.quality.isIdentical, result.quality.text)
}
try await part13()

print("Dolby Vision")
@MainActor func part14() async throws {
    // As ffprobe reports it for files made with mkvmerge
    func video(_ profile: Int?, _ compatibility: Int = 0) throws -> MediaInfo {
        let side = profile.map { #","side_data_list":[{"side_data_type":"Mastering display metadata"},{"side_data_type":"DOVI configuration record","dv_profile":\#($0),"dv_bl_signal_compatibility_id":\#(compatibility)}]"# } ?? ""
        return try MediaInfo.parse(Data(#"{"streams":[{"codec_type":"video","codec_name":"hevc","width":3840,"height":2160,"color_transfer":"smpte2084"\#(side)},{"codec_type":"audio","codec_name":"truehd","channels":8}]}"#.utf8), url: file("dv.mkv"))
    }
    let none = try video(nil), disc = try video(7, 6), odd = try video(7, 0), web = try video(8, 1), phone = try video(8, 4), closed = try video(5)
    check("HDR10 without a note", none.dolbyVision == nil && none.videoNote == nil && none.videoProblem == nil && none.summary.contains("HDR"))
    check("disc is saved as HDR10", [disc, odd, web].allSatisfy { $0.videoNote?.contains("HDR10") == true && $0.videoProblem == nil }, "\(disc.videoNote ?? "-")")
    check("profile 8.4 is HLG", phone.videoNote?.contains("HLG") == true && phone.summary.contains("profile 8.4"))
    check("FEL and MEL", DolbyLayer.parse("Summary:\n  Frames: 34\n  Profile: 7 (FEL)\n") == .fel && DolbyLayer.parse("  Profile: 7 (MEL)\n") == .mel)
    check("some frames with FEL count as FEL", DolbyLayer.parse("  Profile: 7 (FEL, MEL)") == .fel && DolbyLayer.parse("  Profile: 7 (MEL, FEL)") == .fel)
    check("no second layer", DolbyLayer.parse("  Profile: 8\n") == nil && DolbyLayer.parse("") == nil)
    let noLayer = try await DolbyLayer.read(web)
    check("only discs are read", noLayer == nil)
    check("profile 5 is skipped", closed.videoProblem?.contains("profile 5") == true && closed.videoNote == nil)
}
try await part14()

print("File info")
@MainActor func part15() async throws {
    func tags(_ bytes: Int, _ more: String = "") -> String { #""tags":{"language":"eng","DURATION-eng":"00:01:40.0","NUMBER_OF_BYTES-eng":"\#(bytes)"\#(more)}"# }
    func dolby(_ profile: Int, _ second: Int, _ fits: Int) -> String {
        #""side_data_list":[{"side_data_type":"DOVI configuration record","dv_profile":\#(profile),"dv_level":6,"rpu_present_flag":1,"el_present_flag":\#(second),"bl_present_flag":1,"dv_bl_signal_compatibility_id":\#(fits)}]"#
    }
    func report(_ streams: [String], _ format: String = #""format_name":"mp4""#, frame: String = "", long: Bool = false) throws -> FileReport {
        let streams = streams.isEmpty ? [#"{"codec_type":"video","codec_name":"hevc"}"#] : streams
        let json = #"{"streams":[\#(streams.joined(separator: ","))],"chapters":[{"start_time":"0.0","tags":{"title":"One"}},{"start_time":"62.5"}],"format":{"duration":"\#(long ? 200.0 : 100.0)",\#(format)}}"#
        return try FileReport.parse(Data(json.utf8), frame: Data(frame.utf8), bytes: 2_000_000_000, url: file("a.mkv"))
    }
    func value(_ s: [FileReport.Section], _ title: String, _ label: String, right: Bool = false) -> String? {
        let line = s.first { $0.title == title }?.lines.first { $0.label == label }
        return right ? line?.right : line?.left
    }
    let picture = #""codec_type":"video","codec_name":"hevc","profile":"Main 10","level":153,"width":3840,"height":2160,"pix_fmt":"yuv420p10le","color_transfer":"smpte2084","color_primaries":"bt2020","avg_frame_rate":"24000/1001","#
    let light = #"{"frames":[{"side_data_list":[{"side_data_type":"Mastering display metadata","min_luminance":"1/10000","max_luminance":"10000000/10000"},{"side_data_type":"Content light level metadata","max_content":927,"max_average":514}]}]}"#
    var disc = try report([
        "{\(picture)\(dolby(7, 1, 6)),\(tags(1_250_000_000))}",
        #"{"codec_type":"audio","codec_name":"truehd","profile":"Dolby TrueHD + Dolby Atmos","channels":8,"sample_rate":"48000","bits_per_raw_sample":"24",\#(tags(50_000_000))}"#,
        #"{"codec_type":"audio","codec_name":"ac3","channels":6,"tags":{"language":"deu"}}"#,
        #"{"codec_type":"subtitle","codec_name":"hdmv_pgs_subtitle",\#(tags(11_000_000))}"#, #"{"codec_type":"subtitle","codec_name":"hdmv_pgs_subtitle",\#(tags(30_000))}"#,
    ], #""format_name":"matroska,webm","tags":{"title":"Disc","ENCODER":"x"}"#, frame: light)
    var mp4 = try report([
        "{\(picture)\(dolby(8, 0, 1)),\"codec_tag_string\":\"hvc1\"}",
        #"{"codec_type":"audio","codec_name":"alac","channels":6,"bit_rate":"3000000","tags":{"language":"eng"}}"#, #"{"codec_type":"audio","codec_name":"ac3","channels":6,"tags":{"language":"deu"}}"#,
        #"{"codec_type":"audio","codec_name":"truehd","profile":"Dolby TrueHD + Dolby Atmos","channels":8,"tags":{"language":"eng"}}"#,
        #"{"codec_type":"subtitle","codec_name":"mov_text","disposition":{"forced":1},"tags":{"language":"eng"}}"#,
    ], #""format_name":"mov,mp4,m4a","tags":{"title":"Two","media_type":"10","description":"D","synopsis":"D"}"#)
    let one = FileReport.sections(disc, nil)
    check("one file has no differences", !one.flatMap(\.lines).contains(where: \.isDifferent) && one.map(\.title) == ["Quality", "General", "Details", "Video", "Dolby Vision", "Audio 1", "Audio 2", "Subtitles 1", "Subtitles 2", "Chapters"], "\(one.map(\.title))")
    check("video", value(one, "Video", "Format") == "HEVC (H.265), Main 10, level 5.1" && value(one, "Video", "Bit rate") == "100.0 Mbit/s" && value(one, "Video", "Size") == "1.25 GB" && value(one, "Video", "Frame rate") == "23.976 per second", "\(one[1])")
    check("brightness", value(one, "Video", "Mastered on") == "0.0001 to 1,000 nits" && value(one, "Video", "Brightest pixel (MaxCLL)") == "927 nits", "\(one[1])")
    check("audio", value(one, "Audio 1", "Format") == "Dolby TrueHD with Atmos" && value(one, "Audio 1", "Channels") == "7.1" && value(one, "Audio 1", "Size") == "50.0 MB")
    check("signs are recognized by their size", value(one, "Subtitles 1", "Kind") == "Full" && value(one, "Subtitles 2", "Kind") == "Signs & Songs")
    check("chapters", value(one, "Chapters", "Chapter 1") == "0:00 · One" && value(one, "Chapters", "Chapter 2") == "1:03", "\(one.last!)")
    let cut = try report(["{\(picture)" + tags(46_000_000_000).replacingOccurrences(of: "00:01:40.0", with: "02:04:00.0").replacingOccurrences(of: "}", with: #","DURATION":"00:01:40.0"}"#) + "}"], #""format_name":"matroska,webm""#)
    check("numbers of the whole film are not used for a clip", value(FileReport.sections(cut, nil), "Video", "Size") == nil && value(FileReport.sections(cut, nil), "Video", "Resolution") != nil, "\(cut)")
    // Counted from lines as ffmpeg writes them
    let count = FileReport.Counter(length: 100) { _ in }
    for line in ["#tb 0: 1/1000", "#codec_id 0: hevc", "0,  -83,  0,  41,  1000, 0x1", "1,  -83,  0,  41,  300, 0x1", "2, -83, 0, 41, 20, 0x1", "3, -83, 0, 41, 680, 0x1", "0,  42,  83,  41,  500, 0x1", "0,  1001,  1010,  41,  700, 0x1"] { count.add(line) }
    let counted = count.result
    check("layers are counted", counted.all == 2200 && counted.second == 300 && counted.data == 20 && counted.picture == 680 && counted.peak == 8000, "\(counted)")
    let text = "  Profile: 7 (FEL)\n  DM version: 1 (CM v2.9)\n  L5 offsets: top=120, bottom=120, left=0, right=0\n"
    disc.details = .init([text, text])
    mp4.details = .init([text.replacingOccurrences(of: "7 (FEL)", with: "8"), text.replacingOccurrences(of: "120", with: "0")])
    disc.measured = counted
    let both = FileReport.sections(disc, mp4)
    check("second layer", value(both, "Dolby Vision", "Second layer")?.hasPrefix("FEL") == true && value(both, "Dolby Vision", "Second layer", right: true) == "None" && value(both, "Dolby Vision", "Profile", right: true) == "8.1 (on top of HDR10)", "\(both[2])")
    check("black bars", value(both, "Dolby Vision", "Without black bars") == "3840 × 1920 (2.00:1)" && value(both, "Dolby Vision", "Without black bars", right: true) == "Changes during the video", "\(both[2])")
    check("tracks are matched by content", value(both, "Audio 1", "Track", right: true) == "3" && value(both, "Audio 2", "Track", right: true) == "2" && value(both, "Audio 3", "Track") == "Not in this file" && value(both, "Audio 3", "Format", right: true) == "ALAC (lossless)", "\(both)")
    check("full subtitles are not compared with signs", value(both, "Subtitles 1", "Track", right: true) == "Not in this file" && value(both, "Subtitles 2", "Kind", right: true) == "Signs & Songs")
    check("details", value(both, "Details", "Type", right: true) == "TV show" && value(both, "Details", "Long description", right: true) == nil && value(both, "General", "Title") == "Disc")
    let missing = both.first { $0.title == "Audio 3" }
    check("a missing track is one difference", missing?.lines.filter(\.isDifferent).map(\.label) == ["Track"] && missing?.onlyDifferences == missing, "\(both)")
    check("only differences", both.first { $0.title == "Video" }?.onlyDifferences?.lines.contains { $0.label == "Resolution" } == false && FileReport.sections(mp4, mp4).allSatisfy { $0.onlyDifferences == nil })
    let marked = both.first { $0.title == "Video" }?.lines.first { $0.label == "Resolution" }?.isDifferent
    check("only differences are marked", marked == false && both.first { $0.title == "General" }?.lines.first { $0.label == "Container" }?.isDifferent == true)
    // Every row needs its own name, or values would be hidden
    check("no name twice in a section", both.allSatisfy { Set($0.lines.map(\.label)).count == $0.lines.count })

    // The score. The numbers of the picture are measured, so both files have the same.
    let half = FileReport.Measured(all: 1_240_000_000, picture: 1_240_000_000)
    disc.measured = half
    mp4.measured = half
    let discScore = disc.score(false), mp4Score = mp4.score(false)
    check("score of a disc", discScore.total == 100 && FileReport.Score.points(discScore.picture) == 60 && FileReport.Score.points(discScore.sound) == 30, "\(discScore)")
    check("the MP4 only loses the FEL layer and the subtitles", mp4Score.total == 92, "\(mp4Score)")
    // A folder as a list
    func video(_ path: String, _ minutes: Double = 50, height: Int = 2160, sound: String = "truehd", fails: Bool = false) throws -> Library.File {
        var f = Library.File(URL(fileURLWithPath: "/lib/\(path)"))
        let json = #"{"streams":[{"codec_type":"video","codec_name":"hevc","width":\#(height * 16 / 9),"height":\#(height),"color_transfer":"smpte2084"},{"codec_type":"audio","codec_name":"\#(sound)","channels":6,"tags":{"language":"eng"}}],"format":{"format_name":"matroska","duration":"\#(minutes * 60)"}}"#
        if fails { f.error = "broken" } else { f.report = try FileReport.parse(Data(json.utf8), bytes: 5_000_000_000, url: f.url) }
        return f
    }
    func names(_ rows: [Library.Row]) -> [String] { rows.map { $0.file == nil ? "? " + $0.name : $0.name } }
    let list = try [
        video("Show/Season 01/Show (2015) - S01E05.mkv"), video("Show/Season 01/Show (2015) - S01E01.mkv"), video("Show/Season 01/Show - S01E02.mkv"), video("Show/Season 01/Show - S01E02 - 1080p.mkv", height: 1080, sound: "aac"),
        video("Show/Season 03/S03E01-E02.mkv"), video("Film (2020) - 2160p.mkv"), video("Film (2020).mkv"), video("Film (1990).mkv"), video("Film (2020) (test 60 s).mkv", 1),
        video("Other/Season 2/S02E01.mkv", fails: true), video("Other/Season 2/S02E03.mkv"),
    ]
    let rows = Library.rows(list)
    check("library: order and gaps", names(rows) == [
        "Film (1990).mkv", "Film (2020) - 2160p.mkv", "Film (2020) (test 60 s).mkv", "Film (2020).mkv", "S02E01.mkv", "? Other - S02E02", "S02E03.mkv",
        "Show (2015) - S01E01.mkv", "Show - S01E02 - 1080p.mkv", "Show - S01E02.mkv", "? Show (2015) - S01E03–E04", "Show (2015) - S01E05.mkv", "? Show (2015) - Season 02", "S03E01-E02.mkv",
    ], names(rows).joined(separator: "\n"))
    func row(_ name: String, _ rows: [Library.Row]) -> Library.Row { rows.first { $0.name == name }! }
    check("library: copies", row("Film (2020).mkv", rows).copy == .equal && row("Film (1990).mkv", rows).copy == nil && row("Film (2020) (test 60 s).mkv", rows).copy == nil && row("Show - S01E02.mkv", rows).copy == .best
        && row("Show - S01E02 - 1080p.mkv", rows).copy == .worse(best: row("Show - S01E02.mkv", rows).points) && row("Show - S01E02.mkv", rows).others.count == 1)
    check("library: columns", row("Show - S01E02.mkv", rows).picture == "4K HDR10" && row("Show - S01E02.mkv", rows).sound == "TrueHD 5.1" && row("Show - S01E02.mkv", rows).apple == "No" && row("S02E01.mkv", rows).points == -1, "\(row("Show - S01E02.mkv", rows).picture) \(row("Show - S01E02.mkv", rows).sound)")
    check("library: summary", Library.summary(rows) == "11 files · 50.00 GB · 3 missing episodes · 1 missing season · 4 files with copies · 10 worth a look · 1 can't be read", Library.summary(rows))
    check("library: nothing is missing while reading", Library.rows(list, isComplete: false).allSatisfy { $0.missing == 0 && $0.copy == nil })
    check("library: as text", Library.text(rows).split(separator: "\n").count == 15 && Library.text(rows).split(separator: "\n", omittingEmptySubsequences: false).dropLast().allSatisfy { $0.count { $0 == "\t" } == 6 })
    func season(_ minutes: [Int], date: String = "2015-01-07") -> [Int: TMDB.Details] {
        Dictionary(uniqueKeysWithValues: minutes.enumerated().map { n, m in
            var d = TMDB.Details()
            (d.minutes, d.episodeTitle, d.date) = (m, "Title \(n + 1)", n == 3 ? "2099-01-01" : n == 4 ? "" : date)
            return (n + 1, d)
        })
    }
    let show = try [video("House - S03E01.mkv", 64), video("House - S03E01.mp4", 64)], house = Library.series(show)[0]
    let known = Library.rows(show, episodes: [house.season(3): season([54, 65, 58, 60, 50])], today: "2026-01-01")
    check("library: missing on TMDB, not the ones still to come", names(known) == ["House - S03E01.mkv", "House - S03E01.mp4", "? House - S03E02–E03"], names(known).joined(separator: "\n"))
    check("library: wrong episode", known.prefix(2).allSatisfy { $0.problems.first?.text == "The length fits episode 2 better" } && !known[0].problems[0].canBeFixed && known[1].problems[0].canBeFixed, "\(known[0].problems)")
    check("library: one missing with its title", names(Library.rows([show[0]], episodes: [house.season(3): season([64, 58])], today: "2026-01-01")).last == "? House - S03E02 - Title 2")
    check("library: series for TMDB", Library.series(list).map { "\($0.name) \($0.seasons)" } == ["Other [2]", "Show (2015) [1, 3]"], "\(Library.series(list))")
    for (name, last) in [("A - S01E01E02.mkv", 2), ("A - S01E01-E03.mkv", 3), ("A - S01E01-02.mkv", 2), ("A - S01E01 - 1080p.mkv", 1), ("A - S01E01-1080p.mkv", 1), ("A - S01E01 - 24.mkv", 1)] {
        check("library: \(name)", Library.File(URL(fileURLWithPath: "/x/\(name)")).lastEpisode == last, "\(Library.File(URL(fileURLWithPath: "/x/\(name)")).lastEpisode)")
    }
    // Without an MP4
    var a = try video("X - S01E01.mkv"), b = try video("X - S01E01 - 1080p.mkv", height: 1080), c = try video("X - S01E02.mkv"), d = try video("Y (2020).mkv"), e = try video("X - S01E03.mkv")
    (a.canConvert, b.canConvert, c.canConvert, d.canConvert) = (true, true, true, true)
    let open = try Library.rows([a, b, c, video("X - S01E02.mp4"), d, e]).filter(\.needsMP4)
    check("library: without an MP4", open.map(\.name) == ["Y (2020).mkv", "X - S01E01.mkv"] && open.map(\.isEpisode) == [false, true], "\(open.map(\.name))")
    e.damage = "Damaged"
    check("library: damaged file", Library.rows([e]).last?.problems.first?.text == "Damaged")

    let silent = file("silent.mkv")
    try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=24:duration=1", "-c:v", "libx264", silent.path]) { _ in }
    let noSound = await Library.File.read(silent)
    check("library: file without sound", noSound.error == nil && Library.rows([noSound])[0].sound == "None" && Library.rows([noSound])[0].notes.contains("No sound"), noSound.error ?? "")
    let realFile = await Library.File.read(output), textFile = await Library.File.read(file("a.srt"))
    check("library: real file", realFile.report != nil && realFile.error == nil && realFile.isCurrent && textFile.error != nil && !textFile.isCurrent, realFile.error ?? "")

    let verdict = FileReport.verdict(disc, mp4)
    check("verdict", ["The left file is better, with 100 to 92 points.", "The left file has the FEL layer and full English subtitles.", "Only the right file plays on Apple devices."].allSatisfy(verdict.contains) && FileReport.verdict(mp4, disc).contains("The right file is better"), verdict)
    check("the same file twice", FileReport.verdict(mp4, mp4) == "Practically equal, with 92 and 92 points.", FileReport.verdict(mp4, mp4))
    check("different lengths", FileReport.verdict(try report([], long: true), mp4).contains("lengths are different"))
    let expected = 1_240_000_000.0 * 8 / (3840 * 2160 * 24000 / 1001 * 100)
    check("bits per pixel", abs((disc.bitsPerPixel ?? 0) - expected) < 0.0001 && value(FileReport.sections(disc, nil), "Video", "Bits per pixel") == String(format: "%.2f", expected))
    check("no score while reading", FileReport.sections(disc, mp4, withScore: false).first?.title == "General")
    // Apple devices
    func plays(_ codec: String, _ tag: String, _ audio: [String], format: String = "yuv420p", container: String = "mov,mp4") throws -> FileReport.Apple {
        let video = #"{"codec_type":"video","codec_name":"\#(codec)","codec_tag_string":"\#(tag)","width":1920,"height":1080,"pix_fmt":"\#(format)"}"#
        return try report([video] + audio.map { #"{"codec_type":"audio","codec_name":"\#($0)","channels":6}"# }, #""format_name":"\#(container)""#).apple
    }
    func isNo(_ a: FileReport.Apple) -> Bool { if case .no = a { true } else { false } }
    func isPartly(_ a: FileReport.Apple) -> Bool { if case .partly = a { true } else { false } }
    check("plays on Apple devices", try plays("hevc", "hvc1", ["alac"]) == .yes("") && plays("h264", "avc1", ["alac", "truehd"]) == .yes("without the track in Dolby TrueHD"))
    check("doesn't play", try isNo(plays("hevc", "hev1", ["aac"])) && isNo(plays("vc1", "vc-1", ["aac"])) && isNo(plays("hevc", "", ["aac"], container: "matroska,webm")))
    check("only on newer devices", try isPartly(plays("h264", "avc1", ["aac"], format: "yuv420p10le")) && isPartly(plays("av1", "av01", ["aac"])))
    check("plays without sound", try isPartly(plays("hevc", "hvc1", ["dts", "truehd"])))
    // DTS:X and HDR10+
    check("DTS:X", FileReport.audioFormat("dts", "DTS-HD MA + DTS:X") == "DTS-HD MA with DTS:X" && FileReport.audioFormat("dts", "DTS-HD MA + DTS:X IMAX") == "DTS-HD MA with DTS:X IMAX")
    let plus = try report(["{\(picture)\"index\":0}", #"{"codec_type":"audio","codec_name":"dts","profile":"DTS-HD MA + DTS:X","channels":8,"tags":{"language":"eng"}}"#], #""format_name":"matroska,webm""#, frame: #"{"frames":[{"side_data_list":[{"side_data_type":"HDR Dynamic Metadata SMPTE2094-40 (HDR10+)"}]}]}"#)
    check("HDR10+", value(FileReport.sections(plus, nil), "Video", "HDR") == "HDR10+" && FileReport.Score.points(plus.score(false).sound) == 30)
    // Marks of encoders
    check("mark of x265", FileReport.encoder(in: Data("..Nx265 (build 224) - 4.4 options: rc=crf crf=20.5 qcomp=0.60".utf8), tag: "", program: "") == "x265, CRF 20.5")
    check("mark with a bit rate", FileReport.encoder(in: Data("x264 - core 165 - options: rc=2pass bitrate=9000 ratetol=1.0".utf8), tag: "", program: "") == "x264, 9.0 Mbit/s")
    check("tags of encoders", FileReport.encoder(in: Data(), tag: "Lavc63.24.100 hevc_videotoolbox", program: "") == "hevc_videotoolbox" && FileReport.encoder(in: Data(), tag: "", program: "HandBrake 1.9") == "HandBrake" && FileReport.encoder(in: Data(), tag: "HEVC Coding", program: "Lavf63") == nil)
    func tagged(_ program: String) throws -> FileReport {
        try FileReport.parse(Data(#"{"streams":[{"codec_type":"video","codec_name":"h264"}],"format":{"format_name":"mp4","tags":{"encoder":"\#(program)"}}}"#.utf8), start: Data("x264 - core 1 crf=16".utf8), bytes: 1, url: file("a.mp4"))
    }
    let ripped = try tagged("libmakemkv v2"), copy = try tagged("Lavf63")
    check("a disc made with x264 is not re-encoded", value(FileReport.sections(ripped, copy), "Video", "Re-encoded", right: true)?.hasPrefix("No,") == true && value(FileReport.sections(copy, nil), "Video", "Re-encoded") == "Probably, with x264, CRF 16")
    let real = try await FileReport.read(source.url), same = FileReport.sections(real, real)
    check("a real file", value(same, "Video", "Resolution") != nil && !same.flatMap(\.lines).contains(where: \.isDifferent) && !real.canReadDolby, "\(same)")
    check("the mark is found in a real file", real.picture.encoder?.hasPrefix("x26") == true, real.picture.encoder ?? "-")
    await fails("missing file", containing: "does not exist") { _ = try await FileReport.read(file("nothing.mkv")) }

    // Made by Remuse, so the time and the programs are in it
    let start = Date.now.addingTimeInterval(-2)
    let fresh = try await Converter(info: MediaInfo.read(source.url), settings: { var s = settings; s.testSeconds = 0; s.title = "Created"; return s }(), outputFolder: dir, replaceExisting: true) { _ in }.run().file
    let freshInfo = try await MediaInfo.read(fresh), creation = freshInfo.tags["creation_time"].flatMap { try? Date(String($0.prefix(19)) + "Z", strategy: .iso8601) }
    check("created by", freshInfo.tags["encoder"]?.hasPrefix("Remuse") == true && freshInfo.tags["encoder"]?.contains(", ffmpeg ") == true, "\(freshInfo.tags)")
    check("created at", creation.map { $0 > start && $0 <= .now } == true, "\(freshInfo.tags)")
    check("time is shown for this Mac", FileReport.localTime("1970-01-02T12:00:00.000000Z").wholeMatch(of: #/1970-01-0[1-3] \d\d:\d\d/#) != nil && FileReport.localTime("odd") == "odd")

    // Every frame of two files
    let ffmpeg = try Tools.locate("ffmpeg"), quiet = ["-nostdin", "-loglevel", "error", "-y"]
    func made(_ name: String, _ arguments: [String]) async throws -> FileReport {
        _ = try await ProcessRunner.output(ffmpeg, quiet + arguments + [file(name).path])
        return try await FileReport.read(file(name))
    }
    let test = ["-f", "lavfi", "-i", "testsrc2=s=640x360:r=24:d=2", "-f", "lavfi", "-i", "anoisesrc=d=2:c=pink,aformat=channel_layouts=7.1"]
    let master = try await made("master.mkv", test + ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "flac"])
    let from = ["-i", master.url.path], mix = ["-filter:a", "aformat=channel_layouts=5.1"]
    let mixed = try await made("mixed.mp4", from + ["-c:v", "copy", "-c:a", "alac"] + mix), worse = try await made("worse.mp4", from + ["-c:v", "libx264", "-crf", "35", "-c:a", "aac"] + mix)
    func compared(_ a: FileReport, _ b: FileReport) async throws -> [FrameCheck.Line] { try await FrameCheck.run(a, b) { _, _ in } }
    let itself = try await compared(master, master), toMix = try await compared(master, mixed), fromMix = try await compared(mixed, master), toWorse = try await compared(master, worse)
    check("the same file is identical", itself.map(\.text) == ["The picture is bit-identical.", "Track 1 of the right file (FLAC (lossless) 7.1) is bit-identical to track 1 of the left file (FLAC (lossless) 7.1)."], "\(itself)")
    check("5.1 mix is recognized", toMix.count == 2 && toMix.allSatisfy(\.isSame) && toMix[1].text.hasPrefix("Track 1 of the MP4 (ALAC (lossless) 5.1) is an exact 5.1 mix of track 1 of the MKV"), "\(toMix)")
    check("also the other way around", fromMix.allSatisfy(\.isSame) && fromMix.last?.text.hasPrefix("Track 1 of the MP4") == true, "\(fromMix)")
    check("compressed files are different", toWorse.count == 3 && !toWorse.contains(where: \.isSame), "\(toWorse)")
    let flac = FrameCheck.Sound(stored: "1", decoded: "x", mixed: nil), atmos = FrameCheck.Sound(stored: "2", decoded: "x", mixed: "y")
    let bed = FrameCheck.lines(disc, .init(picture: "p", sound: [atmos, .init(stored: "3", decoded: "z")]), master, .init(picture: "p", sound: [flac]))
    check("lost Atmos data is mentioned", bed.contains { $0.text.contains("not its 3D sound") } && bed.last?.isSame == false, "\(bed)")
    check("only what can match is decoded", FrameCheck.plan(disc, for: mp4).map(\.kind) == [.stored, .mixed, .stored, .decoded] && FrameCheck.plan(mp4, for: disc).map(\.kind) == [.stored, .decoded, .stored, .stored], "\(FrameCheck.plan(disc, for: mp4)) \(FrameCheck.plan(mp4, for: disc))")
    let plainCopy = try await made("offset.mp4", from + ["-c:v", "copy", "-c:a", "flac", "-strict", "-2"])
    check("same sound in an MP4", try await compared(master, plainCopy).allSatisfy(\.isSame))

    // Frames
    let still1 = try await Still.read(master, at: 1), still2 = try await Still.read(mixed, at: 1), still3 = try await Still.read(master, at: 1.2), poor = try await Still.read(worse, at: 1)
    check("frame has the size of the video", still1.image.width == 640 && still1.image.height == 360)
    check("same frame in both files", still1.checksum == still2.checksum && still1.checksum != still3.checksum && still1.checksum != poor.checksum)
    // Saved with the names above
    do {
        func plain(_ w: Int, _ h: Int, _ red: Double, _ green: Double) -> CGImage {
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.setFillColor(CGColor(srgbRed: red, green: green, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            // The top left quarter is white
            c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: h / 2, width: w / 2, height: h - h / 2))
            return c.makeImage()!
        }
        /// "r", "g", "w" or "-" at a place counted from the top left
        func color(_ image: CGImage, _ x: Int, _ y: Int) -> String {
            var p = [UInt8](repeating: 0, count: 4)
            let c = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.draw(image, in: CGRect(x: -x, y: y + 1 - image.height, width: image.width, height: image.height))
            return p[0] > 200 && p[1] > 200 && p[2] > 200 ? "w" : p[0] > 200 && p[1] < 60 ? "r" : p[1] > 200 && p[0] < 60 ? "g" : "-"
        }
        func made(_ b: CGImage, border: Double? = nil, zoom: Double = 1, center: CGPoint = CGPoint(x: 0.5, y: 0.5)) throws -> CGImage {
            try StillExport([(plain(960, 540, 1, 0), "A.mkv", 1), (b, "B.mp4", 2)], border: border, zoom: zoom, center: center).image()
        }
        let small = plain(480, 270, 0, 1), side = try made(small), split = try made(small, border: 0.75), near = try made(small, zoom: 2, center: CGPoint(x: 1, y: 1))
        check("saved picture: side by side in the bigger size", side.width == 1922 && side.height == 600 && color(side, 100, 100) == "w" && color(side, 900, 500) == "r" && color(side, 1000, 100) == "w" && color(side, 1900, 500) == "g", "\(side.width)x\(side.height)")
        check("saved picture: split", split.width == 960 && split.height == 600 && color(split, 600, 500) == "r" && color(split, 900, 500) == "g" && color(split, 720, 300) == "w", "\(split.width)x\(split.height)")
        check("saved picture: enlarged without black edges", color(near, 5, 35) == "r" && color(near, 955, 565) == "r" && color(near, 1000, 100) == "g")
        func hasText(_ image: CGImage, _ x: Range<Int>, _ y: Range<Int> = 0..<30) -> Bool { x.contains { x in y.contains { color(image, x, $0) == "w" } } }
        check("saved picture: names", hasText(side, 0..<100) && !hasText(side, 300..<960) && hasText(side, 962..<1062) && hasText(split, 0..<100) && !hasText(split, 200..<800) && hasText(split, 860..<960))
        let below = 570..<600
        check("saved picture: times below", hasText(side, 0..<100, below) && !hasText(side, 300..<960, below) && hasText(side, 962..<1062, below) && hasText(split, 0..<100, below) && !hasText(split, 200..<800, below) && hasText(split, 860..<960, below))
        check("saved picture: time as text", StillExport.text(3723.5) == "1:02:03.500" && StillExport.text(1153.0416) == "19:13.042" && StillExport.text(59.9999) == "1:00.000" && StillExport.text(-1).hasSuffix("0:00.000"), "\(StillExport.text(3723.5)) \(StillExport.text(59.9999))")
        let long = StillExport([(small, String(repeating: "Long name ", count: 30), 3)], border: nil, zoom: 1, center: .zero)
        let longImage = try long.image()
        check("saved picture: long name stays inside", hasText(longImage, 0..<60) && !hasText(longImage, 471..<480))
        check("saved picture: PNG", try long.png().starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }
    await fails("no frame after the end", containing: "no picture") { _ = try await Still.read(master, at: 50) }
    func color(_ name: String, _ arguments: [String]) async throws -> [Int] {
        let still = try await Still.read(try await made(name, ["-f", "lavfi", "-i", "color=c=0xC08040:s=320x180:d=1:r=24"] + arguments), at: 0.2)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: still.image.colorSpace!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(still.image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel.prefix(3).map(Int.init)
    }
    let shown = try await color("color.mkv", ["-vf", "scale=out_color_matrix=bt601,format=yuv420p", "-c:v", "libx264"])
    check("colors are right", zip(shown, [192, 128, 64]).allSatisfy { abs($0 - $1) < 6 }, "\(shown)")

    // Problems
    let texts = disc.problems.map(\.text), few = mp4.problems
    check("problems of a disc", !texts.contains { $0.contains("English") } && !texts.contains("No description"), "\(texts)")
    check("problems of an MP4", few.contains { $0.text == "No full English subtitles" && !$0.canBeFixed } && !few.contains { $0.text == "No description" || $0.text == "No title" }, "\(few)")
    let odd = try report([
        #"{"codec_type":"video","codec_name":"h264","start_time":"0.0"}"#, #"{"codec_type":"audio","codec_name":"ac3","channels":6,"start_time":"2.002","duration":"80.0","disposition":{"default":1},"tags":{"language":"deu"}}"#,
        #"{"codec_type":"audio","codec_name":"ac3","channels":6,"tags":{"language":"eng"}}"#, #"{"codec_type":"audio","codec_name":"ac3","channels":2}"#,
    ])
    let found = odd.problems.map(\.text)
    check("odd sound", ["The default sound is German, not English", "Audio track 1 starts 2.0 seconds after the picture", "Audio track 1 ends 18.0 seconds before the file", "Audio track 3 without a language"].allSatisfy(found.contains), "\(found)")
    check("missing details can be added", odd.problems.filter(\.canBeFixed).map(\.text) == ["No title", "No description"], "\(odd.problems)")
    let copied = FileReport.text(disc, mp4, check: bed)
    check("report as text", copied.contains("a.mkv") && !copied.contains(dir.path) && copied.contains("Video\n- Format: HEVC (H.265), Main 10, level 5.1\n") && copied.contains("- Profile: 7 (disc) | 8.1") && copied.contains("Worth a look"), copied)
}
try await part15()

print("Already converted")
@MainActor func part16() async throws {
    let base = file("existing"), season = base.appendingPathComponent("Show (2015)/Season 1")
    try fm.createDirectory(at: season, withIntermediateDirectories: true)
    var s = settings
    (s.kind, s.series, s.season, s.episode, s.episodeTitle, s.testSeconds) = (.tvShow, "Show (2015)", 1, 2, "Two", 0)
    func existing(_ from: URL = source.url, folders: Bool = true) -> URL? { Converter.existing(from, s, in: base, useSeasonFolders: folders) }
    check("nothing there yet", existing() == nil)
    let mp4 = season.appendingPathComponent(s.fileName)
    fm.createFile(atPath: mp4.path, contents: Data([1]))
    check("found in the season folder", existing()?.lastPathComponent == s.fileName)
    check("not without season folders", existing(folders: false) == nil)
    check("the original itself doesn't count", existing(mp4) == nil)
    s.episode = 3
    check("another episode", existing() == nil)
    s.episode = 2
    do {
        _ = try await Converter(info: source, settings: s, outputFolder: base, replaceExisting: false, useSeasonFolders: true) { _ in }.run()
        check("converting is refused", false)
    } catch { check("converting is refused", (error as? AlreadyConverted)?.file.lastPathComponent == s.fileName && (try? Data(contentsOf: mp4)) == Data([1])) }
}
try await part16()

print("New versions")
@MainActor func part17() async throws {
    func answer(_ tag: String, _ date: String, page: String = "https://github.com/oll1/Remuse/releases/tag/x") -> Data {
        Data(#"{"tag_name":"\#(tag)","html_url":"\#(page)","created_at":"\#(date)","draft":false}"#.utf8)
    }
    let mine = try Date("2026-12-26T10:00:00Z", strategy: .iso8601)
    func ask(_ data: Data, status: Int = 200, login: Data? = nil, version: String = "2026.12.aaaaaaa") async -> Release.Answer {
        await Release.check(version: version, commitDate: mine, open: { (data, status) }, withLogin: { login })
    }
    let newer = answer("2026.12.bbbbbbb", "2026-12-26T11:00:00Z"), older = answer("2026.12.ccccccc", "2026-12-25T11:00:00Z")
    let isNewer = { (a: Release.Answer) in if case .newer(let r) = a { r.version == "2026.12.bbbbbbb" } else { false } }
    let results = await [ask(newer), ask(older), ask(answer("2026.12.aaaaaaa", "2026-12-26T10:00:00Z")), ask(answer("2026.12.aaaaaaa", "2026-12-26T11:00:00Z"), version: "2026.12.aaaaaaa+")]
    check("newer release", isNewer(results[0]))
    check("older or same release", results[1...].allSatisfy { $0 == .current }, "\(results)")
    let hidden = await [ask(Data(), status: 404, login: newer), ask(Data(), status: 404)]
    check("private project: asked with the login", isNewer(hidden[0]) && hidden[1] == .needsLogin)
    let odd = await [ask(Data(), status: 500), ask(Data("x".utf8)), ask(answer("1", "2026-12-26T11:00:00Z", page: "https://example.com/x"))]
    check("unexpected answers", odd.allSatisfy { if case .failed = $0 { true } else { false } }, "\(odd)")
}
try await part17()

print("Several audio tracks")
@MainActor func part18() async throws {
    let mkv = file("languages.mkv"), base = file("languages")
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=d=6:s=320x180:r=24", "-f", "lavfi", "-i", "anoisesrc=d=6:r=48000:a=0.3", "-filter_complex", "[1:a]asplit=4[a][b][c][d];[a]pan=5.1|c0=c0|c1=0.5*c0|c2=c0|c3=c0|c4=0.3*c0|c5=c0[g];[b]pan=5.1|c0=0.7*c0|c1=c0|c2=c0|c3=c0|c4=c0|c5=c0[e];[c]pan=7.1|c0=c0|c1=0.2*c0|c2=c0|c3=c0|c4=c0|c5=c0|c6=c0|c7=c0[f];[d]pan=stereo|c0=c0|c1=0.4*c0[h]", "-map", "0:v", "-map", "[g]", "-map", "[e]", "-map", "[f]", "-map", "[h]", "-c:v", "libx264", "-c:a:0", "ac3", "-c:a:1", "pcm_s24le", "-c:a:2", "pcm_s24le", "-c:a:3", "ac3", "-metadata:s:a:0", "language=ger", "-metadata:s:a:1", "language=eng", "-metadata:s:a:2", "language=fre", "-metadata:s:a:3", "language=ger", "-disposition:a:0", "default", mkv.path]) { _ in }
    let info = try await MediaInfo.read(mkv)
    var s = JobSettings.suggested(for: info)
    s.title = "Languages"
    check("only English by default", s.audioTracks == [1])
    s.extraAudio = [0, 1]
    check("order", s.audioTracks == [1, 0])
    func convert(_ s: JobSettings) async throws -> (ConversionResult, MediaInfo) {
        let r = try await Converter(info: info, settings: s, outputFolder: base, replaceExisting: true) { _ in }.run()
        try await checkStoredHash(r.file)
        return (r, try await MediaInfo.read(r.file))
    }
    let (two, twoInfo) = try await convert(s)
    check("English and German", twoInfo.audio.map(\.codec) == ["alac", "ac3"] && twoInfo.audio.map(\.title) == ["ALAC 5.1", "AC-3 5.1"] && twoInfo.audio.map(\.languageName) == ["English", "German"], "\(twoInfo.audio)")
    check("only English is on by default", twoInfo.audio.map(\.isDefault) == [true, false])
    check("both are compared", two.quality.isIdentical, two.quality.text)
    s.testSeconds = 3
    let (short, _) = try await convert(s)
    check("both in a test", short.quality.isIdentical, short.quality.text)
    s.testSeconds = 0; s.extraAudio = [2]
    let (mixed, mixedInfo) = try await convert(s)
    check("only the 7.1 track is mixed down", mixed.quality.audio == .mixedDown && mixedInfo.audio.map(\.channels) == [6, 6], "\(mixed.quality)")
    s.extraAudio = [0]; s.audioFormat = .eac3
    let (small, smallInfo) = try await convert(s)
    check("E-AC-3 with a copied track", smallInfo.audio.map(\.codec) == ["eac3", "ac3"] && small.quality.audio == .lossy)
    s.extraAudio = [7]
    await fails("missing track", containing: "chosen audio track") { _ = try await convert(s) }
    check("same languages in another file", info.tracks(like: [info.audio[3]], besides: 1) == [0] && info.tracks(like: [info.audio[3], info.audio[2]], besides: 1) == [0, 2] && info.tracks(like: [info.audio[0]], besides: 0) == [3])
    check("languages of a rip", info.tracks(in: ["deu"], besides: 1) == [0] && info.tracks(in: ["deu", "fra"], besides: 1) == [0, 2] && info.tracks(in: [], besides: 1).isEmpty)
    let one = QualityCheck.Checksums(video: "v", audio: "a b")
    check("a checksum for each track", try QualityCheck.parse("0,v,v\n1,a,a\n2,a,b\n") == one)
}
try await part18()

print("Original TrueHD track")
@MainActor func part19() async throws {
    let mkv = file("truehd.mkv"), base = file("truehd")
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    // ffmpeg writes TrueHD only up to 5.1, so PCM stands for a 7.1 track
    try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=d=6:s=320x180:r=24", "-f", "lavfi", "-i", "anoisesrc=d=6:r=48000:a=0.3", "-filter_complex", "[1:a]asplit=2[a][b];[a]pan=5.1|c0=c0|c1=0.5*c0|c2=c0|c3=c0|c4=0.3*c0|c5=c0[x];[b]pan=7.1|c0=c0|c1=0.2*c0|c2=c0|c3=c0|c4=c0|c5=c0|c6=c0|c7=c0[y]", "-map", "0:v", "-map", "[x]", "-map", "[y]", "-c:v", "libx264", "-c:a:0", "truehd", "-strict", "-2", "-c:a:1", "pcm_s24le", "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=ger", mkv.path]) { _ in }
    let info = try await MediaInfo.read(mkv)
    var s = JobSettings.suggested(for: info)
    s.title = "TrueHD"; s.audioTrack = 0
    func convert(_ s: JobSettings) async throws -> (QualityCheck, [AudioTrack]) {
        let r = try await Converter(info: info, settings: s, outputFolder: base, replaceExisting: true) { _ in }.run()
        try await checkStoredHash(r.file)
        return (r.quality, try await MediaInfo.read(r.file).audio)
    }
    let off = try await convert(s)
    check("off by default", off.1.map(\.codec) == ["alac"])
    s.keepsTrueHD = true
    let both = try await convert(s)
    check("after the converted track", both.1.map(\.codec) == ["alac", "truehd"] && both.1.map(\.title) == ["ALAC 5.1", "TrueHD 5.1"] && both.1.map(\.isDefault) == [true, false], "\(both.1)")
    check("both are bit-identical", both.0 == QualityCheck(video: .identical, audio: .identical), both.0.text)
    s.testSeconds = 3
    let short = try await convert(s)
    check("bit-identical in a test", short.0.isIdentical, short.0.text)
    s.testSeconds = 0; s.audioFormat = .eac3
    let small = try await convert(s)
    check("E-AC-3 with the original", small.1.map(\.codec) == ["eac3", "truehd"] && small.0.audio == .withOriginal && small.0.isIdentical, small.0.text)
    s.audioFormat = .alac; s.extraAudio = [1]
    let mixed = try await convert(s)
    check("another 7.1 track is still mixed down", mixed.1.map(\.codec) == ["alac", "alac", "truehd"] && mixed.0.audio == .mixedDown && !mixed.0.isIdentical, mixed.0.text)
    s.audioFormat = .trueHD
    let mainOnly = try await convert(s)
    check("original instead of ALAC, others are converted", mainOnly.1.map(\.codec) == ["truehd", "alac"] && mainOnly.1.map(\.isDefault) == [true, false] && mainOnly.0.audio == .mixedDown, mainOnly.0.text)
    s.extraAudio = []
    let alone = try await convert(s)
    check("only the original", alone.1.map(\.codec) == ["truehd"] && alone.1.map(\.title) == ["TrueHD 5.1"] && alone.0 == QualityCheck(video: .identical, audio: .identical), alone.0.text)
    s.audioTrack = 1
    let other = try await convert(s)
    check("ALAC when the main track is not TrueHD", other.1.map(\.codec) == ["alac"] && other.1.map(\.title) == ["ALAC 5.1"] && other.0.audio == .mixedDown, other.0.text)
    s.audioFormat = .alac
    let pcm = try await convert(s)
    check("only for TrueHD", pcm.1.map(\.codec) == ["alac"] && pcm.0.audio == .mixedDown, pcm.0.text)
    s.audioTrack = 0; s.audioFormat = .eac3
    let damaged = QualityCheck(original: .init(video: "v", audio: "a b"), copy: .init(video: "v", audio: "x c"), info: info, settings: s)
    check("a damaged original track is noticed", damaged.audio == .different && damaged.isDifferent)
}
try await part19()

print("Audio sizes")
@MainActor func part20() async throws {
    let long = file("sizes.mkv"), base = file("sizes")
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    // The first half is loud noise, the second one nearly silent, so one piece alone would be far off
    try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=d=300:s=160x90:r=5", "-f", "lavfi", "-i", "anoisesrc=d=300:r=48000:a=0.5", "-filter_complex", "[1:a]volume=0.001:enable='gt(t,150)',asplit=2[a][b];[a]pan=7.1|c0=c0|c1=0.5*c0|c2=c0|c3=0*c0|c4=0.3*c0|c5=c0|c6=0.7*c0|c7=c0[x];[b]pan=stereo|c0=c0|c1=c0[y]", "-map", "0:v", "-map", "[x]", "-map", "[y]", "-c:v", "libx264", "-c:a:0", "pcm_s16le", "-c:a:1", "ac3", "-b:a:1", "192k", long.path]) { _ in }
    let info = try await MediaInfo.read(long)
    let sizes = try await AudioSize.measure(info, tracks: [0, 1])
    var s = JobSettings.suggested(for: info)
    s.title = "Sizes"; s.audioTrack = 0; s.extraAudio = [1]
    let made = try await MediaInfo.read(Converter(info: info, settings: s, outputFolder: base, replaceExisting: true) { _ in }.run().file)
    let expected = AudioSize.all(info, s, sizes).map { Double($0 ?? 0) }, real = made.audio.map { Double($0.bytes ?? 0) }
    check("estimates are close", zip(expected, real).allSatisfy { $1 > 0 && abs($0 / $1 - 1) < 0.04 } && expected.count == 2 && real.count == 2, "\(expected) \(real)")
    s.audioFormat = .eac3
    let small = try await MediaInfo.read(Converter(info: info, settings: s, outputFolder: base, replaceExisting: true) { _ in }.run().file)
    check("E-AC-3", abs(Double(AudioSize.main(.eac3, info.audio[0], info, [:])!) / Double(small.audio[0].bytes ?? 1) - 1) < 0.02, "\(small.audio[0].bytes ?? 0)")
    check("not known yet", AudioSize.main(.alac, info.audio[0], info, [:]) == nil)
    func bytes(_ stream: String) throws -> Int64? {
        let info = try MediaInfo.parse(Data(#"{"streams":[{"codec_type":"video"},{"codec_type":"audio",\#(stream)}],"format":{"duration":"3842.2"}}"#.utf8), url: long)
        return info.audio[0].bytes
    }
    check("size from MakeMKV", try bytes(#""tags":{"NUMBER_OF_BYTES-eng":"1464112464","DURATION-eng":"01:04:02.255833333"}"#) == 1_464_112_464)
    check("size of a longer original is not used", try bytes(#""tags":{"NUMBER_OF_BYTES":"1464112464","DURATION":"02:04:02.2"}"#) == nil)
    check("text", AudioSize.text(1_682_580_805) == "1.7 GB" && AudioSize.text(368_900_000) == "369 MB" && AudioSize.text(999_000_000) == "1.0 GB")
}
try await part20()

print("Track names")
@MainActor func part21() async throws {
    let mkv = file("tracks.mkv"), base = file("tracks")
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    let texts = [file("full.srt"), file("signs.srt")]
    for t in texts { try "1\n00:00:01,000 --> 00:00:02,000\nHello\n".write(to: t, atomically: true, encoding: .utf8) }
    try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=d=6:s=320x180:r=24", "-f", "lavfi", "-i", "anoisesrc=d=6:r=48000", "-i", texts[0].path, "-i", texts[1].path, "-filter_complex", "[1:a]pan=5.1|c0=c0|c1=c0|c2=c0|c3=c0|c4=c0|c5=c0[x]", "-map", "0:v", "-map", "[x]", "-map", "2", "-map", "3", "-c:v", "libx264", "-c:a", "truehd", "-strict", "-2", "-c:s", "srt", "-metadata:s:a:0", "language=eng", "-metadata:s:s:0", "language=eng", "-metadata:s:s:0", "title=Full", "-metadata:s:s:1", "language=eng", "-metadata:s:s:1", "title=Zeichen für Öl", mkv.path]) { _ in }
    func titles(_ u: URL, _ kind: String) async throws -> [String] {
        try await ProcessRunner.output(Tools.locate("ffprobe"), ["-v", "error", "-select_streams", kind, "-show_entries", "stream_tags=title", "-of", "csv=p=0", u.path]).split(separator: "\n").map(String.init)
    }
    func apple(_ u: URL, _ kind: AVMediaCharacteristic) async throws -> [String] {
        try await AVURLAsset(url: u).loadMediaSelectionGroup(for: kind)?.options.map { $0.displayName(with: Locale(identifier: "en")) }.filter { !$0.hasSuffix(" Forced") } ?? []  // Apple lists each subtitle track twice
    }
    let info = try await MediaInfo.read(mkv)
    var s = JobSettings.suggested(for: info)
    (s.title, s.description, s.keepsTrueHD) = ("Tracks", String(repeating: "Long description. ", count: 30), true)
    let made = try await Converter(info: info, settings: s, outputFolder: base, replaceExisting: true) { _ in }.run()
    let audio = try await apple(made.file, .audible), subtitles = try await apple(made.file, .legible)
    check("audio names for Apple", audio == ["ALAC 5.1 - English", "TrueHD 5.1 - English"], "\(audio)")
    check("subtitle names for Apple", subtitles.count == 2 && zip(subtitles, ["Full", "Zeichen für Öl"]).allSatisfy { $0.contains($1) }, "\(subtitles)")
    let others = try await titles(made.file, "a") + titles(made.file, "s")
    check("names for other players", others == ["ALAC 5.1", "TrueHD 5.1", "Full", "Zeichen für Öl"], "\(others)")
    let content = try Data(contentsOf: made.file), moov = content.range(of: Data("moov".utf8))!.lowerBound, mdat = content.range(of: Data("mdat".utf8))!.lowerBound
    check("index stays at the start", moov < mdat)
    let tags = try await MediaInfo.read(made.file).tags
    check("placeholder is gone", tags["comment"] == nil && tags["synopsis"] == s.description.trimmingCharacters(in: .whitespaces) && made.quality.isIdentical, "\(tags)")
    let isComplete = await !Metadata.needsTrackNames(made.file)
    check("nothing to add", isComplete)

    // Which subtitles were made from pictures
    check("only recognized subtitles are marked", Converter.programs(info.subtitles).allSatisfy { $0 == nil } && Converter.programs([.init(id: 0, codec: "hdmv_pgs_subtitle", language: "eng", title: "", isSigns: false, bytes: 0)]) == ["Remuse, text recognition"])
    let marked = base.appendingPathComponent("marked.mp4")
    try FileManager.default.copyItem(at: made.file, to: marked)
    try TrackNames.write(to: marked, programs: [nil, "Remuse 2026.12, text recognition"])
    let report = try await FileReport.read(marked), names = try await apple(marked, .legible), left = try await titles(marked, "a") + titles(marked, "s")
    let same = try await ContentHash.stored(in: marked)?.check(marked).allSatisfy(\.isSame)
    check("program in the second subtitle track", report.subtitles.map { t in t.rows.first { $0.label == "Created by" }?.value } == [nil, "Remuse 2026.12, text recognition"] && report.subtitles.map { t in t.rows.contains { $0.label == "Created at" } } == [false, true])
    check("the rest stays as it was", left == others && names == subtitles && same == true, "\(left) \(names)")

    // As made by older versions
    let old = file("old names.mp4")
    try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-i", mkv.path, "-map", "0:v", "-map", "0:a", "-map", "0:a", "-map", "0:s:0", "-c:v", "copy", "-c:a", "alac", "-c:s", "mov_text", "-metadata:s:a:0", "title=First", "-metadata:s:a:1", "title=Second", "-metadata", "title=Old", old.path]) { _ in }
    func hash(_ u: URL) async throws -> String { try await ProcessRunner.output(Tools.locate("ffmpeg"), ["-v", "error", "-i", u.path, "-map", "0", "-c", "copy", "-f", "streamhash", "-"]) }
    let before = try await apple(old, .audible), hashBefore = try await hash(old), isMissing = await Metadata.needsTrackNames(old)
    _ = try await Metadata.update(old, [])
    let after = try await apple(old, .audible), single = try await apple(old, .legible), hashAfter = try await hash(old), isDone = await !Metadata.needsTrackNames(old)
    check("finished MP4s are updated", isMissing && isDone && before != after && after.map { $0.components(separatedBy: " - ")[0] } == ["First", "Second"] && hashBefore == hashAfter, "\(before) \(after)")
    check("one subtitle track keeps its language as name", single.count == 1 && !single[0].contains("Full"), "\(single)")
}
try await part21()

// MARK: Quality check and season folders
print("Quality check")
@MainActor func part22() async throws {
    let mkv = file("sound.mkv")
    try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=d=6:s=320x180:r=24", "-f", "lavfi", "-i", "anoisesrc=d=6:r=48000:a=0.3", "-filter_complex", "[1:a]asplit=2[a][b];[a]pan=7.1|c0=c0|c1=0.5*c0|c2=c0|c3=c0|c4=0.3*c0|c5=c0|c6=0.7*c0|c7=c0[x];[b]pan=5.1(side)|c0=c0|c1=c0|c2=c0|c3=c0|c4=0.4*c0|c5=c0[y]", "-map", "0:v", "-map", "[x]", "-map", "[y]", "-c:v", "libx264", "-bf", "3", "-c:a:0", "pcm_s24le", "-c:a:1", "ac3", mkv.path]) { _ in }
    let info = try await MediaInfo.read(mkv)
    var s = JobSettings()
    s.kind = .tvShow; s.series = "Show: X (2015)"; s.audioTrack = 0
    func convert(_ s: JobSettings, replace: Bool = true, _ base: URL) async throws -> ConversionResult {
        try await Converter(info: info, settings: s, outputFolder: base, replaceExisting: replace, useSeasonFolders: true) { _ in }.run()
    }
    let base = file("library")
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    let mixed = try await convert(s, base)
    check("7.1", mixed.quality == QualityCheck(video: .identical, audio: .mixedDown), "\(mixed.quality)")
    check("season folder", mixed.file.path.hasSuffix("library/Show X (2015)/Season 01/Show X (2015) - S01E01.mp4"), mixed.file.path)
    s.audioTrack = 1; s.testSeconds = 3
    let test = try await convert(s, base)
    check("5.1, first seconds only", test.quality.isIdentical, "\(test.quality)")
    do {
        let base = file("nas"), seen = Steps()
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        var c = Converter(info: info, settings: s, outputFolder: base, replaceExisting: false) { seen.all.append($0) }
        c.pretendedSpeed = 110
        let copied = try await c.run()
        let steps = seen.all.map(\.step), compared = steps.lastIndex(of: "Comparing with the original"), copying = steps.firstIndex(of: "Copying to destination")
        check("slow drive: compared before copying", compared != nil && copying != nil && compared! < copying!, "\(steps)")
        let playable = try await MediaInfo.read(copied.file)
        let files = try fm.contentsOfDirectory(atPath: base.path)
        check("slow drive: only the finished file", copied.quality.isIdentical && playable.audio.count == 1 && files == [copied.file.lastPathComponent], "\(files)")
    }
    s.audioFormat = .eac3; s.testSeconds = 0
    let lossy = try await convert(s, base)
    check("E-AC-3", lossy.quality == QualityCheck(video: .identical, audio: .lossy), "\(lossy.quality)")

    s.audioFormat = .alac
    do {
        // ffmpeg can't write VC-1, so another video plays its part
        let old = MediaInfo(url: info.url, duration: info.duration, videoCodec: "vc1", width: info.width, height: info.height, isHDR: false, frameRate: info.frameRate, title: "", tags: [:], audio: info.audio, subtitles: [])
        let base = file("vc1")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        await fails("VC-1 is not converted", containing: "VC-1") { _ = try await Converter(info: old, settings: s, outputFolder: base, replaceExisting: false) { _ in }.run() }
        let left = try fm.contentsOfDirectory(atPath: base.path)
        check("VC-1 leaves nothing behind, other video is fine", left.isEmpty && info.videoProblem == nil, "\(left)")
    }
    let a = QualityCheck.Checksums(video: "1", audio: "1")
    for (b, video, audio) in [("2", QualityCheck.Result.different, QualityCheck.Result.identical), ("1", .identical, .different)] {
        let q = QualityCheck(original: a, copy: .init(video: b, audio: b == "1" ? "2" : "1"), info: info, settings: s)
        check("difference is noticed (\(video), \(audio))", q.video == video && q.audio == audio && q.isDifferent && !q.isIdentical)
    }

    func path(_ base: String, _ s: JobSettings) -> String { SeasonFolder.path(for: s, in: URL(fileURLWithPath: base)).joined(separator: "/") }
    check("already in the season folder", path("/x/show x (2015)/season 1", s) == "" && path("/x/Other/Season 01", s) == "")
    check("in the series folder", path("/x/Show X (2015)", s) == "Season 01")
    check("in another season", path("/x/Show X (2015)/Season 02", s) == "../Season 01")
    var movie = JobSettings(); movie.title = "Movie"
    check("no season folder for movies", path("/x", movie) == "")
    s.season = 2
    try fm.createDirectory(at: base.appendingPathComponent("Show X (2015)/season 2"), withIntermediateDirectories: true)
    let second = try await convert(s, base)
    check("existing folder is used", second.file.path.contains("/season 2/"), second.file.path)
    s.season = 3; s.audioTrack = 9
    await fails("failed run in a new folder", containing: "ffmpeg failed") {
        _ = try await Converter(info: withMissingTrack(info, 9), settings: s, outputFolder: base, replaceExisting: true, useSeasonFolders: true) { _ in }.run()
    }
    check("empty folder is removed again", !fm.fileExists(atPath: base.appendingPathComponent("Show X (2015)/Season 03").path))
    check("other seasons are untouched", fm.fileExists(atPath: mixed.file.path))
}
try await part22()

print("Audio names")
@MainActor func part23() async throws {
    let ff = try Tools.locate("ffmpeg")
    func sample(_ name: String, _ titles: [String], codec: String = "alac", _ more: [String] = []) async throws -> URL {
        let out = file(name)
        var a = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=d=3:s=320x180:r=24", "-f", "lavfi", "-i", "anoisesrc=d=3:r=48000", "-map", "0:v"]
        for _ in titles { a += ["-map", "1:a"] }
        a += ["-c:v", "libx264", "-c:a", codec]
        for (n, t) in titles.enumerated() where !t.isEmpty { a += ["-metadata:s:a:\(n)", "title=\(t)"] }
        try await ProcessRunner.run(ff, a + more + [out.path]) { _ in }
        return out
    }
    func hash(_ u: URL) async throws -> String { try await ProcessRunner.output(ff, ["-v", "error", "-i", u.path, "-map", "0", "-c", "copy", "-f", "streamhash", "-"]) }
    for (label, more) in [("index first", ["-movflags", "+faststart"]), ("index last", [])] {
        let u = try await sample("names.mp4", ["DTS-HD MA 5.1", "Surround", "Commentary (DTS 2.0)"], more)
        let before = try Data(contentsOf: u), hashBefore = try await hash(u)
        let changes = try await AudioNames.fix(MediaInfo.read(u))
        let after = try Data(contentsOf: u), info = try await MediaInfo.read(u), hashAfter = try await hash(u)
        check("\(label): names", info.audio.map(\.title) == ["ALAC Mono", "Surround", "Commentary - ALAC Mono"] || info.audio.map(\.title)[0...1] == ["ALAC Mono", "Surround"], "\(info.audio.map(\.title))")
        check("\(label): only names changed", changes.count == 2 && before.count == after.count && differences(before, after) < 80 && hashAfter == hashBefore)
        let handlers = try await ProcessRunner.output(Tools.locate("ffprobe"), ["-v", "error", "-select_streams", "a", "-show_entries", "stream_tags=handler_name", "-of", "csv=p=0", u.path])
        check("\(label): second name field", handlers.split(separator: "\n").first == "ALAC Mono", handlers)
        // The bytes before the name must stay zero, as ffmpeg writes them
        check("\(label): reserved fields untouched", after.range(of: Data("soun".utf8) + Data(count: 12) + Data("ALAC Mono\0".utf8)) != nil)
        check("\(label): nothing left to do", try await AudioNames.changes(for: MediaInfo.read(u)).isEmpty)
    }
    let tight = try await sample("tight.mp4", ["DTS"])
    _ = try await AudioNames.fix(MediaInfo.read(tight))
    let tightInfo = try await MediaInfo.read(tight)
    check("no room: wrong name is taken out", tightInfo.audio[0].title.isEmpty, tightInfo.audio[0].title)
    let eac3 = try await sample("eac3.mp4", ["TrueHD Atmos 7.1"], codec: "eac3")
    _ = try await AudioNames.fix(MediaInfo.read(eac3))
    check("E-AC-3", try await MediaInfo.read(eac3).audio[0].title == "E-AC-3 Mono")
    check("Dolby fits E-AC-3", try await AudioNames.changes(for: MediaInfo.read(sample("ok.mp4", ["Dolby Digital Plus"], codec: "eac3"))).isEmpty)
    check("right name is kept", try await AudioNames.changes(for: MediaInfo.read(sample("ok2.mp4", ["ALAC 5.1"]))).isEmpty)
    check("MKV is never changed", try await AudioNames.changes(for: MediaInfo.read(sample("x.mkv", ["DTS"]))).isEmpty)
    let locked = try await sample("locked.mp4", ["DTS-HD MA 5.1"]), content = try Data(contentsOf: locked)
    try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: locked.path)
    await fails("write-protected file", containing: "permission") { _ = try await AudioNames.fix(MediaInfo.read(locked)) }
    check("write-protected file unchanged", try Data(contentsOf: locked) == content)
}
try await part23()

print("Metadata")
@MainActor func part24() async throws {
    let ff = try Tools.locate("ffmpeg")
    try await ProcessRunner.run(ff, ["-v", "error", "-f", "lavfi", "-i", "color=red:s=64x64", "-frames:v", "1", file("cover.png").path]) { _ in }
    func make(_ name: String, _ more: [String]) async throws -> URL {
        try await ProcessRunner.run(ff, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=d=3:s=1280x720:r=24", "-f", "lavfi", "-i", "anoisesrc=d=3:r=48000", "-i", file("cover.png").path, "-map", "0:v", "-map", "1:a", "-c:v:0", "libx264", "-preset", "ultrafast", "-c:a", "alac"] + more + [file(name).path]) { _ in }
        return file(name)
    }
    func hash(_ u: URL) async throws -> String { try await ProcessRunner.output(ff, ["-v", "error", "-i", u.path, "-map", "0:v:0", "-map", "0:a", "-c", "copy", "-f", "framemd5", "-"]) }
    func apple(_ u: URL) async throws -> [String: String] {
        var found: [String: String] = [:]
        for m in try await AVURLAsset(url: u).load(.metadata) {
            guard let id = m.identifier?.rawValue else { continue }
            if let t = try await m.load(.stringValue) { found[id] = t } else if let d = try await m.load(.dataValue) { found[id] = "\(d.count) bytes" }
        }
        return found
    }
    for (label, more) in [("tags and cover", ["-map", "2:v", "-c:v:1", "copy", "-disposition:v:1", "attached_pic", "-movflags", "+faststart", "-metadata", "title=Pilot", "-metadata", "genre=Horror", "-metadata", "comment=Mine"]), ("index last", [])] {
        let u = try await make("Show (2015) - S01E02.mp4", more), before = try await hash(u), bytes = try Data(contentsOf: u)
        var info = try await MediaInfo.read(u)
        var s = Metadata.settings(of: info)
        let base = s, hasTags = label == "tags and cover"
        check("\(label): read", s.kind == .tvShow && s.series == "Show (2015)" && s.episode == 2 && s.genre == (hasTags ? "Horror" : "") && s.episodeTitle == (hasTags ? "Pilot" : ""))
        s.description = "Größe & Mut. " + String(repeating: "Lang ", count: 80); s.network = "AT-X"; s.date = "2015-02-03"
        if !hasTags { s.genre = "Drama" }
        let changes = Metadata.changes(for: info, settings: s, base: base)
        check("\(label): only gaps are filled", !changes.contains { hasTags && ["title", "genre"].contains($0.key) } && changes.contains { $0.key == "show" } && changes.contains { $0.key == "hd_video" && $0.value == "1" }, "\(changes.map(\.key))")
        info = try await Metadata.update(u, changes)
        let t = info.tags, a = try await apple(u)
        check("\(label): written", t["show"] == "Show (2015)" && t["season_number"] == "1" && t["episode_sort"] == "2" && t["episode_id"] == "S01E02" && t["media_type"] == "10" && t["network"] == "AT-X" && t["date"] == "2015-02-03" && t["synopsis"] == s.description.trimmingCharacters(in: .whitespaces), "\(t)")
        check("\(label): others kept", t["title"] == (hasTags ? "Pilot" : "Show (2015) - S01E02") && t["genre"] == (hasTags ? "Horror" : "Drama") && t["comment"] == (hasTags ? "Mine" : nil))
        check("\(label): Apple reads it", a["itsk/tvsh"] == "Show (2015)" && a["itsk/%A9day"] == "2015-02-03" && a["itsk/desc"]?.hasPrefix("Größe & Mut.") == true && a["itsk/tvnn"] == "AT-X" && (!hasTags || a["itsk/covr"]?.hasSuffix("bytes") == true), "\(a)")
        check("\(label): video and audio unchanged", try await hash(u) == before)
        check("\(label): only added", try differences(bytes, Data(contentsOf: u)) == 4)
        check("\(label): complete now", Metadata.changes(for: info, settings: Metadata.settings(of: info), base: Metadata.settings(of: info)).isEmpty, "\(Metadata.changes(for: info, settings: Metadata.settings(of: info), base: Metadata.settings(of: info)))")
        // Edited by hand
        var e = Metadata.settings(of: info)
        let stored = e
        e.episodeTitle = "New"; e.genre = ""; e.description = "Short"
        let edits = Metadata.changes(for: info, settings: e, base: stored)
        check("\(label): only edits", Set(edits.map(\.key)) == ["title", "genre", "description", "synopsis"], "\(edits.map(\.key))")
        info = try await Metadata.update(u, edits)
        check("\(label): edited", info.tags["title"] == "New" && Metadata.settings(of: info).episodeTitle == "New" && info.tags["genre"] == nil && info.tags["synopsis"] == "Short" && info.tags["network"] == "AT-X", "\(info.tags)")
        check("\(label): still unchanged", try await hash(u) == before)
    }

    // Without any tag boxes, and with an unusual end
    let bare = try await make("Film (2020).mp4", [])
    var data = try Data(contentsOf: bare)
    let udta = data.range(of: Data("udta".utf8), options: .backwards)!
    data.replaceSubrange(udta, with: Data("free".utf8))
    try data.write(to: bare)
    var info = try await MediaInfo.read(bare)
    check("bare file has no tags", info.tags["encoder"] == nil)
    let film = Metadata.settings(of: info)
    info = try await Metadata.update(bare, Metadata.changes(for: info, settings: film, base: film))
    check("tags without a tag box", info.tags["title"] == "Film (2020)" && info.tags["media_type"] == "9" && info.tags["date"] == "2020" && info.tags["show"] == nil, "\(info.tags)")
    try (Data(contentsOf: bare) + Data("rest".utf8)).write(to: bare)
    let odd = try Data(contentsOf: bare)
    await fails("odd end is refused", containing: "not supported") { _ = try await Metadata.update(bare, [.init(key: "genre", value: "Drama")]) }
    check("odd file unchanged", try Data(contentsOf: bare) == odd)

    let tagged = MediaInfo(url: URL(fileURLWithPath: "/x/Other Name.mp4"), duration: 9, videoCodec: "h264", width: 1920, height: 1080, isHDR: false, frameRate: 24, title: "Movie (1999)", tags: ["title": "Movie (1999)", "media_type": "9", "description": "Old", "date": "1999", "genre": "Drama", "hd_video": "2"], audio: info.audio, subtitles: [])
    let m = Metadata.settings(of: tagged)
    check("tags win over the file name", m.title == "Movie" && m.year == "1999" && m.description == "Old")
    func corrected(_ name: String, _ tags: [String: String]) -> (JobSettings, [String]) {
        let i = MediaInfo(url: URL(fileURLWithPath: "/x/\(name).mp4"), duration: 9, videoCodec: "h264", width: 1920, height: 1080, isHDR: false, frameRate: 24, title: "", tags: tags, audio: info.audio, subtitles: [])
        let stored = Metadata.settings(of: i), s = Metadata.corrected(stored, by: i)
        return (s, Metadata.changes(for: i, settings: s, base: stored).filter { tags[$0.key] != nil }.map { "\($0.key)=\($0.value)" }.sorted())
    }
    let devil = corrected("The Testament of Sister New Devil (2015) - S01E10 - Plaintive Betrayal", ["show": "The Testament of Sister New Devil (2025)", "title": "The Testament of Sister New Devil (2025) - S01E10 - Plaintive Betrayal", "media_type": "10", "season_number": "1", "episode_sort": "10"])
    check("year from the file name", devil.0.series == "The Testament of Sister New Devil (2015)" && devil.0.episodeTitle == "Plaintive Betrayal" && devil.1 == ["show=The Testament of Sister New Devil (2015)", "title=Plaintive Betrayal"], "\(devil)")
    let long = ["show": "Show", "title": "Show - S01E02 - Pilot", "media_type": "10", "season_number": "1", "episode_sort": "2"]
    check("long title is shortened", corrected("Show - S01E02 - Pilot", long).1 == ["title=Pilot"], "\(corrected("Show - S01E02 - Pilot", long).1)")
    check("short title is kept", corrected("Show - S01E02 - Pilot", long.merging(["title": "Pilot"]) { $1 }).1.isEmpty)
    check("number stays without an episode title", corrected("Show - S01E02", long.merging(["title": "Show - S01E02"]) { $1 }).1.isEmpty)
    check("movie year from the file name", corrected("Film A (2001)", ["title": "Film: A (2011)", "media_type": "9"]).1 == ["title=Film: A (2001)"])
    check("other names are kept", corrected("English (2015) - S01E01", ["show": "Nihongo (2014)", "media_type": "10"]).1.isEmpty && corrected("Show (2015) - S01E01", ["show": "Show", "media_type": "10"]).1.isEmpty)
    check("nothing missing", Metadata.changes(for: tagged, settings: m, base: m).isEmpty, "\(Metadata.changes(for: tagged, settings: m, base: m))")
}
try await part24()

print("Remembered corrections")
@MainActor func part25() async throws {
    func cue(_ old: String, _ new: String) -> SubtitleCue { SubtitleCue(start: 0, end: 1, text: new, original: old) }
    let words = Corrections.learn(from: [
        cue("Basana, wait!", "Basara, wait!"), cue("It's Mlo's\nturn", "It's Mio's\nturn"), cue("the end", "they end"), cue("HighSchool", "High School"), cue("same", "same"),
    ]) { ["the", "wait"].contains($0) }
    check("learned words", words == ["Basana": "Basara", "Mlo": "Mio"], "\(words)")
    check("suggestion", Corrections.apply(words, to: "- Basana's here.\n- Mlo, \"Basana\"!") == "- Basara's here.\n- Mio, \"Basara\"!")
    check("only whole words", Corrections.apply(words, to: "Basanas Mlox") == nil)
    let store = Corrections(file: file("words/corrections.json"))
    try store.save(words, series: "Show (2015)")
    try store.save(["Abc": "Abd"], series: "Other")
    check("remembered per series", store.load(series: "show (2015) ") == words && store.load(series: "Other").count == 1 && store.load(series: "New").isEmpty)
    try store.save([:], series: "Other")
    check("forgotten", store.load(series: "Other").isEmpty && store.load(series: "Show (2015)") == words)
    try Data("broken".utf8).write(to: store.file)
    await fails("unreadable file is not overwritten", containing: "format") { try store.save(["Abc": "Abd"], series: "Other") }
    check("still there", try Data(contentsOf: store.file) == Data("broken".utf8))
}
try await part25()

print(failures == 0 ? "All checks passed" : "\(failures) checks failed")
try? fm.removeItem(at: dir)
exit(failures == 0 ? 0 : 1)
