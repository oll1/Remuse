import Foundation

/// All videos of a folder in one list: what they contain, what is missing, and what is there twice
public enum Library {
    public struct File: Sendable, Identifiable {
        public let url: URL
        /// From the tags of an MP4, otherwise from the name of the file
        var settings: JobSettings
        /// The same as the first one, except for "S01E01-E02"
        var lastEpisode: Int
        public internal(set) var report: FileReport?
        public internal(set) var error: String?
        /// To see later whether the file was changed
        var stamp: String
        /// An MKV that Remuse can turn into an MP4
        var canConvert = false
        /// Found by the damage check
        public var damage: String?
        /// Made with "Only convert the first 60 seconds"
        let isTest: Bool
        public var id: URL { url }
        var type: String { url.pathExtension.uppercased() }

        /// Only from its name and folder
        public init(_ url: URL) {
            self.url = url
            isTest = url.deletingPathExtension().lastPathComponent.contains(#/\(test \d+ s\)$/#)
            stamp = ""
            settings = JobSettings.named(url)
            lastEpisode = 0
            use(settings)
        }

        mutating func use(_ new: JobSettings) {
            settings = new
            if settings.kind == .tvShow, settings.series.isEmpty {
                // "Show/Season 01/S01E02.mkv"
                let folder = url.deletingLastPathComponent(), isSeason = folder.lastPathComponent.wholeMatch(of: SeasonFolder.anySeason) != nil
                settings.series = (isSeason ? folder.deletingLastPathComponent() : folder).lastPathComponent
            }
            lastEpisode = settings.episode
            let name = url.deletingPathExtension().lastPathComponent
            if let m = name.firstMatch(of: #/(?i)S\d{1,2}[ ._]?E(\d{1,3})(?:(?:-?E\d{1,3})*-?E|-)(\d{1,3})(?![\dpi])/#), Int(m.1) == settings.episode, let last = Int(m.2), last > settings.episode, last - settings.episode < 10 {
                lastEpisode = last
            }
        }

        public static func read(_ url: URL) async -> File {
            var file = File(url)
            file.stamp = stamp(url)
            do {
                async let reading = FileReport.read(url)
                // Nil for files without sound, which can't be converted
                let info = try? await MediaInfo.read(url), isFinished = Metadata.isSupported(url)
                if let info { file.use(Metadata.known(info).settings) }
                file.canConvert = info.map { $0.videoProblem == nil } == true && url.pathExtension.lowercased() == "mkv"
                var report = try await reading
                if isFinished, let info { report.repairs = await FileReport.repairs(of: info) }
                // Which kind of second layer it is decides about the score
                if report.canReadDolby, report.dolby?.hasSecondLayer == true { report.details = try? await report.readDetails() }
                file.report = report
            } catch { file.error = error.localizedDescription }
            return file
        }

        private static func stamp(_ url: URL) -> String {
            let a = try? FileManager.default.attributesOfItem(atPath: url.path)
            return "\(a?[.size] ?? "") \((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
        /// Doesn't have to be read again
        public var isCurrent: Bool { report != nil && stamp == Self.stamp(url) }
    }

    /// How a file compares to the others of the same film or episode
    public enum Copy: Sendable, Equatable { case best, equal, worse(best: Int) }

    /// A file, or episodes that are missing
    public struct Row: Sendable, Identifiable {
        public let id: String
        public let name: String
        public internal(set) var file: File?
        /// Place in the list by name
        public internal(set) var order = 0
        /// Number of missing episodes, or 1 for a whole season
        public internal(set) var missing = 0
        /// -1 for files that could not be read and missing episodes
        public internal(set) var points = -1
        public internal(set) var problems: [FileReport.Problem] = []
        /// Other files with the same film or episode
        public internal(set) var others: [URL] = []
        public internal(set) var copy: Copy?
        /// An MKV without an MP4 in the list. Only the best one, when there are several.
        public internal(set) var needsMP4 = false
        /// The same for all files of a series or film
        var key = ""
        /// Nil for movies
        var season: Int?
        /// The row stands for a whole season
        var isMissingSeason = false
        /// TMDB knows the episodes of this season
        var isOnTMDB = false
        /// Differs from the rest of its season
        public internal(set) var isOdd = false
        /// The mark of an encoder comes from the disc
        var isDisc = false
        /// Everything that can be searched
        var searchText = ""
        /// This is not a file, but the line above several of them
        public internal(set) var heading: Heading?
        /// Another episode fits the length better
        var hasWrongLength = false
        /// Why the details of TMDB may be the wrong ones
        public var reloadWarning: String? {
            guard let file else { return nil }
            if hasWrongLength { return "The length fits another episode better, so check the number first." }
            return file.settings.kind == .tvShow && file.lastEpisode > file.settings.episode ? "This file has several episodes, but TMDB describes each one on its own." : nil
        }
        /// The details can be looked up again
        public var canReload: Bool { file.map { $0.report?.canReload == true && !$0.isTest } ?? false }
        /// Than another copy of the same film
        var hasOtherLength = false
        public var isEpisode: Bool { file?.settings.kind == .tvShow }

        /// Another name that fits the details of an MP4
        public var renaming: Renaming? {
            guard let file, file.report != nil, file.lastEpisode == file.settings.episode || file.settings.kind == .movie else { return nil }
            return Renaming.suggestion(for: file.url, file.settings, isUnsure: hasWrongLength)
        }

        // Stored, because a long list needs them all the time
        public internal(set) var picture = "", sound = "", apple = ""
        public var bytes: Int64 { heading?.bytes ?? file?.report?.bytes ?? 0 }
        public var problemCount: Int { heading?.problems ?? (file?.error == nil ? problems.count : 100) }
        public var copyText: String? { copyKind.map { $0 + (hasOtherLength ? ". The lengths are different, so it may be another version of the film" : "") } }
        private var copyKind: String? {
            switch copy {
            case .best: "The better copy"
            case .equal: "\(others.count + 1) copies, practically equal"
            case .worse(let best): "A better copy has \(best) points"
            case nil: nil
            }
        }
        /// Everything that is noteworthy, in one line
        public var notes: String { heading?.notes ?? file?.error ?? (problems.map(\.text) + [copyText].compactMap { $0 }).joined(separator: " · ") }
    }

    public struct Season: Sendable, Hashable {
        /// Key of the series
        let series: String
        public let season: Int
    }
    /// What to ask TMDB for
    public struct Series: Sendable {
        let key: String
        /// "Name (Year)" when one of the files has the year
        public let name: String
        public let seasons: [Int]
        public func season(_ number: Int) -> Season { Season(series: key, season: number) }
    }

    // MARK: Which files belong together

    static func withoutYear(_ series: String) -> (name: String, year: String) {
        series.wholeMatch(of: #/(.+?) *\(((?:19|20)\d{2})\)/#).map { (String($0.1), String($0.2)) } ?? (series, "")
    }

    /// The year only counts when there are several, because it is often left out
    static func keys(_ files: [File]) -> [String] {
        let parts = files.map { file -> (name: String, year: String) in
            let s = file.settings, isShow = s.kind == .tvShow
            let series = withoutYear(s.series), name = TMDB.simplified(isShow ? series.name : s.title)
            return ((isShow ? "tv " : "movie ") + (name.isEmpty ? file.url.path : name), isShow ? series.year : s.year)
        }
        var years: [String: Set<String>] = [:]
        for part in parts where !part.year.isEmpty { years[part.name, default: []].insert(part.year) }
        return parts.map { ($0.name) + ((years[$0.name]?.count ?? 0) > 1 ? " \($0.year)" : "") }
    }

    public static func series(_ files: [File]) -> [Series] {
        let shows = zip(keys(files), files).filter { $0.1.settings.kind == .tvShow }
        return Dictionary(grouping: shows, by: \.0).map { key, all in
            let names = all.map(\.1.settings.series)
            return Series(key: key, name: names.first { $0.hasSuffix(")") } ?? names[0], seasons: Set(all.map(\.1.settings.season)).sorted())
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: The list

    /// `episodes`: the seasons that TMDB knows. `isComplete`: false while files are still being read, when nothing can be said about missing ones.
    public static func rows(_ files: [File], episodes: [Season: [Int: TMDB.Details]] = [:], isComplete: Bool = true, today: String = today) -> [Row] {
        let keys = keys(files)
        var rows = zip(keys, files).map { key, file in
            var row = Row(id: file.url.path, name: file.url.lastPathComponent, file: file)
            row.problems = file.report?.problems ?? []
            row.key = key
            if let report = file.report { (row.picture, row.sound, row.apple) = (report.pictureText, report.soundText, report.appleShort) }
            if file.settings.kind == .tvShow { row.season = file.settings.season }
            row.isOnTMDB = row.season.map { episodes[Season(series: key, season: $0)]?.isEmpty == false } ?? false
            row.isDisc = file.report.map { FileReport.isDiscVideo($0, nil) } ?? false
            row.points = file.report.map { $0.score(row.isDisc).total } ?? -1
            if let damage = file.damage { row.problems.insert(.init(text: damage, canBeFixed: false), at: 0) }
            if file.isTest { row.problems.insert(.init(text: "Only a test with the start of the video", canBeFixed: false), at: 0) }
            return row
        }

        if isComplete {
            // Lengths
            let shows = files.indices.filter { files[$0].settings.kind == .tvShow && !files[$0].isTest && files[$0].report != nil && files[$0].lastEpisode == files[$0].settings.episode }
            for (season, all) in Dictionary(grouping: shows, by: { Season(series: keys[$0], season: files[$0].settings.season) }) {
                guard let known = episodes[season] else { continue }
                let found = EpisodeLengths.others(all.map { (files[$0].settings.episode, files[$0].report!.duration) }, minutes: known.mapValues(\.minutes))
                for (i, numbers) in zip(all, found) where !numbers.isEmpty {
                    rows[i].hasWrongLength = true
                    rows[i].problems.insert(.init(text: EpisodeLengths.text(numbers), canBeFixed: Metadata.isSupported(files[i].url)), at: 0)
                }
            }
            // Copies
            let readable = files.indices.filter { !files[$0].isTest && files[$0].report != nil }
            let same = Dictionary(grouping: readable) { i in
                let s = files[i].settings
                return keys[i] + (s.kind == .tvShow ? " \(s.season) \(s.episode) \(files[i].lastEpisode)" : " \(Edition.key(s.edition))")
            }
            for all in same.values where all.count > 1 {
                for i in all {
                    rows[i].others = all.filter { $0 != i }.map { files[$0].url }
                    // Perhaps the name doesn't say that it is a Director's Cut
                    let length = files[i].report!.duration
                    rows[i].hasOtherLength = files[i].settings.kind == .movie && all.contains { abs(files[$0].report!.duration - length) > max(60, length * 0.01) }
                    // The mark of an encoder may come from the disc, which only the other copy shows
                    let isDisc = all.contains { $0 != i && FileReport.isDiscVideo(files[i].report, files[$0].report) }
                    if isDisc { (rows[i].isDisc, rows[i].points) = (true, files[i].report!.score(true).total) }
                }
                let points = all.map { rows[$0].points }, best = points.max()!
                for i in all { rows[i].copy = best - points.min()! <= 3 ? .equal : best - rows[i].points <= 3 ? .best : .worse(best: best) }
            }
        }

        if isComplete {
            // Differences within a season. MKVs and MP4s differ anyway, so they are not compared. Of several copies, only the best one counts.
            let parts = Dictionary(grouping: shows(files)) { "\(keys[$0]) \(files[$0].settings.season) \(files[$0].type)" }
            for all in parts.values {
                let best = Dictionary(grouping: all) { files[$0].settings.episode }.values.map { $0.max { (rows[$0].points, $1) < (rows[$1].points, $0) }! }.sorted()
                for (i, found) in zip(best, differences(best.map { files[$0].report! })) where found.isOdd {
                    rows[i].isOdd = true
                    rows[i].problems += found.texts.map { .init(text: $0, canBeFixed: false) }
                }
            }
            for i in files.indices where files[i].canConvert && !files[i].isTest {
                let others = rows.indices.filter { rows[i].others.contains(files[$0].url) }
                let isFirst = !others.contains { files[$0].canConvert && (rows[$0].points, i) > (rows[i].points, $0) }
                rows[i].needsMP4 = isFirst && !others.contains { Metadata.isSupported(files[$0].url) }
            }
        }

        // By name, with missing episodes where they belong
        struct Place { let key: String, season: Int, episode: Int, name: String }
        var all = zip(rows, zip(keys, files)).map { row, file in
            let isShow = file.1.settings.kind == .tvShow
            return (row: row, place: Place(key: file.0, season: isShow ? file.1.settings.season : 0, episode: isShow ? file.1.settings.episode : 0, name: row.name))
        }
        if isComplete { all += missing(files, keys, episodes, today).map { ($0.row, Place(key: $0.season.series, season: $0.season.season, episode: $0.episode, name: "")) } }
        all.sort { a, b in
            if a.place.key != b.place.key { return a.place.key.localizedStandardCompare(b.place.key) == .orderedAscending }
            if (a.place.season, a.place.episode) != (b.place.season, b.place.episode) { return (a.place.season, a.place.episode) < (b.place.season, b.place.episode) }
            return a.place.name.localizedStandardCompare(b.place.name) == .orderedAscending
        }
        return all.enumerated().map { n, item in
            var row = item.row
            row.order = n
            let s = row.file?.settings
            row.searchText = folded([row.name, s?.series ?? "", s?.title ?? "", s?.episodeTitle ?? "", row.picture, row.sound, row.missing > 0 ? "missing" : row.notes].joined(separator: " "))
            return row
        }
    }

    /// Without specials, which are all different
    private static func shows(_ files: [File]) -> [Int] { files.indices.filter { files[$0].settings.kind == .tvShow && files[$0].settings.season > 0 && !files[$0].isTest && files[$0].report != nil } }

    public static var today: String { Date.now.formatted(.iso8601.year().month().day()) }

    /// Only inside of the seasons that are there, and seasons between them. Someone may only want to keep some of the seasons.
    private static func missing(_ files: [File], _ keys: [String], _ episodes: [Season: [Int: TMDB.Details]], _ today: String) -> [(row: Row, season: Season, episode: Int)] {
        var result: [(row: Row, season: Season, episode: Int)] = []
        for series in series(files) {
            func add(_ season: Season, _ text: String, _ episode: Int, _ count: Int, _ name: String = "") {
                var row = Row(id: "missing \(series.key) \(text)", name: "\(series.name) - \(text)" + (name.isEmpty ? "" : " - \(name)"))
                (row.missing, row.key, row.season, row.isMissingSeason) = (count, series.key, season.season, episode == 0)
                row.isOnTMDB = episodes[season]?.isEmpty == false
                result.append((row, season, episode))
            }
            // Specials are hardly ever complete
            let regular = series.seasons.filter { $0 > 0 }
            for number in regular {
                let season = series.season(number)
                // A file that can't be read is there
                let have = Set(zip(keys, files).filter { $0.0 == series.key && $0.1.settings.season == number && !$0.1.isTest }.flatMap { Array($0.1.settings.episode...$0.1.lastEpisode) })
                let known = (episodes[season] ?? [:]).filter { $0.key > 0 }
                // Episodes without a date are not even planned yet
                let aired = known.filter { !$0.value.date.isEmpty && $0.value.date <= today }.keys
                let expected = known.isEmpty ? Set(have.max().map { $0 > 1 ? Array(1...$0) : [] } ?? []) : Set(aired)
                var ranges: [ClosedRange<Int>] = []
                for episode in expected.subtracting(have).sorted() {
                    if let last = ranges.last, last.upperBound + 1 == episode { ranges[ranges.count - 1] = last.lowerBound...episode } else { ranges.append(episode...episode) }
                }
                for range in ranges {
                    let first = String(format: "S%02dE%02d", number, range.lowerBound), isOne = range.count == 1
                    add(season, first + (isOne ? "" : String(format: "–E%02d", range.upperBound)), range.lowerBound, range.count, isOne ? known[range.lowerBound]?.episodeTitle ?? "" : "")
                }
            }
            if let first = regular.first, let last = regular.last {
                for number in first...last where !regular.contains(number) { add(series.season(number), String(format: "Season %02d", number), 0, 1) }
            }
        }
        return result
    }

    // MARK: Text

    /// "12 files · 3 missing · 2 with copies · 5 worth a look"
    public static func summary(_ rows: [Row]) -> String {
        let files = rows.filter { $0.file != nil }, seasons = rows.filter { $0.isMissingSeason }.count
        let episodes = rows.reduce(0) { $0 + $1.missing } - seasons
        func count(_ n: Int, _ one: String, _ more: String) -> String? { n == 0 ? nil : "\(FileReport.number(n)) \(n == 1 ? one : more)" }
        return [
            count(files.count, "file", "files"), FileReport.size(files.reduce(0) { $0 + $1.bytes }), count(episodes, "missing episode", "missing episodes"), count(seasons, "missing season", "missing seasons"),
            count(files.count { !$0.others.isEmpty }, "file with copies", "files with copies"), count(files.count(where: \.needsMP4), "without an MP4", "without an MP4"), count(files.count { !$0.problems.isEmpty }, "worth a look", "worth a look"), count(files.count { $0.file?.error != nil }, "can't be read", "can't be read"),
        ].compactMap { $0 }.joined(separator: " · ")
    }

    /// To paste somewhere else, or into a table. Only the names of the files, not their folders.
    public static func text(_ rows: [Row]) -> String {
        let lines = rows.map { row in
            row.file == nil ? [row.name, "", "", "", "", "", "Missing"]
                : [row.name, row.points < 0 ? "" : "\(row.points)", row.picture, row.sound, row.apple, row.bytes > 0 ? FileReport.size(row.bytes) : "", row.notes]
        }
        return ([["Name", "Score", "Video", "Sound", "Apple devices", "Size", "Worth a look"]] + lines).map { $0.joined(separator: "\t") }.joined(separator: "\n") + "\n"
    }
}
