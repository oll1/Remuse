import Foundation

/// Compares the finished MP4 with the original, bit by bit.
/// Checksums of the original are made while it is converted, so it is only read once.
public struct QualityCheck: Sendable, Equatable {
    public enum Result: Sendable, Equatable {
        case identical, different
        /// Same picture, but without the second Dolby Vision layer
        case withoutLayer
        /// 7.1 only: equal to the 5.1 mix of the original
        case mixedDown
        /// The converted track is mixed down or compressed, but the original one is there too, bit-identical
        case withOriginal
        /// Compressed again, so there is nothing to compare
        case lossy
        /// The source stores the same video in another form (m2ts)
        case notComparable
    }
    public let video: Result, audio: Result

    public var isDifferent: Bool { video == .different || audio == .different }
    public var isIdentical: Bool { video == .identical && [.identical, .withOriginal].contains(audio) }

    public var text: String {
        if isIdentical, audio == .identical { return "Video and audio are bit-identical to the original" }
        let v = switch video {
        case .identical: "Video is bit-identical to the original"
        case .different: "Video differs from the original"
        case .withoutLayer: "The HDR10 picture is bit-identical, Dolby Vision was converted to profile 8.1"
        default: "Video could not be compared"
        }
        let a = switch audio {
        case .identical: "audio is bit-identical to the original"
        case .different: "audio differs from the original"
        case .mixedDown: "audio is an exact copy of the 5.1 mix"
        case .withOriginal: "the original TrueHD track is included bit-identical"
        case .lossy: "audio was compressed to E-AC-3"
        case .notComparable, .withoutLayer: "audio could not be compared"
        }
        return "\(v), \(a)" + (isDifferent ? ". Keep the original file." : "")
    }

    // MARK: Checksums

    /// The audio has one checksum for each track
    struct Checksums: Equatable { var video: String, audio: String }

    struct Audio { let id: Int, isMixedDown: Bool, isCopied: Bool }

    /// ffmpeg arguments that write checksums of the video data and the decoded audio, or the audio data if it is copied
    static func arguments(audio: [Audio], onlyPicture: Bool = false, seconds: Int = 0, output: String) -> [String] {
        var a = (seconds > 0 ? ["-t", "\(seconds)"] : []) + ["-map", "0:v:0"] + audio.flatMap { ["-map", "0:a:\($0.id)"] } + ["-c:v", "copy"]
        // Leaves out filler, Dolby Vision data and its second layer
        if onlyPicture { a += ["-bsf:v", "filter_units=remove_types=38|62|63"] }
        for (n, track) in audio.enumerated() {
            if track.isMixedDown { a += ["-filter:a:\(n)", "aformat=channel_layouts=5.1"] }
            a += ["-c:a:\(n)", track.isCopied ? "copy" : "pcm_s24le"]
        }
        return a + ["-f", "streamhash", "-hash", "md5", "-y", output]
    }

    static func read(_ file: URL) throws -> Checksums { try parse(String(contentsOf: file, encoding: .utf8)) }

    /// Older versions of ffmpeg write "0,v,MD5=<hash>". Version 9.1 writes "0, <size>, <hash>" and lines starting with "#".
    /// Fields for side data, for example of E-AC-3, can follow and are ignored.
    /// The video is always stream 0, followed by the audio, see `arguments`.
    static func parse(_ text: String) throws -> Checksums {
        let found = hashes(text)
        var audio: [String] = []
        while let next = found["\(audio.count + 1)"] { audio.append(next) }
        guard let v = found["0"], !audio.isEmpty else { throw RemuxError("The checksums could not be read.") }
        return Checksums(video: v, audio: audio.joined(separator: " "))
    }

    /// By the number of the stream
    static func hashes(_ text: String) -> [String: String] {
        var found: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let p = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if p.count >= 3 { found[p[0]] = p[2] }
        }
        return found
    }

    init(video: Result, audio: Result) { self.video = video; self.audio = audio }

    init(original: Checksums, copy: Checksums, info: MediaInfo, settings: JobSettings) {
        let isSameForm = ["mkv", "mp4", "m4v", "mov"].contains(info.url.pathExtension.lowercased())
        video = original.video == copy.video ? (settings.keepsDolbyVision && info.canKeepDolbyVision ? .withoutLayer : .identical) : isSameForm ? .different : .notComparable
        let tracks = Converter.audioInMP4(info, settings), main = settings.audioTrack, keeps = Converter.keepsTrueHD(info, settings)
        let isCompressed = settings.audioFormat == .eac3
        // Checksums of compressed tracks always differ. Copied ones must be equal.
        let a = original.audio.split(separator: " "), b = copy.audio.split(separator: " ")
        let isSame = a.count == b.count && zip(a, b).enumerated().allSatisfy { n, pair in
            pair.0 == pair.1 || (isCompressed && tracks.indices.contains(n) && !tracks[n].isCopied)
        }
        // What is only in the MP4 in a changed form
        let changed = tracks.filter { !$0.isCopied && !(keeps && $0.track.id == main) }
        if !isSame { audio = .different }
        else if isCompressed, !changed.isEmpty { audio = .lossy }
        else if changed.contains(where: \.isMixedDown) { audio = .mixedDown }
        else { audio = keeps && (isCompressed || tracks[0].isMixedDown) ? .withOriginal : .identical }
    }
}
