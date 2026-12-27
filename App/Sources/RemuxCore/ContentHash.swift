import CryptoKit
import Foundation

/// Checksums of the video and audio data, stored in the MP4.
/// They stay right when tags, chapters or the name change, and are known on every Mac.
public struct ContentHash: Sendable, Equatable {
    static let tag = "REMUSE_HASH", idTag = "REMUSE_ID"
    enum Kind: String, Sendable { case md5, xxh3 = "xxh3-128" }
    var kind = Kind.xxh3
    /// Such as "2026-12-27" when they were added to a finished MP4. Then it is not known whether it was still like the original.
    var added: String?
    var video: String, audio: [String]

    // MARK: Text

    /// The checksums are those of the data of the first video track and of all audio tracks, as it is stored in the file.
    /// Version 1 was only used on December 27, 2026.
    var text: String {
        "v2 \(kind.rawValue) \(added.map { "added=\($0)" } ?? "converted") video=\(video) audio=\(audio.joined(separator: ","))"
    }

    /// SHA-256 of the checksums. Files with the same picture and sound have the same ID, whatever their name, details and date are.
    /// So the origin and the version of the text are left out.
    var id: String {
        SHA256.hash(data: Data("\(kind.rawValue) video=\(video) audio=\(audio.joined(separator: ","))".utf8)).map { String(format: "%02x", $0) }.joined()
    }
    /// What is stored in the file
    var changes: [Metadata.Change] { [.init(key: Self.tag, value: text), .init(key: Self.idTag, value: id)] }

    init(kind: Kind = .xxh3, added: String? = nil, video: String, audio: [String]) { (self.kind, self.added, self.video, self.audio) = (kind, added, video, audio) }
    /// Nil for other text, or a newer version
    init?(_ text: String) {
        let hashes = #/video=([0-9a-f]{32}) audio=([0-9a-f]{32}(?:,[0-9a-f]{32})*)/#
        guard let h = text.firstMatch(of: hashes), h.range.upperBound == text.endIndex else { return nil }
        let start = text[..<h.range.lowerBound]
        if start == "v1 md5 " { kind = .md5 }
        else if let m = start.wholeMatch(of: #/v2 xxh3-128 (?:converted|added=(\d{4}-\d\d-\d\d)) /#) { added = m.1.map(String.init) }
        else { return nil }
        (video, audio) = (String(h.1), h.2.split(separator: ",").map(String.init))
    }
    /// For the report
    var origin: String { (kind == .md5 ? "MD5" : "XXH3 with 128 bits") + (added.map { ", added on \($0)" } ?? ", made when converting") }
    private static func text(in tags: [String: String], _ key: String = tag) -> String { tags.first { $0.key.uppercased() == key }?.value ?? "" }
    static func storedID(_ tags: [String: String]) -> String? {
        let id = text(in: tags, idTag)
        return id.isEmpty ? nil : id
    }
    init?(tags: [String: String]) { self.init(Self.text(in: tags)) }
    /// Also those of a newer version, which are left alone
    public static func isStored(in info: MediaInfo) -> Bool { !text(in: info.tags).isEmpty }
    /// The ID that belongs to the checksums in the file, when it is missing. It can be added without reading the file.
    static func missingID(in info: MediaInfo) -> Metadata.Change? {
        guard let hash = ContentHash(tags: info.tags), storedID(info.tags) != hash.id else { return nil }
        return .init(key: idTag, value: hash.id)
    }
    /// Nothing is left to add
    public static func isComplete(in info: MediaInfo) -> Bool { isStored(in: info) && missingID(in: info) == nil }

    /// Room for the tag in the index, see `TrackNames.placeholder`
    static func room(audio: Int) -> Int { 320 + 33 * audio }

    /// Puts the tags into the free room of a new MP4, so that the index can stay at the start
    func write(to mp4: URL) throws {
        try TrackNames.edit(mp4) { try Metadata.apply(changes, to: $0) }
    }

    /// What the file says about itself. Nil for files without it, also those of other programs.
    public static func stored(in url: URL) async -> ContentHash? {
        guard Metadata.isSupported(url), let tool = try? Tools.locate("ffprobe") else { return nil }
        guard let text = try? await ProcessRunner.output(tool, ["-v", "error", "-show_entries", "format_tags=\(tag)", "-of", "default=nw=1:nk=1", url.path]) else { return nil }
        return ContentHash(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Reading

    /// Reads the file once, for its tracks and for `whole`. `isComplete` is false when the file ends too early.
    static func read(_ url: URL, _ kind: Kind = .xxh3, whole: [Checksum] = [], fromDrive: Bool = true, read: (Int64) -> Void = { _ in }) throws -> (hash: ContentHash, isComplete: Bool) {
        let tracks = try {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            return try MP4Index.tracks(in: MP4Index.read(file).0).map { (chunks: $0, sum: kind == .md5 ? OldChecksum<Insecure.MD5>() as Checksum : XXH3()) }
        }()
        let isComplete = try FileReader.read(url, whole: whole, tracks: tracks, fromDrive: fromDrive, read: read)
        let sums = tracks.map { $0.sum.value().map { String(format: "%02x", $0) }.joined() }
        return (.init(kind: kind, video: sums[0], audio: Array(sums.dropFirst())), isComplete)
    }

    /// For a file that is known to be fine. `progress` is between 0 and 1.
    static func make(_ url: URL, added: Date? = nil, fromDrive: Bool = true, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ContentHash {
        let size = Double(max(1, CopyCheck.Stamp(url)?.size ?? 1))
        let reading = Task.detached { try read(url, fromDrive: fromDrive) { progress(min(1, Double($0) / size)) } }
        var (hash, isComplete) = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
        try Task.checkCancellation()
        guard isComplete else { throw RemuxError("The end of the file is missing.") }
        hash.added = added.map { $0.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian))) }
        return hash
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

    func isSame(_ now: ContentHash) -> Bool { video == now.video && audio == now.audio }

    /// What to show next to a checksum
    func note(_ isSame: Bool) -> FrameCheck.Line {
        .init(text: isSame ? "Not changed since \(added ?? "the conversion")" : "Damaged, or changed by another program", isSame: isSame)
    }

    public func lines(_ now: ContentHash) -> [FrameCheck.Line] {
        let since = added.map { "\($0), when its checksum was added" } ?? "the conversion"
        func line(_ what: String, _ isSame: Bool) -> FrameCheck.Line {
            .init(text: isSame ? "\(what) is unchanged since \(since)." : "\(what) is damaged, or was changed by another program.", isSame: isSame)
        }
        guard now.audio.count == audio.count else { return [line("The picture", now.video == video), .init(text: "The number of audio tracks has changed.", isSame: false)] }
        return [line("The picture", now.video == video)] + audio.indices.map { line(audio.count > 1 ? "Audio track \($0 + 1)" : "The sound", now.audio[$0] == audio[$0]) }
    }
}
