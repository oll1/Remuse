import Foundation

public enum MediaKind: String, CaseIterable, Sendable { case movie, tvShow }
public enum AudioFormat: String, CaseIterable, Sendable {
    case alac, eac3
    /// Copies the main track when it is TrueHD, otherwise the same as ALAC. Apple devices then have no sound.
    case trueHD
}

public struct JobSettings: Sendable, Equatable {
    public var kind = MediaKind.movie
    public var title = "", year = "", quality = ""  // movie; the quality only appears in the file name
    /// The version of a movie, such as "Director's Cut". Empty for the usual one.
    public var edition = ""
    public var series = "", season = 1, episode = 1, episodeTitle = ""  // TV show
    public var description = "", genre = "", network = ""
    public var date = ""  // release or first broadcast, e.g. 2015-01-31
    /// The movie or series on TMDB, such as "movie/916224" or "tv/1399". Matroska has the same form.
    public private(set) var tmdb = ""
    /// The first track, which players use by default
    public var audioTrack = 0
    /// More tracks, for example in another language
    public var extraAudio: Set<Int> = []
    public var audioFormat = AudioFormat.alac
    public var subtitles: Set<Int> = []
    /// Adds the main track once more, unchanged, when it is TrueHD. Apple players skip it, others play it with Atmos.
    public var keepsTrueHD = false
    /// Writes Dolby Vision profile 8.1 for Apple devices
    public var keepsDolbyVision = false
    public var testSeconds = 0  // 0 = everything
    public init() {}

    /// In the order of the MP4
    public var audioTracks: [Int] { [audioTrack] + extraAudio.subtracting([audioTrack]).sorted() }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func fileSafe(_ s: String) -> String { trimmed(s.filter { !"\\/:*?\"<>|".contains($0) }) }

    /// What is still missing before the file can be converted.
    public var problem: String? {
        if kind == .movie { return fileSafe(title).isEmpty ? "Enter a title" : nil }
        return fileSafe(series).isEmpty ? "Enter the series name" : nil
    }

    var seriesFolderName: String { fileSafe(series) }
    var episodeID: String { String(format: "S%02dE%02d", season, episode) }
    private var parts: [String] {
        if kind == .movie { return [trimmed(title) + (trimmed(year).isEmpty ? "" : " (\(trimmed(year)))"), trimmed(edition)].filter { !$0.isEmpty } }
        return [trimmed(series), episodeID, trimmed(episodeTitle)].filter { !$0.isEmpty }
    }

    public var fileName: String { name + (testSeconds > 0 ? " (test \(testSeconds) s)" : "") + ".mp4" }
    /// Without extension
    public var name: String {
        (parts + (kind == .movie ? [quality] : [])).map(fileSafe).filter { !$0.isEmpty }.joined(separator: " - ")
    }

    var tags: [String] {
        let title = "title=" + (kind == .tvShow && !trimmed(episodeTitle).isEmpty ? trimmed(episodeTitle) : parts.joined(separator: " - "))
        if kind == .movie { return [title, "media_type=9"] + detailTags }
        return [title, "show=\(trimmed(series))", "season_number=\(season)", "episode_sort=\(episode)", "episode_id=\(episodeID)", "media_type=10"] + detailTags
    }

    private var detailTags: [String] {
        let released = trimmed(date).isEmpty && kind == .movie ? trimmed(year) : trimmed(date)
        let values = [("date", released), ("genre", trimmed(genre)), ("network", kind == .tvShow ? trimmed(network) : "")]
        return (tmdbID == nil ? [] : ["\(Self.tmdbTag)=\(tmdb)"]) + descriptionTags + values.filter { !$0.1.isEmpty }.map { "\($0.0)=\($0.1)" }
    }

    /// Apple has a short description (up to 255 bytes) and a long one
    private var descriptionTags: [String] {
        let text = trimmed(description)
        if text.isEmpty { return [] }
        return ["description=\(Self.short(text))", "synopsis=\(text)"]
    }

    static func short(_ text: String) -> String {
        guard text.utf8.count > 255 else { return text }
        var short = text
        while short.utf8.count > 252 { short.removeLast() }
        if let space = short.lastIndex(of: " ") { short = String(short[..<space]) }
        return short + "…"
    }

    // MARK: TMDB

    /// Tag for `tmdb` in MP4s. It is not one of Apple's.
    static let tmdbTag = "TMDB_ID"
    private var tmdbStart: String { kind == .movie ? "movie/" : "tv/" }
    /// Nil when nothing was chosen or found yet, or when it belongs to the other kind
    public var tmdbID: Int? {
        get { tmdb.hasPrefix(tmdbStart) ? Int(tmdb.dropFirst(tmdbStart.count)) : nil }
        set { tmdb = newValue.map { "\(tmdbStart)\($0)" } ?? "" }
    }
    /// From a tag. Anything else than an ID of the same kind is ignored.
    mutating func useTMDB(_ tag: String) {
        tmdb = trimmed(tag)
        tmdbID = tmdbID.flatMap { $0 > 0 ? $0 : nil }
    }
    /// The page of an ID on TMDB
    public static func tmdbPage(_ id: String) -> URL? { id.wholeMatch(of: #/(movie|tv)/[1-9][0-9]*/#) == nil ? nil : URL(string: "https://www.themoviedb.org/\(id)") }

    // MARK: Suggestions from the file name

    /// Understands "Movie (Year) - Quality" and "Show (Year) - S01E02 - Episode Title", and also
    /// "Show.Name.S01E02.1080p" or "Movie.Name.1999.UHD". Raw MakeMKV files ("Name_t00")
    /// use the title stored on the disc if there is one.
    public static func suggested(for info: MediaInfo) -> JobSettings {
        var s = named(info.url, title: info.title)
        s.audioTrack = info.preferredAudio
        s.subtitles = info.preferredSubtitles
        return s
    }

    /// Only the names. `title` is the one stored in the file.
    static func named(_ url: URL, title: String = "") -> JobSettings {
        var s = JobSettings()
        var name = url.deletingPathExtension().lastPathComponent
        if let raw = name.firstMatch(of: #/[_ -]+t\d{2,}$/#) {
            name = title.isEmpty ? String(name[..<raw.range.lowerBound]) : title
        }
        let marked = Edition.split(braces: name)
        name = marked.rest
        // Dots and underscores only stand for spaces when there are no real ones ("Mr. Robot")
        if !name.contains(" ") { name = name.replacingOccurrences(of: "[._]+", with: " ", options: .regularExpression) }

        let numbering = name.firstMatch(of: #/(?i)(?:^|[ (\[_-])S(\d{1,2})[ ._]?E(\d{1,3})(?!\d)/#).map { ($0.range, $0.1, $0.2) }
            ?? name.firstMatch(of: #/(?i)(?:^|[ (\[_-])(\d{1,2})x(\d{2,3})(?!\d)/#).map { ($0.range, $0.1, $0.2) }
        if let (range, season, episode) = numbering {
            s.kind = .tvShow
            s.series = trimmedName(name[..<range.lowerBound])
            s.season = Int(season) ?? 1
            s.episode = Int(episode) ?? 1
            s.episodeTitle = splitQuality(afterDash(name[range.upperBound...])).name
            return s
        }

        // The year in brackets, else a free-standing one that is not the start of the name
        let year = name.matches(of: #/[(\[]((?:19|20)\d{2})[)\]]/#).last.map { ($0.range, $0.1) }
            ?? name.matches(of: #/ ((?:19|20)\d{2})(?= |$)/#).last.map { ($0.range, $0.1) }
        if let (range, value) = year, !trimmedName(name[..<range.lowerBound]).isEmpty {
            s.title = trimmedName(name[..<range.lowerBound])
            s.year = String(value)
            let end = Edition.split(end: String(name[range.upperBound...]))
            s.edition = end.edition
            s.quality = afterDash(end.rest[...])
        } else {
            (s.title, s.quality) = splitQuality(trimmedName(name[...]))
        }
        if s.edition.isEmpty { (s.title, s.edition) = Edition.split(title: s.title) }
        if !marked.edition.isEmpty { s.edition = marked.edition }
        return s
    }

    /// Title, year and version as they are stored in files: "Film (1982) - Director's Cut"
    mutating func useMovieTitle(_ text: String) {
        var found = (title: text, edition: "")
        if let m = text.wholeMatch(of: #/(.+?) *\(((?:19|20)\d{2})\)(?: [-–] (.+))?/#), m.3.map({ Self.quality(in: String($0)) == nil }) ?? true {
            (found.title, year) = (String(m.1), String(m.2))
            found.edition = m.3.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        }
        if found.edition.isEmpty { found = Edition.split(title: found.title) }
        title = found.title
        // Otherwise the one in the name of the file stays
        if !found.edition.isEmpty { edition = found.edition }
    }

    /// "1080p" at the end of the name of an episode
    static func quality(in name: String) -> String? {
        let quality = splitQuality(name).quality
        return quality.isEmpty ? nil : quality
    }

    private static func trimmedName(_ t: Substring) -> String { t.trimmingCharacters(in: CharacterSet(charactersIn: " -–_([")) }

    /// "Rest" from " - Rest"; other text after the year or number is not part of the pattern
    private static func afterDash(_ t: Substring) -> String {
        guard let m = t.firstMatch(of: #/^[ )\]]*[-–] +(.+)$/#) else { return "" }
        return m.1.trimmingCharacters(in: .whitespaces)
    }

    /// Splits "Name - 1080p" when the last part looks like a quality
    private static func splitQuality(_ t: String) -> (name: String, quality: String) {
        let looksLikeQuality = #/(?i)^(?:.* )?(?:\d{3,4}[pi]|[48]K|UHD|HDR(?:10)?\+?|Blu-?ray|BD|DVD|WEB(?:-?DL|-?Rip)?|Remux)(?: .*)?$/#
        if t.wholeMatch(of: looksLikeQuality) != nil, t.count < 8 { return ("", t) }
        guard let dash = t.range(of: " - ", options: .backwards) ?? t.range(of: " – ", options: .backwards) else { return (t, "") }
        let last = String(t[dash.upperBound...])
        return last.wholeMatch(of: looksLikeQuality) != nil ? (String(t[..<dash.lowerBound]), last) : (t, "")
    }
}
