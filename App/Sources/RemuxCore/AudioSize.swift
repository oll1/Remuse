import Foundation

/// How much space audio tracks take in the MP4. The size of ALAC depends on the sound, so short pieces are encoded to estimate it.
/// With a real episode of 64 minutes, the estimate was within 1 % after 1.5 seconds.
public enum AudioSize {
    public struct Measured: Sendable, Equatable { public let alac: Int64, original: Int64 }

    static let pieces = 30, seconds = 2.0

    /// Encodes pieces from the whole length of the file. Short files are encoded completely.
    public static func measure(_ info: MediaInfo, tracks: [Int]) async throws -> [Int: Measured] {
        let chosen = info.audio.filter { tracks.contains($0.id) }, total = Double(pieces) * seconds
        guard !chosen.isEmpty, info.duration > 0 else { return [:] }
        let fm = FileManager.default, work = fm.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let isShort = info.duration <= total * 2, count = isShort ? 1 : pieces
        var inputs: [String] = [], outputs: [String] = []
        func file(_ piece: Int, _ track: AudioTrack, _ type: String) -> URL { work.appendingPathComponent("\(piece)-\(track.id).\(type)") }
        for n in 0..<count {
            if !isShort { inputs += ["-ss", String(format: "%.3f", info.duration * (Double(n) + 0.5) / Double(count) - seconds / 2), "-t", "\(seconds)"] }
            inputs += ["-i", info.url.path]
            for track in chosen {
                outputs += ["-map", "\(n):a:\(track.id)"] + (track.isMixedDown(JobSettings()) ? ["-af", "aformat=channel_layouts=5.1"] : [])
                outputs += ["-c:a", "alac", "-f", "data", file(n, track, "alac").path]
                if track.bytes == nil { outputs += ["-map", "\(n):a:\(track.id)", "-c:a", "copy", "-f", "data", file(n, track, "original").path] }
            }
        }
        _ = try await ProcessRunner.output(Tools.locate("ffmpeg"), ["-nostdin", "-hide_banner", "-loglevel", "error", "-y"] + inputs + outputs)
        var result: [Int: Measured] = [:]
        for track in chosen {
            func size(_ type: String) throws -> Int64 {
                let sum = try (0..<count).reduce(Int64(0)) { $0 + ((try fm.attributesOfItem(atPath: file($1, track, type).path)[.size] as? Int64) ?? 0) }
                return isShort ? sum : Int64(Double(sum) / total * info.duration)
            }
            result[track.id] = Measured(alac: try size("alac"), original: try track.bytes ?? size("original"))
        }
        return result
    }

    /// The main track in this format. Nil while it is not known.
    public static func main(_ format: AudioFormat, _ track: AudioTrack, _ info: MediaInfo, _ measured: [Int: Measured]) -> Int64? {
        switch format {
        case .alac: measured[track.id]?.alac
        case .eac3: compressed(info)
        case .trueHD: original(track, measured)
        }
    }
    public static func original(_ track: AudioTrack, _ measured: [Int: Measured]) -> Int64? { track.bytes ?? measured[track.id]?.original }
    /// 768 kbit/s, see `Converter.arguments`
    private static func compressed(_ info: MediaInfo) -> Int64 { Int64(info.duration * 96000) }

    /// Each audio track of the MP4 with these settings
    public static func all(_ info: MediaInfo, _ settings: JobSettings, _ measured: [Int: Measured]) -> [Int64?] {
        Converter.audioInMP4(info, settings).map { entry in
            entry.isCopied ? original(entry.track, measured) : settings.audioFormat == .eac3 ? compressed(info) : measured[entry.track.id]?.alac
        }
    }

    /// Not more digits than an estimate has
    public static func text(_ bytes: Int64) -> String {
        bytes >= 995_000_000 ? String(format: "%.1f GB", Double(bytes) / 1e9) : "\(max(1, Int((Double(bytes) / 1e6).rounded()))) MB"
    }
}
