import CryptoKit
import Foundation

/// Checksums of the video and audio data, stored in the MP4 or MKV.
/// They stay right when tags, chapters or the name change, and are known on every Mac.
public struct ContentHash: Sendable, Equatable {
    static let tag = "REMUSE_HASH", idTag = "REMUSE_ID", sourceTag = "REMUSE_SOURCE_ID"
    static let tags = [tag, idTag, sourceTag]
    enum Kind: String, Sendable { case md5, xxh3 = "xxh3-128" }
    var kind = Kind.xxh3
    /// Such as "2026-12-27" when they were added to a finished MP4. Then it is not known whether it was still like the original.
    var added: String?
    var video: String, audio: [String]
    /// Format and size of the video track and all audio tracks, such as "alac/1234567". Damage does not change them,
    /// so a track is still recognized when its checksum doesn't fit. Empty in files from before version 3.
    var kinds: [String] = []
    /// The checksums don't fit the ID in the file, so the tag itself was damaged
    var isBroken = false

    // MARK: Text

    /// The checksums are those of the data of the first video track and of all audio tracks, as it is stored in the file.
    /// Version 3: "v3 xxh3-128 converted video=hvc1/<size>/<checksum> audio=alac/<size>/<checksum>,…"
    /// Versions 1 (MD5) and 2 (without format and size) were only used on December 27, 2026.
    var text: String {
        let entries = kinds.count == audio.count + 1 ? zip(kinds, [video] + audio).map { "\($0)/\($1)" } : [video] + audio
        return "v\(kinds.isEmpty ? 2 : 3) \(kind.rawValue) \(added.map { "added=\($0)" } ?? "converted") video=\(entries[0]) audio=\(entries.dropFirst().joined(separator: ","))"
    }

    /// SHA-256 of the checksums. Files with the same picture and sound have the same ID, whatever their name, details, date and order of tracks are.
    /// So the origin and the version of the text are left out, and the audio tracks are sorted.
    var id: String { id(audio.sorted()) }
    private func id(_ audio: [String]) -> String {
        SHA256.hash(data: Data("\(kind.rawValue) video=\(video) audio=\(audio.joined(separator: ","))".utf8)).map { String(format: "%02x", $0) }.joined()
    }
    /// What is stored in the file
    var changes: [Metadata.Change] { [.init(key: Self.tag, value: text), .init(key: Self.idTag, value: id)] }

    init(kind: Kind = .xxh3, added: String? = nil, video: String, audio: [String]) { (self.kind, self.added, self.video, self.audio) = (kind, added, video, audio) }
    /// Nil for other text, or a newer version
    init?(_ text: String) {
        let parts = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4, parts[parts.count - 2].hasPrefix("video="), parts[parts.count - 1].hasPrefix("audio=") else { return nil }
        let start = parts.dropLast(2).joined(separator: " ")
        var isNew = false
        if start == "v1 md5" { kind = .md5 }
        else if let m = start.wholeMatch(of: #/v([23]) (md5|xxh3-128) (?:converted|added=(\d{4}-\d\d-\d\d))/#), let kind = Kind(rawValue: String(m.2)) {
            (isNew, self.kind, added) = (m.1 == "3", kind, m.3.map(String.init))
        } else { return nil }
        let entries = [parts[parts.count - 2].dropFirst(6)] + parts[parts.count - 1].dropFirst(6).split(separator: ",", omittingEmptySubsequences: false)
        var hashes: [String] = []
        for entry in entries {
            guard let m = entry.wholeMatch(of: #/(?:([0-9A-Za-z_.\-]{4}/\d+)/)?([0-9a-f]{32})/#), (m.1 != nil) == isNew else { return nil }
            hashes.append(String(m.2))
            if let kind = m.1 { kinds.append(String(kind)) }
        }
        (video, audio) = (hashes[0], Array(hashes.dropFirst()))
    }
    /// For the report
    var origin: String { (kind == .md5 ? "MD5" : "XXH3 with 128 bits") + (added.map { ", added on \($0)" } ?? ", made when converting") + (isBroken ? ", but damaged" : "") }
    static func origin(_ tags: [String: String]) -> String? { ContentHash(tags: tags)?.origin ?? (text(in: tags).isEmpty ? nil : "Damaged, or made by a newer version of Remuse") }
    private static func text(in tags: [String: String], _ key: String = tag) -> String { tags.first { $0.key.uppercased() == key }?.value ?? "" }
    static func storedID(_ tags: [String: String]) -> String? {
        let id = text(in: tags, idTag)
        return id.isEmpty ? nil : id
    }
    /// Of the file that this one was made from
    static func sourceID(_ tags: [String: String]) -> String? {
        let id = text(in: tags, sourceTag)
        return id.isEmpty ? nil : id
    }
    /// The ID to remember in an MP4 that is made from this file. Nil when it has none, or its checksums are damaged.
    static func reliableID(_ tags: [String: String]) -> String? { ContentHash(tags: tags).flatMap { $0.isBroken ? nil : storedID(tags) } }
    /// What an MP4 remembers about the file it is made from. Without checksums in it, this is the ID that every MKV has.
    static func originID(_ info: MediaInfo) -> String? { reliableID(info.tags) ?? MKVTags.uniqueID(info.url) }
    static func originID(of mkv: URL) async -> String? { reliableID(await tags(in: mkv)) ?? MKVTags.uniqueID(mkv) }
    init?(tags: [String: String]) {
        self.init(Self.text(in: tags))
        // Until December 27, 2026, the audio tracks were not sorted for the ID
        if let stored = Self.storedID(tags) { isBroken = stored != id && stored != id(audio) }
    }
    /// Also those of a newer version, which are left alone
    public static func isStored(in info: MediaInfo) -> Bool { !text(in: info.tags).isEmpty }
    /// What a file with checksums from an older version still needs. It can be added without reading picture and sound.
    static func completion(of info: MediaInfo) -> [Metadata.Change] {
        guard !isComplete(in: info), var hash = ContentHash(tags: info.tags) else { return [] }
        if hash.kinds.isEmpty, hash.audio.count == info.audio.count, let kinds = try? kinds(of: info.url) { hash.kinds = kinds }
        return hash.changes
    }
    /// Nothing is left to add. Damaged checksums stay as they are, because a new ID would hide the damage.
    public static func isComplete(in info: MediaInfo) -> Bool {
        guard let hash = ContentHash(tags: info.tags), !hash.isBroken else { return isStored(in: info) }
        return storedID(info.tags) == hash.id && (!hash.kinds.isEmpty || hash.audio.count != info.audio.count)
    }

    /// Room for the tags in the index, also for the ID on TMDB, see `TrackNames.placeholder`
    static func room(audio: Int) -> Int { 640 + 60 * audio }

    /// Puts the tags into the free room of a new MP4, so that the index can stay at the start
    /// `source`: the ID of the file it was made from
    func write(to mp4: URL, source: String? = nil) throws {
        try TrackNames.edit(mp4) { try Metadata.apply(changes + (source.map { [.init(key: Self.sourceTag, value: $0)] } ?? []), to: $0) }
    }

    /// What the file says about itself. Nil for files without it, also those of other programs.
    public static func stored(in url: URL) async -> ContentHash? {
        ContentHash(tags: await tags(in: url))
    }
    /// Only those of Remuse. Empty when the file can't be read.
    static func tags(in url: URL) async -> [String: String] {
        guard Metadata.isSupported(url) || MKVTags.isSupported(url), let tool = try? Tools.locate("ffprobe") else { return [:] }
        guard let text = try? await ProcessRunner.output(tool, ["-v", "error", "-show_entries", "format_tags=\(tags.joined(separator: ","))", "-of", "default=nw=1", url.path]) else { return [:] }
        // Such as "TAG:REMUSE_ID=…"
        let tags = text.split(whereSeparator: \.isNewline).compactMap { line -> (String, String)? in
            guard let at = line.firstIndex(of: "=") else { return nil }
            return (String(line[..<at].dropFirst(4)), line[line.index(after: at)...].trimmingCharacters(in: .whitespaces))
        }
        return Dictionary(tags, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Reading

    static func kinds(in index: Data) throws -> [String] { try MP4Index.contents(of: index).map(\.kind) }
    /// Only reads the index
    static func kinds(of url: URL) throws -> [String] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try kinds(in: MP4Index.read(file).0)
    }

    /// Reads the file once, for its tracks and for `whole`. `isComplete` is false when the file ends too early.
    static func read(_ url: URL, _ kind: Kind = .xxh3, whole: [Checksum] = [], fromDrive: Bool = true, read: @escaping (Int64) -> Void = { _ in }) throws -> (hash: ContentHash, isComplete: Bool) {
        if MKVTags.isSupported(url) {
            let (video, audio, isComplete) = try MKVReader.read(url, whole: whole, fromDrive: fromDrive, sum: { kind == .md5 ? OldChecksum<Insecure.MD5>() as Checksum : XXH3() }, read: read)
            func hex(_ t: MKVReader.Track) -> String { t.sum.value().map { String(format: "%02x", $0) }.joined() }
            var hash = ContentHash(kind: kind, video: hex(video), audio: audio.map(hex))
            hash.kinds = ([video] + audio).map { "\($0.format)/\($0.bytes)" }
            return (hash, isComplete)
        }
        let tracks = try {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            return try MP4Index.contents(of: MP4Index.read(file).0).map { (kind: $0.kind, chunks: $0.chunks, sum: kind == .md5 ? OldChecksum<Insecure.MD5>() as Checksum : XXH3()) }
        }()
        let isComplete = try FileReader.read(url, whole: whole, tracks: tracks.map { ($0.chunks, $0.sum) }, fromDrive: fromDrive, read: read)
        let sums = tracks.map { $0.sum.value().map { String(format: "%02x", $0) }.joined() }
        var hash = ContentHash(kind: kind, video: sums[0], audio: Array(sums.dropFirst()))
        hash.kinds = tracks.map(\.kind)
        return (hash, isComplete)
    }

    /// For a file that is known to be fine. `progress` is between 0 and 1.
    static func make(_ url: URL, added: Date? = nil, fromDrive: Bool = true, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ContentHash {
        let size = Double(max(1, CopyCheck.Stamp(url)?.size ?? 1))
        let reading = Task.detached { try read(url, fromDrive: fromDrive) { progress(min(1, Double($0) / size)) } }
        var (hash, isComplete) = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
        try Task.checkCancellation()
        guard isComplete else { throw RemuxError("The end of the file is missing, or its structure is damaged.") }
        hash.added = added.map { $0.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian))) }
        return hash
    }

    /// Reads all of an MP4 or MKV without checksums and stores them with their ID. Nothing else in the file changes.
    public static func add(to url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        if MKVTags.isSupported(url) { return try await MKVTags.addChecksums(url, progress: progress) }
        guard FileManager.default.isWritableFile(atPath: url.path) else { throw RemuxError("\(url.lastPathComponent) is write-protected.") }
        _ = try await Metadata.update(url, [], addsChecksums: true, repairs: false, progress: progress)
    }

    // MARK: Checking

    /// The checksums of the file as it is now. Reads all of it, and only fails when it can't be read.
    public func current(_ url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ContentHash {
        let size = Double(max(1, CopyCheck.Stamp(url)?.size ?? 1)), kind = kind
        let reading = Task.detached { try Self.read(url, kind) { progress(min(1, Double($0) / size)) }.hash }
        let now = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
        try Task.checkCancellation()
        return now
    }
    func check(_ url: URL) async throws -> [FrameCheck.Line] { lines(try await current(url)) }

    /// Which stored checksum belongs to each audio track of the file, because another program may have moved, removed or added tracks.
    /// `hashes` is nil before the file was read. Then a track without a sure match gets none.
    func places(_ now: [String], hashes: [String]?) -> [Int?] {
        let count = hashes?.count ?? now.count
        var result = [Int?](repeating: nil, count: count), free = Array(audio.indices)
        func pair(_ fits: (Int, Int) -> Bool) {
            // Those in the same place first, so that equal tracks are not mixed up
            for i in 0..<count where result[i] == nil && free.contains(i) && fits(i, i) { result[i] = i; free.removeAll { $0 == i } }
            for i in 0..<count where result[i] == nil {
                if let at = free.firstIndex(where: { fits(i, $0) }) { result[i] = free.remove(at: at) }
            }
        }
        let isKnown = kinds.count == audio.count + 1 && now.count == count && now.contains { !$0.isEmpty }
        if let hashes { pair { hashes[$0] == audio[$1] } }
        if isKnown { pair { now[$0] == kinds[$1 + 1] } }
        // Something is wrong with what is left, or there is nothing else to go by
        if hashes != nil || (!isKnown && count == audio.count) { pair { _, _ in true } }
        return result
    }
    private func places(_ now: ContentHash) -> [Int?] { places(Array(now.kinds.dropFirst()), hashes: now.audio) }

    public func isDamaged(_ now: ContentHash) -> Bool { isSame(now) == false }
    /// Nil when it can't be said, because the stored checksums are damaged.
    /// Audio tracks that another program removed or added are no damage.
    func isSame(_ now: ContentHash) -> Bool? {
        let isSame = video == now.video && zip(places(now), now.audio).allSatisfy { place, hash in place.map { audio[$0] == hash } ?? true }
        return isSame ? true : isBroken ? nil : false
    }

    /// The stored checksum of each audio track, and what to show next to it
    func results(_ now: ContentHash) -> [(hash: String, note: FrameCheck.Line)?] {
        zip(places(now), now.audio).map { place, hash in place.map { (audio[$0], note(audio[$0] == hash)) } }
    }
    func note(_ isSame: Bool) -> FrameCheck.Line {
        .init(text: isSame ? "Not changed since \(added ?? "the conversion")" : isBroken ? "Can't be checked, the stored checksum is damaged" : "Damaged, or changed by another program", isSame: isSame)
    }

    /// Whether the ID in the file is the one that its picture and sound give now
    func idNote(_ stored: String, _ now: ContentHash) -> FrameCheck.Line {
        // Until December 27, 2026, the audio tracks were not sorted for the ID
        if stored == now.id || (stored == id(audio) && id == now.id) { return .init(text: "Valid, fits the picture and sound", isSame: true) }
        return .init(text: id == now.id ? "Not valid, the ID itself is damaged" : isSame(now) == true ? "No longer valid, audio tracks were added or removed" : "Not valid for this picture and sound", isSame: false)
    }

    public func lines(_ now: ContentHash) -> [FrameCheck.Line] {
        let since = added.map { "\($0), when its checksum was added" } ?? "the conversion"
        func line(_ what: String, _ isSame: Bool) -> FrameCheck.Line {
            .init(text: isSame ? "\(what) is unchanged since \(since)." : isBroken ? "\(what) can't be checked, because the stored checksum is damaged." : "\(what) is damaged, or was changed by another program.", isSame: isSame)
        }
        let places = places(now), missing = audio.count - places.count { $0 != nil }
        var lines = [line("The picture", now.video == video)] + places.enumerated().map { i, place in
            let name = now.audio.count > 1 ? "Audio track \(i + 1)" : "The sound"
            guard let place else { return .init(text: "\(name) was added later by another program, so there is no checksum for it.", isSame: false) }
            return line(name, audio[place] == now.audio[i])
        }
        if missing > 0 { lines.append(.init(text: missing == 1 ? "One audio track was removed by another program." : "\(missing) audio tracks were removed by another program.", isSame: false)) }
        if isBroken { lines.append(.init(text: "The checksums in the file don't fit their unique ID, so a part of them is damaged.", isSame: false)) }
        return lines
    }
}

extension MediaInfo {
    public var hasIntactChecksums: Bool { ContentHash.reliableID(tags) != nil }
}
