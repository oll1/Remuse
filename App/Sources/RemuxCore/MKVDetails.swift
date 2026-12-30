import Foundation

/// Title, series, description and so on in MKVs. Matroska has its own names for them, with a level for series (70), season (60) and film or episode (50).
/// Apple's type, HD/4K flag and episode ID are not stored, because they follow from the rest.
public enum MKVDetails {
    struct Tag: Equatable { let level: Int, name: String }

    /// `probe` is how ffprobe calls it, in lower case. There is no standard name for the network.
    private static let names: [(apple: String, tag: Tag, probe: String)] = [
        ("show", .init(level: 70, name: "TITLE"), "collection/title"), ("network", .init(level: 70, name: "NETWORK"), "collection/network"),
        ("season_number", .init(level: 60, name: "PART_NUMBER"), "season/part_number"), ("episode_sort", .init(level: 50, name: "PART_NUMBER"), "track"),
        ("date", .init(level: 50, name: "DATE_RELEASED"), "date_released"), ("genre", .init(level: 50, name: "GENRE"), "genre"),
        ("synopsis", .init(level: 50, name: "SUMMARY"), "summary"), ("description", .init(level: 50, name: "DESCRIPTION"), "description"),
        (JobSettings.tmdbTag, .init(level: 50, name: "TMDB"), "tmdb"),
    ]
    private static let onlySeries = ["show", "network", "season_number", "episode_sort"]

    // MARK: Reading

    /// The tags of an MKV with the names that MP4s have. What is not known stays.
    static func translated(_ tags: [String: String], flag: Int) -> [String: String] {
        var rest = Dictionary(tags.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a }), found: [String: String] = [:]
        for name in names where name.apple != "episode_sort" || !(found["show"] ?? "").isEmpty {
            if let value = rest.removeValue(forKey: name.probe), !value.isEmpty { found[name.apple] = value }
        }
        if let long = found["synopsis"], found["description"] == nil { found["description"] = JobSettings.short(long) }
        guard !found.isEmpty else { return rest }
        let isSeries = found["show"] != nil || found[JobSettings.tmdbTag]?.hasPrefix("tv/") == true
        found["media_type"] = isSeries ? "10" : "9"
        found["hd_video"] = "\(flag)"
        if isSeries, let season = Int(found["season_number"] ?? ""), let episode = Int(found["episode_sort"] ?? "") { found["episode_id"] = String(format: "S%02dE%02d", season, episode) }
        return rest.merging(found) { _, new in new }
    }

    /// Fills in what the MKV says. Nil when it says nothing, or when the file has the name of something else by now.
    static func settings(of info: MediaInfo, named: JobSettings) -> JobSettings? {
        guard MKVTags.isSupported(info.url) else { return nil }
        let tags = translated(info.tags, flag: 0)
        func tag(_ key: String) -> String { tags[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        guard !tag("media_type").isEmpty else { return nil }
        var s = named
        if !tag("show").isEmpty {
            guard let season = Int(tag("season_number")), let episode = Int(tag("episode_sort")) else { return nil }
            // Renamed because the number was wrong
            if named.kind == .tvShow, (named.season, named.episode) != (season, episode) { return nil }
            (s.kind, s.series, s.season, s.episode) = (.tvShow, tag("show"), season, episode)
            s.episodeTitle = Metadata.episodeTitle(info.title, of: s) ?? s.episodeTitle
        } else if named.kind == .movie, let m = info.title.wholeMatch(of: #/(.+?) *\(((?:19|20)\d{2})\)/#) {
            // Other titles are often only the name of the disc or of a download
            if !named.year.isEmpty, named.year != m.2, named.title.lowercased() != m.1.lowercased() { return nil }
            (s.title, s.year) = (String(m.1), String(m.2))
        }
        s.description = tag("synopsis").isEmpty ? tag("description") : tag("synopsis")
        s.date = tag("date"); s.genre = tag("genre"); s.network = tag("network")
        s.useTMDB(tag(JobSettings.tmdbTag))
        return s
    }

    // MARK: Writing

    /// Details and cover exactly as they are in an MP4
    public static func copy(from mp4: URL, to mkv: URL) async throws {
        let info = try await MediaInfo.read(mp4)
        let known = Set(names.map(\.apple) + ["title", "media_type"])
        let values = info.tags.filter { known.contains($0.key) && !$0.value.isEmpty }
        let cover = info.hasCover ? try await Poster.inside(mp4) : nil
        guard values.contains(where: { $0.key != "media_type" }) || cover != nil else { throw RemuxError("There are no details in \(mp4.lastPathComponent).") }
        try await write(values, cover, to: mkv)
    }

    public static func write(_ settings: JobSettings, poster: Poster? = nil, to mkv: URL) async throws {
        try await write(Dictionary(settings.tags.map { tag in
            let i = tag.firstIndex(of: "=")!
            return (String(tag[..<i]), String(tag[tag.index(after: i)...]))
        }, uniquingKeysWith: { a, _ in a }), poster, to: mkv)
    }

    /// Only these. All other details stay as they are.
    static func write(_ changes: [Metadata.Change], poster: Poster?, to mkv: URL) async throws {
        try await write(Dictionary(changes.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a }), poster, to: mkv)
    }

    private static func write(_ values: [String: String], _ cover: Poster?, to url: URL) async throws {
        guard MKVTags.isSupported(url) else { throw RemuxError("This is not an MKV.") }
        guard FileManager.default.isWritableFile(atPath: url.path) else { throw RemuxError("\(url.lastPathComponent) is write-protected.") }
        // XML can't store other control characters
        var values = values.mapValues { text in
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            return String(String.UnicodeScalarView(lines.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" })).trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.value.isEmpty }
        if values["synopsis"] == nil { values["synopsis"] = values["description"] }
        // Can be made again from the long one
        if let long = values["synopsis"], values["description"] == JobSettings.short(long) || values["description"] == long { values["description"] = nil }

        var drop: [Tag] = [], add: [(Tag, String)] = []
        for name in names { if let value = values[name.apple] { add.append((name.tag, value)) } }
        // Other names for the same
        for (key, others) in [("title", ["TITLE"]), ("date", ["DATE"]), ("synopsis", ["DESCRIPTION", "SYNOPSIS"])] where values[key] != nil {
            drop += others.map { Tag(level: 50, name: $0) }
        }
        // The ID would still say that it is an episode
        if values["media_type"] == "9" { drop += names.filter { onlySeries.contains($0.apple) || $0.apple == JobSettings.tmdbTag }.map(\.tag) }
        let before = try await MediaInfo.read(url), (title, dropped, added, wanted) = (values["title"], drop, add, values)
        // Not stopped halfway when the task is cancelled
        try await Task.detached { try await MKVTags.edit(url, before, title: title, drop: dropped, add: added, cover: cover) { after in
            let now = translated(after.tags, flag: 0)
            return (title == nil || after.title == title) && names.allSatisfy { name in wanted[name.apple].map { now[name.apple]?.trimmingCharacters(in: .whitespacesAndNewlines) == $0 } ?? true }
        } }.value
    }
}
