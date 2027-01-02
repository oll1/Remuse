import Foundation

/// Finding something in a long list: search, filters, groups, covers and what could be better
extension Library {
    // MARK: Search and filters

    public struct Search: Sendable, Equatable {
        public var text = ""
        /// Names as in the overview. Empty: all of them.
        public var resolutions: Set<String> = [], ranges: Set<String> = [], sounds: Set<String> = []
        /// "MKV", "MP4"
        public var types: Set<String> = []
        /// Only episodes, or only movies
        public var isShow: Bool?
        /// Only scores below this one
        public var below: Int?
        /// Only episodes that differ from the rest of their season
        public var isOdd = false
        public var group: Group?
        public struct Group: Sendable, Equatable {
            let key: String, season: Int?
            public let name: String
        }
        public init() {}

        public var isActive: Bool { self != Search() }

        /// For missing episodes, nothing is known about the picture
        private var needsFile: Bool { !resolutions.isEmpty || !ranges.isEmpty || !sounds.isEmpty || !types.isEmpty || below != nil || isOdd }

        /// Each word has to be somewhere in the name, the details or the notes
        public func filter(_ rows: [Row]) -> [Row] {
            guard isActive else { return rows }
            let words = Library.folded(text).split(whereSeparator: \.isWhitespace)
            return rows.filter { row in
                if let group, row.key != group.key || (group.season != nil && row.season != group.season) { return false }
                if let isShow, (row.season != nil) != isShow { return false }
                if needsFile {
                    guard let file = row.file, let report = file.report, !file.isTest else { return false }
                    func fits(_ chosen: Set<String>, _ value: @autoclosure () -> String) -> Bool { chosen.isEmpty || chosen.contains(value()) }
                    guard fits(resolutions, report.resolutionText), fits(ranges, report.rangeText), fits(sounds, report.soundKind), fits(types, file.type),
                          !isOdd || row.isOdd, below.map({ row.points < $0 }) ?? true else { return false }
                }
                return words.allSatisfy { row.searchText.contains($0) }
            }
        }

        /// One for each filter, so that it can be taken away on its own
        public struct Part: Sendable, Identifiable {
            public let name: String
            /// What stays without it
            public let without: Search
            public var id: String { name }
        }
        public var parts: [Part] {
            var all: [Part] = []
            func add(_ name: String, _ change: (inout Search) -> Void) {
                var rest = self
                change(&rest)
                all.append(Part(name: name, without: rest))
            }
            if let group { add(group.name) { $0.group = nil } }
            if let isShow { add(isShow ? "Episodes" : "Movies") { $0.isShow = nil } }
            for path in [\Search.resolutions, \.ranges, \.sounds, \.types] {
                for name in self[keyPath: path].sorted() { add(name) { $0[keyPath: path].remove(name) } }
            }
            if let below { add("Score below \(below)") { $0.below = nil } }
            if isOdd { add("Differs from its season") { $0.isOdd = false } }
            return all
        }
    }

    static func folded(_ text: String) -> String {
        text.replacing("’", with: "'").folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    // MARK: Differences within a season

    /// The value that at least two thirds have
    static func usual<T: Hashable>(_ values: [T]) -> T? {
        Dictionary(grouping: values, by: { $0 }).first { $0.value.count * 3 >= values.count * 2 }?.key
    }

    /// What is worse than in most of the others. `isOdd` is also true when the file itself is already marked for it, such as for missing subtitles.
    static func differences(_ files: [FileReport]) -> [(texts: [String], isOdd: Bool)] {
        guard files.count > 2 else { return files.map { _ in ([], false) } }
        let sizes = ["SD", "720p", "1080p", "4K"], ranges = ["SDR": 0, "HLG": 1, "HDR10": 2, "HDR10+": 3, "Dolby Vision": 3], kinds = ["None": 0, "Compressed": 1, "Lossless": 2, "DTS:X": 3, "Dolby Atmos": 3]
        let size = usual(files.map(\.resolutionText)), range = usual(files.map(\.rangeText)), kind = usual(files.map(\.soundKind)), channels = usual(files.map(\.channels))
        let sound = Dictionary(grouping: files.map(\.soundText), by: { $0 }).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key ?? ""
        func common(_ path: KeyPath<FileReport, Set<String>>) -> [String] {
            files.reduce(into: Set<String>()) { $0.formUnion($1[keyPath: path]) }.filter { name in files.count { $0[keyPath: path].contains(name) } * 3 >= files.count * 2 }.sorted()
        }
        let spoken = common(\.soundLanguages), written = common(\.subtitleLanguages), haveChapters = usual(files.map { $0.chapters.count > 1 }) == true
        return files.map { file in
            var texts: [String] = [], isOdd = false
            if let size, (sizes.firstIndex(of: file.resolutionText) ?? 0) < (sizes.firstIndex(of: size) ?? 0) { texts.append("\(file.resolutionText), but most of the season is \(size)") }
            if let range, (ranges[file.rangeText] ?? 0) < (ranges[range] ?? 0) { texts.append("\(file.rangeText), but most of the season is \(range)") }
            let isWorse = kind.map { (kinds[file.soundKind] ?? 0) < (kinds[$0] ?? 0) } == true || channels.map { file.channels < $0 } == true
            if isWorse, file.channels > 0, file.soundText != sound { texts.append("The sound is \(file.soundText), but most of the season has \(sound)") }
            for (names, have, what) in [(spoken, file.soundLanguages, "sound"), (written, file.subtitleLanguages, "subtitles")] {
                for name in names where !have.contains(name) {
                    isOdd = true
                    // The report says that itself
                    if name != "English" { texts.append("No \(name) \(what), but most of the season has \(what == "sound" ? "it" : "them")") }
                }
            }
            if haveChapters, file.chapters.count < 2 { isOdd = true }
            return (texts, isOdd || isWorse || !texts.isEmpty)
        }
    }

    // MARK: Groups

    /// A line above the files that belong together
    public struct Heading: Sendable {
        public let isShow: Bool
        /// IDs of the files below
        public let members: [Row.ID]
        let bytes: Int64, notes: String, problems: Int
    }
    public struct Branch: Sendable, Identifiable {
        public let row: Row
        /// Seasons or files. Empty for a file.
        public let branches: [Branch]
        public var id: Row.ID { row.id }
    }

    /// Series with their seasons, and all movies together. `all`: the whole list, when `rows` is only a part of it.
    public static func tree(_ rows: [Row], of all: [Row], sortedBy order: [KeyPathComparator<Row>] = []) -> [Branch] {
        let names = names(all)
        func sorted(_ branches: [Branch]) -> [Branch] {
            branches.sorted { a, b in
                for one in order { switch one.compare(a.row, b.row) { case .orderedAscending: return true; case .orderedDescending: return false; case .orderedSame: continue } }
                return a.row.order < b.row.order
            }
        }
        struct Count { var files = 0, rows = 0 }
        func leaves(_ rows: [Row]) -> [Branch] { sorted(rows.map { Branch(row: $0, branches: []) }) }
        func heading(_ id: String, _ name: String, _ rows: [Row], outOf all: Count, _ branches: [Branch]) -> Branch {
            var row = Row(id: "group \(id)", name: name)
            let isShow = rows.contains { $0.season != nil }, files = rows.filter { $0.file?.report != nil && $0.file?.isTest == false }
            func common(_ values: [String], _ prefix: String = "Mostly ") -> String {
                guard let first = values.first else { return "" }
                return Set(values).count == 1 ? first : prefix.isEmpty ? "Mixed" : usual(values).map { prefix + $0 } ?? "Mixed"
            }
            let here = rows.filter { $0.file != nil }.count, odd = rows.count { $0.problemCount > 0 }
            var notes = rows.count < all.rows ? ["\(here) of \(all.files) file\(all.files == 1 ? "" : "s")"] : [isShow ? episodes(rows) : "\(here) file\(here == 1 ? "" : "s")"]
            if odd > 0 { notes.append("\(odd) worth a look") }
            row.order = rows.map(\.order).min() ?? 0
            row.points = files.isEmpty ? -1 : Int((Double(files.reduce(0) { $0 + $1.points }) / Double(files.count)).rounded())
            (row.picture, row.sound, row.apple) = (common(files.map(\.picture)), common(files.map(\.sound)), common(files.map(\.apple), ""))
            row.heading = Heading(
                isShow: isShow, members: rows.filter { $0.file != nil }.map(\.id), bytes: rows.reduce(0) { $0 + $1.bytes }, notes: notes.joined(separator: " · "), problems: odd)
            return Branch(row: row, branches: branches)
        }
        struct Place: Hashable { let key: String, season: Int? }
        let counts = Dictionary(grouping: all) { $0.season == nil ? Place(key: "", season: nil) : Place(key: $0.key, season: $0.season) }.mapValues { rows in Count(files: rows.count { $0.file != nil }, rows: rows.count) }
        let seasons = Dictionary(grouping: all.filter { $0.season != nil }, by: \.key).mapValues { Set($0.compactMap(\.season)) }

        var result: [Branch] = []
        let movies = rows.filter { $0.season == nil }
        if !movies.isEmpty { result.append(heading("movies", "Movies", movies, outOf: counts[Place(key: "", season: nil)] ?? Count(), leaves(movies))) }
        for (key, show) in Dictionary(grouping: rows.filter { $0.season != nil }, by: \.key) {
            let name = names[key] ?? key, whole = seasons[key] ?? []
            func season(_ number: Int, _ name: String, _ rows: [Row]) -> Branch { heading("\(key) \(number)", name, rows, outOf: counts[Place(key: key, season: number)] ?? Count(), leaves(rows)) }
            if whole.count == 1, let number = whole.first {
                result.append(season(number, "\(name) - \(seasonName(number))", show))
            } else {
                let parts = Dictionary(grouping: show.filter { !$0.isMissingSeason }, by: { $0.season! }).map { season($0.key, seasonName($0.key), $0.value) }
                result.append(heading(key, name, show, outOf: whole.reduce(into: Count()) { sum, number in
                    let one = counts[Place(key: key, season: number)] ?? Count()
                    sum = Count(files: sum.files + one.files, rows: sum.rows + one.rows)
                }, sorted(parts + leaves(show.filter(\.isMissingSeason)))))
            }
        }
        return sorted(result)
    }
    private static func seasonName(_ number: Int) -> String { number == 0 ? "Specials" : String(format: "Season %02d", number) }

    /// "2 seasons, 18 of 20 episodes"
    private static func episodes(_ rows: [Row]) -> String {
        struct Number: Hashable { let season: Int, episode: Int }
        let files = rows.compactMap(\.file).filter { !$0.isTest }
        let here = Set(files.flatMap { file in (file.settings.episode...max(file.settings.episode, file.lastEpisode)).map { Number(season: file.settings.season, episode: $0) } }).count
        let seasons = Set(files.map(\.settings.season)).count, gaps = rows.filter { !$0.isMissingSeason }.reduce(0) { $0 + $1.missing }, lost = rows.count(where: \.isMissingSeason)
        // Specials are not counted as missing
        let isComplete = gaps == 0 && lost == 0 && rows.allSatisfy { $0.isOnTMDB && $0.season != 0 }
        var text = (seasons > 1 ? "\(seasons) seasons, " : "") + (gaps > 0 ? "\(here) of \(here + gaps) episodes" : "\(here) episode\(here == 1 ? "" : "s")\(isComplete ? ", complete" : "")")
        if lost > 0 { text += ", \(lost) season\(lost == 1 ? "" : "s") missing" }
        return text
    }

    /// Names of series and films by their key
    private static func names(_ rows: [Row]) -> [String: String] {
        let files = rows.compactMap { row in row.file.map { (row.key, $0.settings) } }
        return Dictionary(grouping: files, by: \.0).compactMapValues { all in
            let names = all.map { _, s in s.kind == .tvShow ? s.series : s.year.isEmpty ? s.title : "\(s.title) (\(s.year))" }
            return names.first { $0.hasSuffix(")") } ?? names.first
        }
    }

    // MARK: Covers

    /// A series or film with its cover
    public struct Tile: Sendable, Identifiable {
        /// Key of the series or film
        public let id: String
        public let name: String, detail: String, isShow: Bool
        /// Such as "4K", "Dolby Vision" and "Atmos"
        public let badges: [String]
        /// Files with something worth a look, and missing episodes
        public let problems: Int, missing: Int
        /// The best file first
        public let files: [URL]
        /// A file with a cover inside. MP4s are read faster.
        public let cover: URL?
        public let tmdbID: Int?
        /// To look it up on TMDB. Nil for movies without a year, because a private video could have the same name.
        public let title: String?
        public var search: Search.Group { .init(key: id, season: nil, name: name) }
    }

    public static func tiles(_ rows: [Row]) -> [Tile] {
        let names = names(rows)
        return Dictionary(grouping: rows, by: \.key).compactMap { key, all -> (Int, Tile)? in
            let here = all.filter { $0.file != nil && $0.file?.isTest == false }.sorted { ($0.points, $1.order) > ($1.points, $0.order) }
            guard let first = here.first?.file else { return nil }
            let reports = here.compactMap(\.file?.report), isShow = first.settings.kind == .tvShow
            func most(_ value: (FileReport) -> String) -> String? {
                // For a film, its best copy counts
                if !isShow { return reports.first.map(value) }
                return Dictionary(grouping: reports, by: value).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
            }
            var badges = [most(\.resolutionText), most(\.rangeText)].compactMap { $0 }.filter { $0 != "SDR" }
            if let sound = most(\.soundKind), ["Dolby Atmos", "DTS:X"].contains(sound) { badges.append(sound == "DTS:X" ? sound : "Atmos") }
            let covers = here.compactMap(\.file).filter { $0.report?.hasCover == true }
            let detail = isShow ? episodes(all) : [first.settings.year, here.count > 1 ? "\(here.count) files" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
            return (all.map(\.order).min() ?? 0, Tile(
                id: key, name: isShow ? names[key] ?? first.settings.series : first.settings.title.isEmpty ? first.url.lastPathComponent : first.settings.title, detail: detail, isShow: isShow, badges: badges,
                problems: here.count { $0.problemCount > 0 }, missing: all.reduce(0) { $0 + $1.missing }, files: here.compactMap(\.file?.url),
                cover: (covers.first { Metadata.isSupported($0.url) } ?? covers.first)?.url, tmdbID: here.lazy.compactMap { $0.file?.settings.tmdbID }.first, title: isShow || !first.settings.year.isEmpty ? names[key] : nil))
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: What could be better

    /// A film or a season with a low score
    public struct Upgrade: Sendable, Identifiable {
        public let id: String, name: String, score: Int
        /// Such as "1080p", "SDR", "compressed sound (AC-3 Stereo)"
        public let reasons: [String]
        public let search: Search.Group
    }

    /// The lowest scores first. Only the best copy of each film and episode counts.
    public static func upgrades(_ rows: [Row], below most: Int) -> [Upgrade] {
        let names = names(rows), files = rows.filter { $0.file?.report != nil && $0.file?.isTest == false }
        return Dictionary(grouping: files, by: { "\($0.key) \($0.season ?? -1)" }).compactMap { id, all -> Upgrade? in
            let best = Dictionary(grouping: all, by: { $0.season == nil ? 0 : $0.file!.settings.episode }).values.map { $0.max { ($0.points, $1.order) < ($1.points, $0.order) }! }.sorted { $0.order < $1.order }
            let score = Int((Double(best.reduce(0) { $0 + $1.points }) / Double(best.count)).rounded()), first = best[0]
            guard score < most else { return nil }
            // For a season, what is true for more than half of it
            let reasons = best.map { $0.file!.report!.weakPoints(isDisc: $0.isDisc) }, all = reasons.flatMap { $0 }
            var seen: Set<String> = []
            let common = all.filter { text in seen.insert(text).inserted && reasons.count { $0.contains(text) } * 2 > best.count }
            let name = (names[first.key] ?? first.name) + (first.season.map { " - \(seasonName($0))" } ?? "")
            return Upgrade(id: id, name: name, score: score, reasons: common, search: .init(key: first.key, season: first.season, name: name))
        }.sorted { $0.score != $1.score ? $0.score < $1.score : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// To paste somewhere else, or into a table
    public static func text(_ upgrades: [Upgrade]) -> String {
        ([["Name", "Score", "What is weak"]] + upgrades.map { [$0.name, "\($0.score)", $0.reasons.joined(separator: ", ")] }).map { $0.joined(separator: "\t") }.joined(separator: "\n") + "\n"
    }
}

extension FileReport {
    var hasCover: Bool { general.contains { $0.label == "Cover picture" } }
    var channels: Int { bestAudio?.channels ?? 0 }
    var soundLanguages: Set<String> { Set(audio.filter { !$0.isSigns && $0.language != "Unknown language" }.map(\.language)) }
    var subtitleLanguages: Set<String> { Set(subtitles.filter { !$0.isSigns && $0.language != "Unknown language" }.map(\.language)) }

    /// Where the score is low
    func weakPoints(isDisc: Bool) -> [String] {
        let score = score(isDisc)
        var all = [resolutionText, rangeText].filter { !["4K", "HDR10", "HDR10+", "HLG", "Dolby Vision"].contains($0) }
        if picture.encoder != nil, !isDisc { all.append("re-encoded") }
        // Less than half of the points for it
        if bitsPerPixel != nil, score.picture[3].points < 9 { all.append("low bit rate") }
        if channels == 0 { all.append("no sound") } else if soundKind == "Compressed" { all.append("compressed sound (\(soundText))") }
        return all
    }
}
