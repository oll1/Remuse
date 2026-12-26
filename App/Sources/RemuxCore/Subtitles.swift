import CryptoKit
import Foundation

/// One subtitle in the editor
public struct SubtitleCue: Codable, Equatable, Sendable {
    public var start: Double, end: Double
    public var text: String
    /// Text before any correction
    public var original: String
    /// Second reading, when it differs from the first
    public var alternative: String?
    /// File name of the picture in the store
    public var image: String?
    /// The user has looked at a doubtful subtitle
    public var isChecked = false

    public var isDoubtful: Bool { !isChecked && text == original && (alternative != nil || original.isEmpty) }
}

public enum SRT {
    public static func parse(_ s: String) -> [SubtitleCue] {
        func seconds(_ t: Substring) -> Double? {
            let p = t.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
            return p.count == 3 ? p[0] * 3600 + p[1] * 60 + p[2] : nil
        }
        var cues: [SubtitleCue] = []
        let lines = s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            if let arrow = lines[i].range(of: "-->"), let start = seconds(lines[i][..<arrow.lowerBound]), let end = seconds(lines[i][arrow.upperBound...]) {
                var text: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { text.append(lines[i]); i += 1 }
                let joined = text.joined(separator: "\n")
                cues.append(SubtitleCue(start: start, end: end, text: joined, original: joined))
            }
            i += 1
        }
        return cues
    }

    /// Cues without text are left out. `limit` cuts off everything after that time (0 = no limit).
    public static func write(_ cues: [SubtitleCue], limit: Double = 0) -> String {
        func stamp(_ t: Double) -> String {
            let ms = Int((t * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
        }
        return cues.compactMap { cue -> (SubtitleCue, String)? in
            // An empty line would end the subtitle too early
            let text = cue.text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
            return text.isEmpty || (limit > 0 && cue.start >= limit) ? nil : (cue, text)
        }.enumerated().map { "\($0 + 1)\n\(stamp($1.0.start)) --> \(stamp($1.0.end))\n\($1.1)\n" }.joined(separator: "\n")
    }
}

/// Checked subtitles on disk, so corrections survive quitting the app.
/// They belong to the name and size of the video and are still found after moving it.
public struct SubtitleStore: Sendable {
    public let folder: URL

    public static var defaultRoot: URL {
        AppFolder.url.appendingPathComponent("Subtitles")
    }

    public init(video: URL, root: URL = defaultRoot) {
        let size = (try? video.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let hash = SHA256.hash(data: Data("\(video.lastPathComponent)|\(size)".utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        folder = root.appendingPathComponent(hash)
    }

    private func file(_ track: Int) -> URL { folder.appendingPathComponent("track-\(track).json") }
    func imageFolder(_ track: Int) -> URL { folder.appendingPathComponent("images-\(track)") }
    public func image(_ cue: SubtitleCue, track: Int) -> URL? { cue.image.map { imageFolder(track).appendingPathComponent($0) } }

    /// Nil when nothing is saved, or when it was read by an older text recognition and has no changes by the user
    public func load(track: Int) -> [SubtitleCue]? {
        guard let cues = (try? Data(contentsOf: file(track))).flatMap({ try? JSONDecoder().decode([SubtitleCue].self, from: $0) }) else { return nil }
        let isCurrent = (try? String(contentsOf: versionFile(track), encoding: .utf8)) == SubtitleReader.version
        return isCurrent || cues.contains { $0.text != $0.original } ? cues : nil
    }
    private func versionFile(_ track: Int) -> URL { folder.appendingPathComponent("track-\(track).version") }
    /// After reading a track, not after corrections: they do not make an old reading better
    func markAsCurrent(track: Int) throws { try SubtitleReader.version.write(to: versionFile(track), atomically: true, encoding: .utf8) }
    public func save(_ cues: [SubtitleCue], track: Int) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(cues).write(to: file(track), options: .atomic)
    }
    public func delete() { try? FileManager.default.removeItem(at: folder) }

    /// Removes subtitles that have not been changed for a long time
    public static func removeOld(root: URL = defaultRoot, days: Double = 90) {
        for folder in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let newest = files.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
            if let newest, newest.timeIntervalSinceNow < -days * 86400 { try? FileManager.default.removeItem(at: folder) }
        }
    }
}

public enum SubtitleReader {
    /// Increase this when PgsToSrt reads better, so saved readings without changes are read again
    static let version = "4"

    static func file(_ track: SubtitleTrack, _ type: String, in work: URL) -> URL { work.appendingPathComponent("\(track.id).\(type)") }

    /// Writes every track as .srt into `work`. With a store, pictures and doubtful readings are kept for the editor.
    static func export(
        _ tracks: [SubtitleTrack], of info: MediaInfo, testSeconds: Int, to work: URL, store: SubtitleStore?,
        report: @escaping @Sendable (ConversionProgress) -> Void
    ) async throws {
        guard !tracks.isEmpty else { return }
        var a = ["-hide_banner", "-loglevel", "error", "-y"]
        if testSeconds > 0 { a += ["-t", "\(testSeconds)"] }
        a += ["-i", info.url.path]
        for t in tracks {
            a += ["-map", "0:s:\(t.id)"]
            a += t.isImage ? ["-c:s", "copy", file(t, "sup", in: work).path] : ["-c:s", "srt", file(t, "srt", in: work).path]
        }
        let length = testSeconds > 0 ? min(info.duration, Double(testSeconds)) : info.duration
        try await FFmpeg.run(a, step: "Extracting subtitles", length: length, report: report)

        for (n, t) in tracks.enumerated() where t.isImage {
            let step = "Reading subtitles" + (tracks.count > 1 ? " (\(n + 1) of \(tracks.count), \(t.name))" : "")
            report(.init(step: step, detail: "Starting text recognition"))
            var arguments = [file(t, "sup", in: work).path, file(t, "srt", in: work).path]
            if let store {
                try? FileManager.default.removeItem(at: store.imageFolder(t.id))
                try FileManager.default.createDirectory(at: store.imageFolder(t.id), withIntermediateDirectories: true)
                arguments += ["--cues", store.imageFolder(t.id).path]
            }
            let start = Date()
            try await ProcessRunner.run(Tools.subtitleReader(), arguments) { line in
                let p = line.split(separator: " ")
                guard p.count == 3, p[0] == "progress", let done = Double(p[1]), let total = Double(p[2]), done > 0 else { return }
                report(.timed(step, "\(Int(done)) of \(Int(total)) converted", done / max(1, total), since: start))
            }
        }
    }

    /// Reads tracks for the editor and saves them in the store. Existing corrections of these tracks are replaced.
    public static func check(
        _ tracks: [SubtitleTrack], of info: MediaInfo, store: SubtitleStore, report: @escaping @Sendable (ConversionProgress) -> Void
    ) async throws {
        struct Read: Decodable { var start: Double, end: Double, text: String, alternative: String?, image: String }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        try await export(tracks, of: info, testSeconds: 0, to: work, store: store, report: report)
        for t in tracks {
            let cues: [SubtitleCue]
            if t.isImage {
                let list = store.imageFolder(t.id).appendingPathComponent("cues.json")
                cues = try JSONDecoder().decode([Read].self, from: Data(contentsOf: list)).map {
                    SubtitleCue(start: $0.start, end: $0.end, text: $0.text, original: $0.text, alternative: $0.alternative, image: $0.image)
                }
            } else { cues = SRT.parse(try String(contentsOf: file(t, "srt", in: work), encoding: .utf8)) }
            try store.save(cues, track: t.id)
            try store.markAsCurrent(track: t.id)
        }
    }
}
