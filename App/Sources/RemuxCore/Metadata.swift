import Foundation

/// Tags of finished MP4s, changed without rewriting the file
public enum Metadata {
    /// Whether some players can't show the names of the tracks yet
    public static func needsTrackNames(_ url: URL) async -> Bool { await TrackNames.areMissing(in: url) }

    /// An empty value removes the tag
    public struct Change: Sendable, Equatable, Identifiable {
        public let key: String, value: String
        public var id: String { key }
        public var label: String {
            [
                "title": "Title", "media_type": "Type", "show": "Series", "season_number": "Season", "episode_sort": "Episode",
                "episode_id": "Episode number", "description": "Description", "synopsis": "Long description", "date": "Date", "genre": "Genre",
                "network": "Network", "hd_video": "HD/4K flag", ContentHash.tag: "Checksums", ContentHash.idTag: "Unique ID", ContentHash.sourceTag: "Source Unique ID",
                JobSettings.tmdbTag: "TMDB ID",
            ][key] ?? key
        }
        public var text: String {
            switch (key, value) {
            case (_, ""): "removed"
            case ("media_type", _): value == "10" ? "TV Show" : "Movie"
            case ("hd_video", _): ["SD", "720p", "1080p", "4K"][min(3, Int(value) ?? 0)]
            default: value
            }
        }
    }

    public static func isSupported(_ url: URL) -> Bool { ["mp4", "m4v"].contains(url.pathExtension.lowercased()) }

    /// What the file already says, completed from its name
    public static func settings(of info: MediaInfo) -> JobSettings {
        var s = JobSettings.suggested(for: info)
        func tag(_ key: String) -> String { info.tags[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let title = tag("title")
        if tag("media_type") == "10" || !tag("show").isEmpty {
            if s.kind == .movie { s.kind = .tvShow; s.series = "" }
        } else if tag("media_type") == "9", s.kind == .tvShow { s.kind = .movie; s.title = "" }

        if s.kind == .tvShow {
            if !tag("show").isEmpty { s.series = tag("show") }
            s.season = Int(tag("season_number")) ?? s.season
            s.episode = Int(tag("episode_sort")) ?? s.episode
            s.episodeTitle = episodeTitle(title, of: s) ?? s.episodeTitle
        } else if !title.isEmpty {
            if let m = title.wholeMatch(of: #/(.+?) *\(((?:19|20)\d{2})\)/#) { (s.title, s.year) = (String(m.1), String(m.2)) }
            else { s.title = title }
        }
        s.description = tag("synopsis").isEmpty ? tag("description") : tag("synopsis")
        s.date = tag("date"); s.genre = tag("genre"); s.network = tag("network")
        s.useTMDB(tag(JobSettings.tmdbTag))
        return s
    }

    /// From "Show - S01E02 - Episode Title" of older versions, or only the title of the episode
    static func episodeTitle(_ title: String, of s: JobSettings) -> String? {
        let start = "\(s.series) - \(s.episodeID)"
        if title.hasPrefix(start + " - ") { return String(title.dropFirst(start.count + 3)) }
        return title.isEmpty || title == start ? nil : title
    }

    /// What is known about a file before asking TMDB: the details inside it, otherwise its name
    public static func known(_ info: MediaInfo) -> (settings: JobSettings, hasDetails: Bool) {
        if isSupported(info.url) { return (corrected(settings(of: info), by: info), true) }
        let named = JobSettings.suggested(for: info)
        guard let stored = MKVDetails.settings(of: info, named: named) else { return (named, false) }
        return (corrected(stored, by: info), true)
    }

    /// The stored settings, but with the year from the file name when only the year differs.
    /// A wrong year is easily corrected by renaming a file, while the tag inside stays wrong.
    /// The ID on TMDB belongs to the wrong year as well.
    public static func corrected(_ stored: JobSettings, by info: MediaInfo) -> JobSettings {
        let named = JobSettings.suggested(for: info)
        var s = stored
        guard named.kind == s.kind else { return s }
        func isSame(_ a: some StringProtocol, _ b: some StringProtocol) -> Bool {
            func plain(_ t: some StringProtocol) -> String { t.lowercased().filter { $0.isLetter || $0.isNumber } }
            return plain(a) == plain(b)
        }
        if s.kind == .movie {
            if !named.year.isEmpty, !s.year.isEmpty, named.year != s.year, isSame(named.title, s.title) { (s.year, s.tmdbID) = (named.year, nil) }
        } else if let a = named.series.wholeMatch(of: #/(.+?) *\(((?:19|20)\d{2})\)/#), let b = s.series.wholeMatch(of: #/(.+?) *\(((?:19|20)\d{2})\)/#),
            a.2 != b.2, isSame(a.1, b.1) { (s.series, s.tmdbID) = ("\(b.1) (\(a.2))", nil) }
        return s
    }

    /// Tags that are missing, and tags that differ because the settings were changed since reading the file (`base`)
    public static func changes(for info: MediaInfo, settings: JobSettings, base: JobSettings) -> [Change] {
        guard isSupported(info.url), settings.problem == nil else { return [] }
        func values(_ s: JobSettings) -> [(key: String, value: String)] {
            (s.tags + ["hd_video=\(info.resolutionFlag)"]).map { t in
                let i = t.firstIndex(of: "=")!
                return (String(t[..<i]), String(t[t.index(after: i)...]))
            }
        }
        let new = values(settings), old = Dictionary(uniqueKeysWithValues: values(base).map { ($0.key, $0.value) })
        func has(_ key: String) -> Bool { !(info.tags[key] ?? "").isEmpty }
        var changes = new.filter { key, value in
            // Until December 2026, the title was "Show - S01E02 - Episode Title". Apple's TV app shows the series and number anyway.
            if key == "title", settings.kind == .tvShow, info.tags[key]?.hasPrefix("\(base.series) - \(base.episodeID) - ") == true { return true }
            // One of the two descriptions is enough
            if ["description", "synopsis"].contains(key), has("description") || has("synopsis") { return settings.description != base.description }
            return has(key) ? value != old[key] : true
        }.map { Change(key: $0.key, value: $0.value) }
        for key in old.keys.sorted() where has(key) && !new.contains(where: { $0.key == key }) { changes.append(Change(key: key, value: "")) }
        return changes.filter { $0.value != info.tags[$0.key] ?? "" }
    }

    /// Corrects names, chapters and tags. Video, audio and subtitles are neither moved nor changed.
    /// `addsChecksums`: reads all of the file, if it has none yet. `progress` is for that, between 0 and 1.
    /// `repairs`: also corrects names and chapters. Returns the file as it is now.
    public static func update(_ url: URL, _ changes: [Change], poster: Poster? = nil, addsChecksums: Bool = false, repairs: Bool = true, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> MediaInfo {
        if repairs { _ = try await AudioNames.fix(MediaInfo.read(url)) }
        let before = try await MediaInfo.read(url)
        var chapters = false, names = false
        if repairs { (chapters, names) = (await ChapterRepair.needed(for: url) != nil, await TrackNames.areMissing(in: url)) }
        var changes = changes
        if addsChecksums, !ContentHash.isStored(in: before) {
            // For example an MP4 for streaming, which has several indexes
            guard (try? MP4Index.tracks(in: MP4Index.read(FileHandle(forReadingFrom: url)).0)) != nil else { throw RemuxError("Checksums can't be made for this kind of MP4. Turn off “Add checksums” to update the rest.") }
            let stamp = CopyCheck.Stamp(url)
            changes += try await ContentHash.make(url, added: .now, progress: progress).changes
            guard CopyCheck.Stamp(url) == stamp else { throw RemuxError("\(url.lastPathComponent) was changed while it was read.") }
        } else if addsChecksums {
            changes += ContentHash.completion(of: before)
        }
        guard chapters || names || !changes.isEmpty || poster != nil else { return before }
        let undo = try await Task.detached { [changes, chapters, names] in
            try MP4Index.replace(in: url) { index, end in
                let fixed = try chapters ? ChapterRepair.corrected(index, at: end) : (Data(), index)
                return (fixed.0, try apply(changes, poster, to: (names ? TrackNames.added(to: fixed.1) : nil) ?? fixed.1))
            }
        }.value
        do {
            let after = try await MediaInfo.read(url)
            func plain(_ s: String?) -> String { (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            let isRepaired = repairs ? await ChapterRepair.needed(for: url) == nil : true
            guard isRepaired, abs(after.duration - before.duration) < 0.1, after.videoCodec == before.videoCodec,
                after.hasCover == (before.hasCover || poster != nil), after.audio == before.audio, after.subtitles == before.subtitles,
                changes.allSatisfy({ plain(after.tags[$0.key]) == plain($0.value) }),
                before.tags.allSatisfy({ tag in changes.contains { $0.key == tag.key } || after.tags[tag.key] == tag.value })
            else { throw RemuxError("The new index could not be read back.") }
            // The file is fine without it, only bigger
            await Task.detached { try? MP4Index.tidy(url) }.value
            return after
        } catch {
            try undo.run(url)
            throw RemuxError("The file was not changed: \(error.localizedDescription)")
        }
    }

    // MARK: Apple's tags

    private enum Kind { case text, byte, number }
    private static let boxes: [String: (type: [UInt8], kind: Kind)] = [
        "title": ([0xA9] + "nam".utf8, .text), "date": ([0xA9] + "day".utf8, .text), "genre": ([0xA9] + "gen".utf8, .text),
        "description": (Array("desc".utf8), .text), "synopsis": (Array("ldes".utf8), .text), "network": (Array("tvnn".utf8), .text),
        "show": (Array("tvsh".utf8), .text), "episode_id": (Array("tven".utf8), .text), "season_number": (Array("tvsn".utf8), .number),
        "episode_sort": (Array("tves".utf8), .number), "media_type": (Array("stik".utf8), .byte), "hd_video": (Array("hdvd".utf8), .byte),
        "comment": ([0xA9] + "cmt".utf8, .text),  // only a placeholder, see TrackNames
    ]

    private static func box(_ type: [UInt8], _ content: Data) -> Data { MP4Index.bytes(UInt32(content.count + 8)) + Data(type) + content }

    static func apply(_ changes: [Change], _ poster: Poster? = nil, to index: Data) throws -> Data {
        guard !changes.isEmpty || poster != nil else { return index }
        let unsupported = RemuxError("The structure of this MP4 is not supported.")
        var drop: [[UInt8]] = [], added = Data(), own: [String] = []
        for c in changes {
            if ContentHash.tags.contains(c.key) || c.key == JobSettings.tmdbTag {
                // Not one of Apple's, so it is stored with its name
                own.append(c.key)
                if !c.value.isEmpty {
                    added += MP4Index.box("----", MP4Index.box("mean", Data(count: 4) + Data("com.apple.iTunes".utf8)) + MP4Index.box("name", Data(count: 4) + Data(c.key.utf8))
                        + MP4Index.box("data", MP4Index.bytes(UInt32(1)) + Data(count: 4) + Data(c.value.utf8)))
                }
                continue
            }
            guard let (type, kind) = boxes[c.key] else { throw RemuxError("Unknown tag \(c.key)") }
            drop.append(type)
            if c.key == "genre" { drop.append(Array("gnre".utf8)) }  // older form with a number
            if c.value.isEmpty { continue }
            let value: Data
            switch kind {
            case .text: value = Data(c.value.utf8)
            case .byte: value = MP4Index.bytes(UInt8(c.value) ?? 0)
            case .number: value = MP4Index.bytes(UInt32(c.value) ?? 0)
            }
            added += box(type, box(Array("data".utf8), MP4Index.bytes(UInt32(kind == .text ? 1 : 21)) + Data(count: 4) + value))
        }
        if let poster {
            drop.append(Array("covr".utf8))
            added += box(Array("covr".utf8), box(Array("data".utf8), MP4Index.bytes(UInt32(poster.isPNG ? 14 : 13)) + Data(count: 4) + poster.data))
        }
        /// Copies the content of a box. `edit` returns the replacement for a box, or nil to keep it.
        func rebuild(_ range: Range<Int>, _ edit: (MP4Index.Box) throws -> Data?) throws -> Data {
            let parts = MP4Index.boxes(index, range)
            // Up to 8 bytes may be left over as an end mark. Anything else would get lost.
            guard range.upperBound - (parts.last?.end ?? range.lowerBound) < 8 else { throw unsupported }
            return try parts.reduce(Data()) { try $0 + (edit($1) ?? index[$1.start..<$1.end]) }
        }
        func type(_ b: MP4Index.Box) -> [UInt8] { Array(index[b.start + 4..<b.start + 8]) }

        func isOwn(_ b: MP4Index.Box) -> Bool {
            b.type == "----" && MP4Index.boxes(index, b.body..<b.end).contains { b in b.type == "name" && own.contains { index[b.body..<b.end].dropFirst(4).elementsEqual($0.utf8) } }
        }

        let newList = MP4Index.box("ilst", added)
        let newMeta = MP4Index.box("meta", Data(count: 4) + MP4Index.box("hdlr", Data(count: 8) + Data("mdirappl".utf8) + Data(count: 9)) + newList)
        guard let moov = MP4Index.boxes(index, 0..<index.count).first, moov.type == "moov" else { throw unsupported }
        var hasUserData = false
        var content = try rebuild(moov.body..<moov.end) { user in
            guard user.type == "udta", !hasUserData else { return nil }
            hasUserData = true
            var hasMeta = false
            var parts = try rebuild(user.body..<user.end) { meta in
                guard meta.type == "meta", !hasMeta, meta.end - meta.body >= 4 else { return nil }
                hasMeta = true
                let head = meta.end - meta.body >= 8 && index[meta.body + 4..<meta.body + 8].elementsEqual("hdlr".utf8) ? 0 : 4
                var hasList = false
                var parts = try rebuild(meta.body + head..<meta.end) { list in
                    guard list.type == "ilst", !hasList else { return nil }
                    hasList = true
                    return MP4Index.box("ilst", try rebuild(list.body..<list.end) { drop.contains(type($0)) || isOwn($0) ? Data() : nil } + added)
                }
                if !hasList { parts += newList }
                return MP4Index.box("meta", index[meta.body..<meta.body + head] + parts)
            }
            if !hasMeta { parts += newMeta }
            return MP4Index.box("udta", parts)
        }
        if !hasUserData { content += MP4Index.box("udta", newMeta) }
        return MP4Index.box("moov", content)
    }
}
