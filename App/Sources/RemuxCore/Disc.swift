import Foundation

/// A Blu-ray or DVD as MakeMKV sees it
public struct Disc: Sendable, Equatable {
    public struct Title: Identifiable, Sendable, Equatable {
        /// MakeMKV's number. It depends on `MakeMKV.minimumSeconds`.
        public let id: Int
        /// Playlist, such as "00801.mpls". Empty on DVDs.
        public var source = ""
        public var seconds = 0.0, bytes: Int64 = 0, chapters = 0
        /// Pieces of video on the disc, such as "1156"
        public var segments: [Int] = []
        public var resolution = ""
        public var audio: [Audio] = []
        public var subtitles: [String] = []

        /// "2160p" from "3840x2160"
        public var quality: String {
            guard let height = resolution.split(separator: "x").last.flatMap({ Int($0) }), height > 0 else { return "" }
            return "\(height)p"
        }

        /// The best English track, nil without English audio
        public var bestAudio: Audio? { bestAudio(in: "eng") }
        func bestAudio(in language: String) -> Audio? {
            let all = audio.filter { $0.language == language }, main = all.filter { !$0.isCommentary }
            // The first one wins when two are equal
            return (main.isEmpty ? all : main).reduce(nil) { best, next in best.map { $0.rank >= next.rank } == true ? best : next }
        }
        /// What a rip contains: the best English track, then the best one of each chosen language. Empty without English audio.
        public func ripped(with languages: Set<String>) -> [Audio] {
            guard let best = bestAudio else { return [] }
            return [best] + languages.subtracting(["eng"]).sorted().compactMap(bestAudio(in:))
        }
    }

    /// Languages besides English, in the order of the disc
    public var otherLanguages: [String] {
        titles.flatMap(\.audio).map(\.language).reduce(into: []) { if !["eng", "", "und"].contains($1), !$0.contains($1) { $0.append($1) } }
    }
    public static func name(ofLanguage code: String) -> String { MediaInfo.languageName(code) }

    public struct Audio: Sendable, Equatable {
        /// Such as "English DTS-HD MA 5.1"
        public var label = ""
        public var language = ""
        var type = ""  // MakeMKV's name for the format, such as "DTSHDMA-multi"
        var isCommentary = false, rank = 0
    }

    public var name = "", volume = ""
    public var titles: [Title] = []
    public init() {}

    // MARK: Suggestions

    /// Name for the search, without "Season 1", "Disc 2" and similar words
    public var suggestedName: String { Edition.split(title: fullName).title }
    /// "Director's Cut" in the name of the disc
    public var suggestedEdition: String { Edition.split(title: fullName).edition }
    private var fullName: String {
        var text = name.isEmpty ? volume : name
        if !text.contains(" ") { text = text.replacingOccurrences(of: "[._]+", with: " ", options: .regularExpression) }
        if text == text.uppercased() { text = text.capitalized }
        let rest = #/(?i)[ :,–\-(\[]*\b(?:the complete|complete (?:series|season|collection)|season ?\d|series ?\d|S\d{1,2}(?:[ ._]?D\d+)?\b|dis[ck] ?\d|D\d{1,2}\b|vol(?:ume|\.)? ?\d|blu-?ray|UHD|4K\b).*$/#
        if let cut = text.firstMatch(of: rest), cut.range.lowerBound > text.startIndex { text = String(text[..<cut.range.lowerBound]) }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " :,-–_"))
    }

    public var suggestedSeason: Int? {
        for text in [name, volume.replacingOccurrences(of: "_", with: " ")] {
            if let m = text.firstMatch(of: #/(?i)\b(?:season|series) ?(\d{1,2})\b/#) ?? text.firstMatch(of: #/(?i)\bS(\d{1,2})(?:[ ._]?D(?:is[ck])? ?\d+)?\b/#) { return Int(m.1) }
        }
        return nil
    }

    /// The movie, or all episodes. Extras, duplicates and "play all" stay off.
    public var suggestion: (kind: MediaKind, titles: [Int]) {
        var unique: [Title] = []
        for title in titles where !unique.contains(where: { Self.isSame($0, title) }) { unique.append(title) }
        // One long title that only strings the others together
        let single = unique.filter { all in
            let parts = unique.filter { $0.id != all.id && $0.seconds > 600 && !$0.segments.isEmpty && Set($0.segments).isStrictSubset(of: all.segments) }
            return parts.count < 2 || parts.reduce(0) { $0 + $1.seconds } < all.seconds * 0.8
        }
        guard let longest = single.map(\.seconds).max() else { return (.movie, []) }
        let similar = single.filter { $0.seconds >= longest * 0.6 }
        let isNamedSeries = suggestedSeason != nil || "\(name) \(volume)".firstMatch(of: #/(?i)complete[ _](?:series|season)/#) != nil
        if isNamedSeries || (similar.count > 1 && longest < 100 * 60) { return (.tvShow, similar.map(\.id)) }
        return (.movie, single.filter { $0.seconds == longest }.prefix(1).map(\.id))
    }

    private static func isSame(_ a: Title, _ b: Title) -> Bool {
        a.segments.isEmpty ? a.seconds == b.seconds && a.bytes == b.bytes : a.segments == b.segments && abs(a.seconds - b.seconds) <= 2
    }

    // MARK: Order

    /// MakeMKV lists the titles in any order, often backwards. The playlists of a Blu-ray usually have the order of the episodes,
    /// or else the pieces of video. The long titles come first. Copies of a title stay together, the best one in front.
    static func sorted(_ titles: [Title]) -> [Title] {
        // DVDs have no such numbers
        guard titles.allSatisfy({ !$0.segments.isEmpty && ($0.source.hasSuffix(".mpls") || $0.source.hasSuffix(".m2ts")) }) else { return titles }
        var groups: [[Title]] = []
        for title in titles {
            if let i = groups.firstIndex(where: { isSame($0[0], title) }) { groups[i].append(title) } else { groups.append([title]) }
        }
        func playlist(_ group: [Title]) -> Int? { group.filter { $0.source.hasSuffix(".mpls") }.compactMap { Int($0.source.dropLast(5)) }.min() }
        let longest = titles.map(\.seconds).max() ?? 0
        func isLong(_ group: [Title]) -> Bool { group[0].seconds >= longest * 0.6 }
        // Numbers of playlists and pieces can't be compared with each other
        let hasPlaylists = groups.filter(isLong).allSatisfy { playlist($0) != nil }
        return groups.sorted { a, b in
            if isLong(a) != isLong(b) { return isLong(a) }
            if hasPlaylists, playlist(a) != playlist(b) { return playlist(a) ?? .max < playlist(b) ?? .max }
            return a[0].segments.lexicographicallyPrecedes(b[0].segments)
        }.flatMap { $0.sorted(by: isBetter) }
    }

    /// Of two copies: the better English track, then more languages, subtitles and chapters
    private static func isBetter(_ a: Title, _ b: Title) -> Bool {
        func value(_ t: Title) -> [Int] { [t.bestAudio?.rank ?? 0, Set(t.audio.map(\.language)).count, t.subtitles.count, t.chapters, -t.id] }
        return value(b).lexicographicallyPrecedes(value(a))
    }
}

/// Reads the output of "makemkvcon -r"
struct MakeMKVOutput {
    private(set) var disc = Disc()
    /// Name of the current step, and how far everything is (0 to 1)
    private(set) var step = "", fraction = 0.0
    private(set) var isSaving = false
    /// Playlists found so far. Their numbers are not final: MakeMKV drops duplicates later and moves the others up.
    private(set) var added: Set<String> = []
    /// Text of messages that may explain a problem
    private(set) var problems: [String] = []
    /// Number of files, nil when nothing was saved
    private(set) var saved: Int?
    /// Name of the inserted disc
    private(set) var insertedVolume: String?
    private var tracks: [Int: [Int: [Int: String]]] = [:]

    /// Usual messages that explain nothing
    private static let harmless: Set<Int> = [1005, 1011, 2010, 3007, 5005, 5011, 5014, 5036, 5085]

    /// Returns true when there is something new to react to
    @discardableResult mutating func read(_ line: String) -> Bool {
        guard let colon = line.firstIndex(of: ":") else { return false }
        let f = Self.fields(line[line.index(after: colon)...])
        func number(_ i: Int) -> Int? { f.indices.contains(i) ? Int(f[i]) : nil }
        func text(_ i: Int) -> String { f.indices.contains(i) ? f[i] : "" }
        switch line[..<colon] {
        case "PRGT": isSaving = number(0) == 5024; step = text(2); return true
        case "PRGC": step = text(2); return true
        case "PRGV":
            guard let total = number(1), let max = number(2), max > 0 else { return false }
            fraction = Double(total) / Double(max)
            return true
        case "DRV": if number(1) == 2, insertedVolume == nil { insertedVolume = text(5); return true }
        case "MSG":
            guard let code = number(0) else { return false }
            if code == 3307 { added.insert(text(5)) }
            if code == 5005 || code == 5036 { saved = number(5) }
            if !Self.harmless.contains(code), !(3000..<4000).contains(code) { problems.append(text(3)) }
        case "CINFO":
            if number(0) == 2 { disc.name = text(2) }
            if number(0) == 32 { disc.volume = text(2) }
        case "TINFO":
            guard let id = number(0) else { return false }
            if !disc.titles.contains(where: { $0.id == id }) { disc.titles.append(.init(id: id)) }
            let i = disc.titles.firstIndex { $0.id == id }!
            switch number(1) {
            case 8: disc.titles[i].chapters = number(3) ?? 0
            case 9: disc.titles[i].seconds = text(3).split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
            case 11: disc.titles[i].bytes = Int64(text(3)) ?? 0
            case 16: disc.titles[i].source = text(3)
            case 26: disc.titles[i].segments = Self.numbers(text(3))
            default: break
            }
        case "SINFO":
            guard let title = number(0), let track = number(1), let key = number(2) else { return false }
            tracks[title, default: [:]][track, default: [:]][key] = text(4)
        default: break
        }
        return false
    }

    /// The disc with its tracks
    var result: Disc {
        var disc = disc
        if let insertedVolume { disc.volume = insertedVolume }
        for i in disc.titles.indices {
            for (_, t) in (tracks[disc.titles[i].id] ?? [:]).sorted(by: { $0.key < $1.key }) {
                func value(_ key: Int) -> String { t[key] ?? "" }
                let codec = value(5)
                if codec.hasPrefix("V_") {
                    if disc.titles[i].resolution.isEmpty { disc.titles[i].resolution = value(19) }
                } else if codec.hasPrefix("A_") {
                    // The simple version inside a lossless track is not a track of its own
                    if (Int(value(22)) ?? 0) & 0x800 != 0 { continue }
                    let layout = value(40).prefix { $0 != "(" }, channels = Int(value(14)) ?? 0, format = Self.format(codec, value(6))
                    disc.titles[i].audio.append(.init(
                        label: [value(4), value(6), String(layout)].filter { !$0.isEmpty }.joined(separator: " "), language: value(3),
                        type: format + (channels > 2 ? "-multi" : "-stereo"), isCommentary: (Int(value(22)) ?? 0) & 7 != 0,
                        rank: AudioQuality.rank(format, channels: channels, isAtmos: [2, 6, 7].contains { value($0).contains("Atmos") })))
                } else if codec.hasPrefix("S_"), !disc.titles[i].subtitles.contains(value(4)), !value(4).isEmpty {
                    disc.titles[i].subtitles.append(value(4))
                }
            }
        }
        disc.titles = Disc.sorted(disc.titles)
        return disc
    }

    /// MakeMKV's name of an audio format in its profiles
    private static func format(_ codec: String, _ name: String) -> String {
        if codec == "A_DTS" { return name.contains("MA") ? "DTSHDMA" : name.contains("LBR") || name.contains("Express") ? "DTSHDLBR" : name.contains("HD") ? "DTSHD" : "DTS" }
        if codec.contains("PCM") { return "LPCM" }
        return codec.dropFirst(2).split(separator: "/").first.map(String.init) ?? ""
    }

    /// Splits 1,"a, \"b\"",2
    static func fields(_ text: Substring) -> [String] {
        var result = [""], quoted = false, escaped = false
        for c in text {
            if escaped { result[result.count - 1].append(c); escaped = false }
            else if c == "\\", quoted { escaped = true }
            else if c == "\"" { quoted.toggle() }
            else if c == ",", !quoted { result.append("") }
            else { result[result.count - 1].append(c) }
        }
        return result
    }

    /// "1,3-5" as [1, 3, 4, 5]
    private static func numbers(_ text: String) -> [Int] {
        text.split(separator: ",").flatMap { part -> [Int] in
            let ends = part.split(separator: "-").compactMap { Int($0) }
            guard let first = ends.first, let last = ends.last, first <= last, last - first < 10_000 else { return ends }
            return Array(first...last)
        }
    }
}

/// Reads and rips discs with the command line tool of MakeMKV
public struct MakeMKV: Sendable {
    /// Shorter titles are ignored. The title numbers depend on it.
    static let minimumSeconds = 120

    let tool: URL
    /// Without any sign of life for this long, MakeMKV is stopped
    var patience = 180.0
    var retryDelay = 5.0

    init(tool: URL) { self.tool = tool }
    public init() throws {
        guard let tool = Self.locate() else { throw RemuxError("MakeMKV was not found in the Applications folder. Get it from makemkv.com.") }
        self.tool = tool
    }
    static func locate() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ["/Applications", home + "/Applications"].map { $0 + "/MakeMKV.app/Contents/MacOS/makemkvcon" }
        return paths.first(where: FileManager.default.isExecutableFile).map { URL(fileURLWithPath: $0) }
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var output = MakeMKVOutput()
        func read(_ line: String) -> MakeMKVOutput? { lock.withLock { output.read(line) ? output : nil } }
        var value: MakeMKVOutput { lock.withLock { output } }
    }

    private func run(_ arguments: [String], _ onProgress: @escaping @Sendable (MakeMKVOutput) -> Void) async -> (MakeMKVOutput, Error?) {
        let collected = Collected()
        do {
            try await ProcessRunner.run(tool, ["-r", "--progress=-same", "--minlength=\(Self.minimumSeconds)"] + arguments, patience: patience) { line in
                if let now = collected.read(line) { onProgress(now) }
            }
            return (collected.value, nil)
        } catch { return (collected.value, error) }
    }

    /// Reads the titles of the disc in a drive such as "disk2"
    public func read(_ drive: String, onProgress: @escaping @Sendable (ConversionProgress) -> Void) async throws -> Disc {
        var problem = ""
        // A drive that is still starting up is not found at first
        for attempt in 1...4 {
            // In MB. With 1 MB, a 4K disc took 2.5 to 4 minutes instead of one. More than 128 MB is not faster.
            let (output, error) = await run(["--cache=128", "info", "dev:/dev/r\(drive)"]) {
                onProgress(.init(step: $0.step, fraction: $0.fraction))
            }
            try Task.checkCancellation()
            let disc = output.result
            if !disc.titles.isEmpty { return disc }
            problem = output.problems.suffix(3).joined(separator: "\n")
            if let error, problem.isEmpty { problem = error.localizedDescription }
            // The drive saw the disc, so trying again changes nothing
            if output.insertedVolume != nil, error == nil { break }
            if attempt < 4 {
                onProgress(.init(step: "Waiting for the drive"))
                try await Task.sleep(for: .seconds(retryDelay))
            }
        }
        throw RemuxError(problem.isEmpty ? "MakeMKV found no videos on this disc." : "MakeMKV could not read the disc:\n\(problem)")
    }

    /// A profile that only keeps the best English track, and the best one of each other language in `languages`.
    /// Video and subtitles are chosen as set in MakeMKV. Nil without English audio: then MakeMKV's own choice stays.
    static func profile(for title: Disc.Title, languages: Set<String> = []) -> String? {
        let best = title.ripped(with: languages)
        guard !best.isEmpty else { return nil }
        func selection(_ languages: [String]) -> String {
            let names = languages.count == 1 ? languages[0] : "(\(languages.joined(separator: "|")))"
            // "core" is the simple version inside a lossless track
            return "$app_DefaultSelectionString,-sel:audio" + (languages.isEmpty ? "" : ",+sel:(audio&amp;\(names)),-sel:core")
        }
        let all = best.map(\.language)
        // MakeMKV cannot be told a track number. Leaving out a language in its other formats is the safe way around:
        // a name it does not know leaves a track too many, never one too few.
        var formats: [String: [String]] = [:]
        for track in title.audio where all.contains(track.language) && !best.contains(where: { $0.language == track.language && $0.type == track.type }) {
            formats[track.type] = best.filter { $0.type == track.type }.map(\.language)
        }
        // The first three are the rules of MakeMKV's own profile
        let outputs = ["LPCM-stereo": "lpcm", "LPCM-multi": "wavex"]
        let rules = [("default", "copy"), ("LPCM-stereo", "lpcm"), ("LPCM-multi", "wavex")].filter { formats[$0.0] == nil }.map { ($0.0, $0.1, selection(all)) }
            + formats.sorted { $0.key < $1.key }.map { ($0.key, $0.value.isEmpty ? "copy" : outputs[$0.key] ?? "copy", selection($0.value)) }
        return """
            <?xml version="1.0" encoding="utf-8"?>
            <profile>
            <name lang="eng">Remuse</name>
            <mkvSettings ignoreForcedSubtitlesFlag="true" useISO639Type2T="false" setFirstAudioTrackAsDefault="true" setFirstSubtitleTrackAsDefault="true" setFirstForcedSubtitleTrackAsDefault="true" insertFirstChapter00IfMissing="true"/>
            <outputSettings name="copy" outputFormat="directCopy"><description lang="eng">Copy</description></outputSettings>
            <outputSettings name="lpcm" outputFormat="LPCM-raw"><description lang="eng">LPCM</description></outputSettings>
            <outputSettings name="wavex" outputFormat="LPCM-wavex"><description lang="eng">LPCM in WAV</description></outputSettings>
            \(rules.map { "<trackSettings input=\"\($0.0)\"><output outputSettingsName=\"\($0.1)\" defaultSelection=\"\($0.2)\"></output></trackSettings>" }.joined(separator: "\n"))
            </profile>
            """
    }

    public struct Rip: Sendable, Equatable {
        public let file: URL
        /// False when the file is shorter or longer than the title
        public let isComplete: Bool
        /// Set when the file should be looked at
        public let warning: String?
    }

    /// Free space needed for these titles, with a reserve
    public static func missingSpace(for titles: [Disc.Title], in folder: URL) -> Int64? {
        var existing = folder
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" { existing.deleteLastPathComponent() }
        guard let free = (try? FileManager.default.attributesOfFileSystem(forPath: existing.path))?[.systemFreeSize] as? Int64 else { return nil }
        let needed = titles.reduce(1_000_000_000) { $0 + $1.bytes }
        return needed > free ? needed - free : nil
    }

    /// Where an episode or movie is saved. Series get their season folder.
    public static func target(for settings: JobSettings, in folder: URL, useSeasonFolders: Bool) -> URL {
        (useSeasonFolders ? SeasonFolder.resolve(settings, in: folder) : folder).appendingPathComponent(settings.name + ".mkv")
    }

    /// Copies one title into `target`. The file only gets its name when it is complete.
    public func rip(_ title: Disc.Title, of disc: Disc, in drive: String, to target: URL, languages: Set<String> = [], onProgress: @escaping @Sendable (ConversionProgress) -> Void) async throws -> Rip {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: target.path) else { throw RemuxError("“\(target.lastPathComponent)” already exists.") }
        let folder = target.deletingLastPathComponent()
        if let missing = Self.missingSpace(for: [title], in: folder) {
            throw RemuxError("Not enough space: \(ByteCountFormatter.string(fromByteCount: missing, countStyle: .file)) more is needed.")
        }
        let created = try SeasonFolder.create(folder)
        let unfinished = folder.appendingPathComponent(target.deletingPathExtension().lastPathComponent + " (unfinished rip)", isDirectory: true)
        // Left over when the Mac was switched off during a rip
        try? fm.removeItem(at: unfinished)
        var isDone = false
        defer {
            try? fm.removeItem(at: unfinished)
            // rmdir only removes empty folders
            if !isDone { for folder in created { rmdir(folder.path) } }
        }
        try fm.createDirectory(at: unfinished, withIntermediateDirectories: true)

        let profile = fm.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString).mmcp.xml")
        defer { try? fm.removeItem(at: profile) }
        let choice = Self.profile(for: title, languages: languages)
        try choice?.write(to: profile, atomically: true, encoding: .utf8)
        let options = choice == nil ? [] : ["--profile=\(profile.path)"]

        final class Start: @unchecked Sendable { var saving: Date? }
        let start = Start(), stop = WrongDisc()
        let work = Task {
            await run(options + ["mkv", "dev:/dev/r\(drive)", "\(title.id)", unfinished.path]) { now in
                let isOtherVolume = now.insertedVolume.map { !disc.volume.isEmpty && $0 != disc.volume } ?? false
                // Everything is found by the time it saves
                let isOtherTitle = now.isSaving && !title.source.isEmpty && !now.added.isEmpty && !now.added.contains(title.source)
                if isOtherVolume || isOtherTitle { stop.trigger() }
                if now.isSaving {
                    start.saving = start.saving ?? Date()
                    onProgress(.timed("Ripping", "", now.fraction, since: start.saving!))
                } else { onProgress(.init(step: "Opening disc")) }
            }
        }
        stop.action = { work.cancel() }
        let (output, error) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        if stop.isTriggered { throw RemuxError("Another disc is in the drive. Read the disc again.") }
        let files = ((try? fm.contentsOfDirectory(at: unfinished, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension.lowercased() == "mkv" }
        // MakeMKV does not always report a failure with its exit code
        guard error == nil, output.saved == 1, let file = files.first, files.count == 1 else {
            let reason = output.problems.suffix(3).joined(separator: "\n")
            throw RemuxError("MakeMKV could not rip this title" + (reason.isEmpty ? error.map { ": \($0.localizedDescription)" } ?? "." : ":\n\(reason)"))
        }
        onProgress(.init(step: "Checking", fraction: 1))
        // Titles without audio can be ripped, but not converted
        let seconds: Double?, checkError: String
        var missing: [String] = []
        do {
            let info = try await MediaInfo.read(file)
            (seconds, checkError) = (info.duration, "")
            missing = title.ripped(with: languages).dropFirst().map { Disc.name(ofLanguage: $0.language) }.filter { name in !info.audio.contains { $0.languageName == name } }
        } catch { (seconds, checkError) = (nil, error.localizedDescription) }
        try Task.checkCancellation()
        guard !fm.fileExists(atPath: target.path) else { throw RemuxError("“\(target.lastPathComponent)” already exists.") }
        try fm.moveItem(at: file, to: target)
        isDone = true
        var warning: String?
        let isComplete = seconds.map { abs($0 - title.seconds) <= max(5, title.seconds * 0.01) } ?? false
        if seconds == nil { warning = "The file could not be checked: \(checkError)" } else if let seconds, !isComplete {
            warning = "The file is \(formatDuration(seconds)) long, but the disc says \(formatDuration(title.seconds))."
        } else if !missing.isEmpty {
            warning = "\(missing.joined(separator: " and ")) audio is missing in the file."
        } else if let last = output.problems.last { warning = "MakeMKV reported: \(last)" }
        return Rip(file: target, isComplete: isComplete, warning: warning)
    }

    private final class WrongDisc: @unchecked Sendable {
        private let lock = NSLock()
        private var triggered = false, stored: (@Sendable () -> Void)?
        var isTriggered: Bool { lock.withLock { triggered } }
        var action: (@Sendable () -> Void)? {
            get { nil }
            set { if lock.withLock({ stored = newValue; return triggered }) { newValue?() } }
        }
        func trigger() { lock.withLock { triggered = true; return stored }?() }
    }
}
