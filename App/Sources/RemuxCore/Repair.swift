import Foundation

/// Replaces a damaged file with an undamaged one: from a backup, or converted again from its MKV.
/// The damaged file only goes to the Trash when the new one was checked.
public enum Repair {
    // MARK: Finding files

    /// The MKV that an MP4 was made from. `isSure`: by its ID. Otherwise it has the same film or episode and the same length.
    public static func original(of mp4: URL, among files: [URL]) async throws -> (url: URL, isSure: Bool)? {
        let info = try await MediaInfo.read(mp4), wanted = Metadata.known(info).settings, id = ContentHash.sourceID(info.tags)
        let all = files.filter { MKVTags.isSupported($0) }
        if let id {
            for url in all where await isOrigin(id, url) { return (url, true) }
        }
        for url in all where Library.isSame(Library.File(url).settings, wanted) {
            guard let other = try? await MediaInfo.read(url), other.videoProblem == nil, isSameLength(info.duration, other.duration) else { continue }
            return (url, false)
        }
        return nil
    }
    /// `id`: what an MP4 says about its original
    static func isOrigin(_ id: String, _ mkv: URL) async -> Bool {
        if id.count == 32 { return MKVTags.uniqueID(mkv) == id }
        return ContentHash.reliableID(await ContentHash.tags(in: mkv)) == id
    }
    public static func isSameLength(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= max(5, b * 0.01) }

    /// Another file with the same picture and sound, whatever its name is
    public static func backup(of damaged: URL, among files: [URL], report: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL? {
        guard let id = ContentHash.reliableID(await ContentHash.tags(in: damaged)) else { throw noChecksums }
        // The same size or name is likely, and it can be a big folder
        let size = CopyCheck.Stamp(damaged)?.size, all = files.filter { $0.pathExtension.lowercased() == damaged.pathExtension.lowercased() }.map { url in
            (url: url, order: url.lastPathComponent == damaged.lastPathComponent ? 0 : CopyCheck.Stamp(url)?.size == size ? 1 : 2)
        }.sorted { $0.order < $1.order }
        for (n, file) in all.enumerated() {
            try Task.checkCancellation()
            report(Double(n) / Double(all.count))
            if ContentHash.reliableID(await ContentHash.tags(in: file.url)) == id, !Original.isSameFile(file.url, damaged) { return file.url }
        }
        return nil
    }
    static let noChecksums = RemuxError("This file has no intact checksums, so its backup can't be recognized.")

    // MARK: From a backup

    /// Copies the backup next to the damaged file, reads all of it back, and only then puts it in its place.
    /// Returns what happened to the damaged file.
    public static func restore(_ damaged: URL, from backup: URL, report: @escaping @Sendable (ConversionProgress) -> Void) async throws -> Original {
        guard let stored = await ContentHash.stored(in: damaged), !stored.isBroken else { throw noChecksums }
        guard !Original.isSameFile(damaged, backup) else { throw RemuxError("This is the damaged file itself.") }
        guard backup.pathExtension.lowercased() == damaged.pathExtension.lowercased(), ContentHash.reliableID(await ContentHash.tags(in: backup)) == stored.id else {
            throw RemuxError("\(backup.lastPathComponent) is not a copy of this file: its picture or sound is another one.")
        }
        let folder = damaged.deletingLastPathComponent(), needed = CopyCheck.Stamp(backup)?.size ?? 0, free = Drive.freeSpace(folder)
        guard free.bytes == 0 || free.bytes > needed else { throw RemuxError("Not enough space on \(free.volume): \(FileReport.size(needed)) needed, \(FileReport.size(free.bytes)) free.") }
        let partial = folder.appendingPathComponent(".\(UUID().uuidString).partial.\(damaged.pathExtension)")
        defer { try? FileManager.default.removeItem(at: partial) }
        try await Drive.copy(backup, to: partial, step: "Copying the backup", report: report)
        let start = Date()
        let now = try await stored.current(partial) { report(.timed("Checking the copy", "", $0, since: start)) }
        guard now.id == stored.id else { throw RemuxError("The backup is damaged as well, so nothing was changed.") }
        try Task.checkCancellation()
        return try exchange(damaged, with: partial)
    }

    /// The old file goes to the Trash as "Name (damaged)". Network drives usually have none, so it is deleted there.
    static func exchange(_ old: URL, with new: URL) throws -> Original {
        let fm = FileManager.default, folder = old.deletingLastPathComponent(), name = old.deletingPathExtension().lastPathComponent
        var aside = folder.appendingPathComponent("\(name) (damaged).\(old.pathExtension)")
        if fm.fileExists(atPath: aside.path) { aside = folder.appendingPathComponent("\(name) (damaged \(UUID().uuidString.prefix(8))).\(old.pathExtension)") }
        try fm.moveItem(at: old, to: aside)
        do { try fm.moveItem(at: new, to: old) } catch {
            try? fm.moveItem(at: aside, to: old)
            throw error
        }
        return Original.remove(aside)
    }

    // MARK: Converted again

    /// The same details and tracks as in the MP4. `isComplete` is false when a track was not found, so a person should look at it.
    public static func settings(of mp4: MediaInfo, for mkv: MediaInfo) -> (settings: JobSettings, isComplete: Bool) {
        var s = Metadata.known(mp4).settings, isComplete = true, used: Set<Int> = []
        (s.testSeconds, s.extraAudio, s.subtitles) = (0, [], [])
        func find(_ track: AudioTrack) -> AudioTrack? {
            func value(_ other: AudioTrack) -> [Int] {
                // ALAC was made from another format, the others can also be copies
                let isSameFormat = ["ac3", "eac3", "truehd"].contains(track.codec) ? other.codec == track.codec : !other.canBeCopied
                return [isSameFormat ? 1 : 0, other.channels == track.channels ? 1 : 0, other.rank, -other.id]
            }
            return mkv.audio.filter { !used.contains($0.id) && $0.languageName == track.languageName && $0.isCommentary == track.isCommentary }
                .max { value($0).lexicographicallyPrecedes(value($1)) }
        }
        var tracks = mp4.audio
        let main = tracks.removeFirst()
        s.audioTrack = mkv.preferredAudio
        if let best = mkv.audio.first(where: { $0.id == mkv.preferredAudio }), best.languageName == main.languageName, main.codec != "truehd" || best.isTrueHD {} else if let found = find(main) { s.audioTrack = found.id } else { isComplete = false }
        used.insert(s.audioTrack)
        s.audioFormat = ["truehd": .trueHD, "eac3": .eac3][main.codec] ?? .alac
        // The untouched track is the last one, see `Converter.audioInMP4`
        let isTrueHD = mkv.audio.first { $0.id == s.audioTrack }?.isTrueHD == true
        s.keepsTrueHD = isTrueHD && s.audioFormat != .trueHD && tracks.last?.isTrueHD == true
        if s.keepsTrueHD { tracks.removeLast() }
        for track in tracks {
            guard let found = find(track) else { isComplete = false; continue }
            s.extraAudio.insert(found.id)
            used.insert(found.id)
        }
        for track in mp4.subtitles {
            let same = mkv.subtitles.filter { $0.isConvertible && !s.subtitles.contains($0.id) && MediaInfo.languageName($0.language) == MediaInfo.languageName(track.language) }
            guard let found = same.first(where: { $0.name == track.name }) ?? same.first(where: { $0.isSigns == track.isSigns }) else { isComplete = false; continue }
            s.subtitles.insert(found.id)
        }
        s.keepsDolbyVision = mp4.dolbyVision != nil && mkv.canKeepDolbyVision
        if mp4.dolbyVision != nil, !mkv.canKeepDolbyVision { isComplete = false }
        return (s, isComplete)
    }
}

/// What can be copied from an MP4 to its MKV, before anything is changed
public struct DetailsCopy: Sendable, Identifiable, Equatable {
    public let mp4: URL, mkv: URL
    /// Names of the details that are new or different, such as "Genre"
    public let changes: [String]
    /// The MP4 does not say yet which MKV it was made from, or only with the ID that the MKV had before it got checksums
    public let needsOrigin: Bool
    /// The MP4 says that it was made from this MKV
    let isLinked: Bool
    /// The MKV has no checksums. All of it is read to add them.
    public let needsChecksums: Bool
    /// Size of the MKV
    public let bytes: Int64
    /// A person should choose it: they may not be the same film or episode
    public let warning: String?
    public var id: URL { mkv }

    /// Whether there is something to do with these settings
    public func isUseful(linksOrigin: Bool, addsChecksums: Bool) -> Bool { !changes.isEmpty || (linksOrigin && needsOrigin) || (addsChecksums && needsChecksums) }

    /// Copies the details. `linksOrigin`: also stores in the MP4 which MKV it belongs to. `progress` is that of reading the MKV for its checksums.
    public func run(linksOrigin: Bool, addsChecksums: Bool, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        if !changes.isEmpty { try await MKVDetails.copy(from: mp4, to: mkv) }
        var failure: Error?
        if addsChecksums, needsChecksums {
            do { try await MKVTags.addChecksums(mkv, progress: progress) } catch { failure = error }
            try Task.checkCancellation()
        }
        // Afterwards, because the checksums give the MKV another ID
        if linksOrigin, needsOrigin || isLinked, let id = await ContentHash.originID(of: mkv), await ContentHash.sourceID(ContentHash.tags(in: mp4)) != id {
            _ = try await Metadata.update(mp4, [.init(key: ContentHash.sourceTag, value: id)])
        }
        if let failure { throw failure }
    }
}

extension Library {
    /// The same film or episode, for files next to each other
    static func isSame(_ a: JobSettings, _ b: JobSettings) -> Bool {
        guard a.kind == b.kind else { return false }
        func name(_ s: String) -> String { TMDB.simplified(withoutYear(s).name) }
        if a.kind == .tvShow { return (a.season, a.episode) == (b.season, b.episode) && name(a.series) == name(b.series) }
        func fits(_ a: String, _ b: String) -> Bool { a == b || a.isEmpty || b.isEmpty }
        return name(a.title) == name(b.title) && fits(a.year, b.year) && fits(Edition.key(a.edition), Edition.key(b.edition))
    }

    /// Files with the same content, the origin, and others of the same film or episode
    public static func related(_ files: [File], to url: URL) -> [URL] {
        guard let file = files.first(where: { $0.url == url }) else { return [] }
        let ids = Set((file.report?.ids ?? []) + [file.report?.originID].compactMap { $0 })
        return files.filter { $0.url != url && (!ids.isDisjoint(with: $0.report?.ids ?? []) || isSame($0.settings, file.settings)) }.map(\.url)
    }

    /// MKVs that have other or fewer details than their MP4. Only looks at what was read already.
    public static func detailsToCopy(_ rows: [Row]) -> [DetailsCopy] {
        let all = Dictionary(rows.compactMap { row in row.file.map { ($0.url, row) } }, uniquingKeysWith: { a, _ in a })
        return rows.compactMap { row in
            guard let mkv = row.file, MKVTags.isSupported(mkv.url), let to = mkv.report else { return nil }
            let mp4s = row.others.compactMap { all[$0] }.filter { $0.file.map { Metadata.isSupported($0.url) && !$0.isTest && $0.damage == nil && $0.report?.hasDetails == true } == true }
            let ids = to.ids
            // The one that was made from it, otherwise the best one
            guard let best = mp4s.max(by: { a, b in
                func value(_ r: Row) -> (Int, Int) { (ids.contains(r.file?.report?.originID ?? "") ? 1 : 0, r.points) }
                return value(a) < value(b)
            }), let mp4 = best.file, let from = mp4.report else { return nil }
            let isLinked = ids.contains(from.originID ?? ""), isSameLength = Repair.isSameLength(from.duration, to.duration)
            let changes = from.newDetails(for: to), needsChecksums = !to.hasChecksums
            let hasNewID = isLinked && to.contentHash?.isBroken == false && from.originID != ids.first
            let needsOrigin = (from.originID == nil && isSameLength && !ids.isEmpty) || hasNewID
            let warning = isLinked ? nil : !isSameLength ? "The lengths are different (\(formatDuration(from.duration)) and \(formatDuration(to.duration))), so it may not be the same version."
                : from.originID != nil && ids.contains(where: { $0.count == from.originID?.count }) ? "The MP4 was made from another MKV." : nil
            // An MKV that may be another version is not worth a line only for its checksums
            guard !changes.isEmpty || needsOrigin || (needsChecksums && warning == nil) else { return nil }
            return DetailsCopy(mp4: mp4.url, mkv: mkv.url, changes: changes, needsOrigin: needsOrigin, isLinked: isLinked, needsChecksums: needsChecksums, bytes: to.picture.fileBytes ?? 0, warning: warning)
        }
    }
}

extension FileReport {
    private func value(_ label: String) -> String? { general.first { $0.label == label }?.value }
    /// Of the MKV that this MP4 was made from
    var originID: String? { value(Self.originLabel) }
    /// What an MP4 made from this file can say about it
    var ids: [String] { [value("Unique ID"), matroskaID].compactMap { $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    /// Labels of what `mkv` doesn't have, or has with another value
    func newDetails(for mkv: FileReport) -> [String] {
        // Those that follow from the rest are not stored in MKVs
        let labels = ["Series", "Season", "Episode", "Date", "Genre", "Network", "Description", "Long description", Self.tmdbLabel]
        func plain(_ s: String?) -> String { (s ?? "").replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
        var found: [String] = []
        if let title = value("Title"), plain(title) != plain(mkv.value("Title")) { found.append("Title") }
        for row in tags where labels.contains(row.label) {
            if plain(row.value) != plain(mkv.tags.first { $0.label == row.label }?.value) { found.append(row.label) }
        }
        if found.contains("Description") { found.removeAll { $0 == "Long description" } }
        // The pictures are not compared
        if value("Cover picture") != nil, mkv.value("Cover picture") == nil { found.append("Cover") }
        return found
    }
}
