import Foundation

/// Checksums of the video and audio data, stored in the MP4 when it was found to be equal to the original.
/// They stay right when tags, chapters or the name change, and are known on every Mac.
/// MD5 is enough: it only has to find accidental damage. Whoever forges a file can also change the tag.
public struct ContentHash: Sendable, Equatable {
    static let tag = "REMUSE_HASH"
    let video: String, audio: [String]

    // MARK: Text

    /// The version tells how it was made: MD5 of the data of the first video track and all audio tracks, as it is stored in the file
    var text: String { "v1 md5 video=\(video) audio=\(audio.joined(separator: ","))" }

    init(video: String, audio: [String]) { self.video = video; self.audio = audio }
    /// Nil for other text, or a newer version
    init?(_ text: String) {
        guard let m = text.wholeMatch(of: #/v1 md5 video=([0-9a-f]{32}) audio=([0-9a-f]{32}(?:,[0-9a-f]{32})*)/#) else { return nil }
        self.init(video: String(m.1), audio: m.2.split(separator: ",").map(String.init))
    }
    init?(tags: [String: String]) {
        guard let text = tags.first(where: { $0.key.uppercased() == Self.tag })?.value else { return nil }
        self.init(text)
    }

    // MARK: Making

    /// For ffmpeg. Nothing is decoded, so the version of ffmpeg doesn't matter. The input needs "-ignore_editlist 1".
    static func arguments(output: String) -> [String] {
        ["-map", "0:v:0", "-map", "0:a", "-c", "copy", "-f", "streamhash", "-hash", "md5", "-y", output]
    }
    static func read(_ file: URL) throws -> ContentHash {
        let sums = try QualityCheck.read(file)
        return .init(video: sums.video, audio: sums.audio.split(separator: " ").map(String.init))
    }

    /// Room for the tag in the index, see `TrackNames.placeholder`
    static func room(audio: Int) -> Int { 160 + 33 * audio }

    /// Puts the tag into the free room of a new MP4, so that the index can stay at the start
    func write(to mp4: URL) throws {
        try TrackNames.edit(mp4) { try Metadata.apply([.init(key: Self.tag, value: text)], to: $0) }
    }

    // MARK: Checking

    /// What the file says about itself. Nil for files without it, also those of other programs.
    public static func stored(in url: URL) async -> ContentHash? {
        guard Metadata.isSupported(url), let tool = try? Tools.locate("ffprobe") else { return nil }
        guard let text = try? await ProcessRunner.output(tool, ["-v", "error", "-show_entries", "format_tags=\(tag)", "-of", "default=nw=1:nk=1", url.path]) else { return nil }
        return ContentHash(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Reads the whole file. Only fails when it can't be read.
    public func check(_ url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [FrameCheck.Line] {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        let length = try await MediaInfo.read(url).duration
        // Otherwise the memory of this Mac would be checked instead of the drive
        await Task.detached { Drive.forget(url) }.value
        try await ProcessRunner.run(
            Tools.locate("ffmpeg"), ["-nostdin", "-hide_banner", "-loglevel", "error", "-nostats", "-progress", "pipe:1", "-ignore_editlist", "1", "-i", url.path] + Self.arguments(output: output.path)
        ) { line in
            guard length > 0, line.hasPrefix("out_time_us="), let time = Double(line.dropFirst(12)) else { return }
            progress(min(1, max(0, time / 1e6 / length)))
        }
        return lines(try Self.read(output))
    }

    func lines(_ now: ContentHash) -> [FrameCheck.Line] {
        func line(_ what: String, _ isSame: Bool) -> FrameCheck.Line {
            .init(text: isSame ? "\(what) is unchanged since the conversion." : "\(what) is damaged, or was changed by another program.", isSame: isSame)
        }
        guard now.audio.count == audio.count else { return [line("The picture", now.video == video), .init(text: "The number of audio tracks has changed.", isSame: false)] }
        return [line("The picture", now.video == video)] + audio.indices.map { line(audio.count > 1 ? "Audio track \($0 + 1)" : "The sound", now.audio[$0] == audio[$0]) }
    }
}
