import Foundation

/// Details of a finished file next to those on TMDB, to choose which ones are written
public enum DetailsReload {
    public struct Row: Sendable, Equatable, Identifiable {
        public let label: String, old: String, new: String
        let changes: [Metadata.Change]
        public var id: String { label }
        public var isMissing: Bool { old.isEmpty }
    }

    /// A file in a list of several
    public struct Item: Sendable, Identifiable {
        public let url: URL, rows: [Row]
        /// On TMDB, only for files without a cover
        public let poster: String
        /// Something that could not be found or should be checked
        public let note: String?
        /// Nothing is ticked at first
        public let isUnsure: Bool
        public private(set) var ticked: Set<String> = []
        public var id: URL { url }

        public init(url: URL, rows: [Row], poster: String = "", note: String? = nil, isUnsure: Bool = false) {
            (self.url, self.rows, self.poster, self.note, self.isUnsure) = (url, rows, poster, note, isUnsure)
            tick(.missing)
        }
        public var missing: [Row] { rows.filter(\.isMissing) }
        public var different: [Row] { rows.filter { !$0.isMissing } }
        public var chosen: [Row] { rows.filter { ticked.contains($0.id) } }
        /// There is something to show
        public var isUseful: Bool { !rows.isEmpty || !poster.isEmpty || note != nil }

        public enum Choice { case none, missing, all }
        /// For all files at once. Those that need a closer look have to be ticked one by one.
        public mutating func tick(_ choice: Choice) {
            ticked = isUnsure || choice == .none ? [] : Set((choice == .all ? rows : missing).map(\.id))
        }
        public mutating func tick(_ rows: [Row], _ on: Bool) { if on { ticked.formUnion(rows.map(\.id)) } else { ticked.subtract(rows.map(\.id)) } }
    }

    public static func isSupported(_ url: URL) -> Bool { Metadata.isSupported(url) || MKVTags.isSupported(url) }

    /// What is missing or different in the file. What `settings` doesn't know is left out, so nothing gets lost.
    public static func rows(for info: MediaInfo, _ settings: JobSettings) -> [Row] {
        let isMKV = MKVTags.isSupported(info.url)
        guard isSupported(info.url) else { return [] }
        func plain(_ s: String?) -> String { (s ?? "").replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
        var old = isMKV ? MKVDetails.translated(info.tags, flag: 0) : info.tags
        if isMKV { old["title"] = info.title }
        let isSeriesNow = old["media_type"] == "10" || !plain(old["show"]).isEmpty

        var rows: [Row] = []
        for tag in settings.tags + ["hd_video=\(info.resolutionFlag)"] {
            let at = tag.firstIndex(of: "=")!, key = String(tag[..<at]), value = plain(String(tag[tag.index(after: at)...]))
            var change = Metadata.Change(key: key, value: value), changes = [change], now = plain(old[key])
            switch key {
            // Without a name, the title would only be the series and the number
            case "title" where settings.kind == .tvShow && plain(settings.episodeTitle).isEmpty: continue
            case "title" where settings.kind == .movie && plain(settings.title).isEmpty: continue
            // Together with the long one
            case "description": continue
            case "synopsis":
                if now.isEmpty { now = plain(old["description"]) }
                changes.insert(.init(key: "description", value: JobSettings.short(value)), at: 0)
                change = changes[0]
            // Follow from the rest in MKVs
            case "hd_video" where isMKV, "episode_id" where isMKV: continue
            case "media_type":
                if settings.kind == .movie, isSeriesNow {
                    // Players would still show it as an episode
                    changes += ["show", "season_number", "episode_sort", "episode_id", "network"].filter { !isMKV && !plain(old[$0]).isEmpty }.map { .init(key: $0, value: "") }
                    if now.isEmpty { now = "10" }
                } else if isMKV { continue }
            // The file may say more, such as the time, than what is known here
            case "date" where now.hasPrefix(value): continue
            default: break
            }
            guard !value.isEmpty, now != value else { continue }
            rows.append(Row(label: change.label, old: now.isEmpty ? "" : Metadata.Change(key: key, value: now).text, new: Metadata.Change(key: key, value: value).text, changes: changes))
        }
        return rows
    }

    /// Changes only the tags. Picture, sound, their checksums and all other details stay as they are.
    public static func write(_ rows: [Row], poster: Poster? = nil, to url: URL) async throws {
        let changes = rows.flatMap(\.changes)
        guard !changes.isEmpty || poster != nil else { return }
        guard FileManager.default.isWritableFile(atPath: url.path) else { throw RemuxError("\(url.lastPathComponent) is write-protected.") }
        if MKVTags.isSupported(url) { return try await MKVDetails.write(changes, poster: poster, to: url) }
        _ = try await Metadata.update(url, changes, poster: poster, repairs: false)
    }
}
