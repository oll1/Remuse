import Foundation

/// Which of several tracks is the best: lossless first, then more channels, then Atmos, then the better format.
enum AudioQuality {
    static func rank(_ format: String, channels: Int, isAtmos: Bool) -> Int {
        let isLossless = ["TRUEHD", "MLP", "DTSHDMA", "LPCM", "FLAC", "ALAC"].contains(format)
        let lossy = ["DTSHD": 4, "DTS": 3, "EAC3": 2, "AC3": 1][format] ?? 0
        return (isLossless ? 10_000 : 0) + channels * 100 + (isAtmos ? 50 : 0) + lossy
    }

    /// Name of the format from ffprobe
    static func format(codec: String, profile: String) -> String {
        if codec == "dts" {
            if profile.contains("HD MA") { return "DTSHDMA" }
            return profile.contains("HRA") ? "DTSHD" : profile.contains("Express") ? "DTSHDLBR" : "DTS"
        }
        return codec.hasPrefix("pcm_") ? "LPCM" : codec.uppercased()
    }
}

public struct AudioTrack: Identifiable, Hashable, Sendable {
    public let id: Int  // position among the audio tracks
    public let codec: String, language: String, title: String
    public let channels: Int
    public let isDefault: Bool, isCommentary: Bool
    let rank: Int
    public var isAtmos = false
    /// Size in the file, nil when it doesn't say
    public var bytes: Int64?

    static func layoutName(_ channels: Int) -> String {
        [1: "Mono", 2: "Stereo", 6: "5.1", 7: "6.1", 8: "7.1"][channels] ?? "\(channels) channels"
    }

    /// Name in the MP4. The old one ("DTS-HD MA 5.1") would be wrong after converting.
    func convertedName(_ format: AudioFormat) -> String {
        let most = format == .eac3 ? 6 : 7  // more channels are mixed down to 5.1
        return named((format == .eac3 ? "E-AC-3 " : "ALAC ") + Self.layoutName(channels > most ? 6 : channels))
    }
    var copiedName: String { named((["ac3": "AC-3 ", "truehd": "TrueHD "][codec] ?? "E-AC-3 ") + (isAtmos && codec == "truehd" ? "Atmos " : "") + Self.layoutName(channels)) }
    public var layout: String { Self.layoutName(channels) }
    /// TrueHD can be stored in an MP4, but Apple devices don't play it
    public var isTrueHD: Bool { codec == "truehd" }
    private func named(_ name: String) -> String {
        isCommentary ? "Commentary - \(name)" : name
    }

    /// Extra tracks in Dolby Digital are copied. As ALAC they would be several times bigger, but not better.
    public var canBeCopied: Bool { ["ac3", "eac3"].contains(codec) }
    func isCopied(_ settings: JobSettings) -> Bool {
        id == settings.audioTrack ? isTrueHD && settings.audioFormat == .trueHD : canBeCopied
    }
    public func isMixedDown(_ settings: JobSettings) -> Bool { channels > 7 && !isCopied(settings) }

    public var isEnglish: Bool { MediaInfo.isEnglish(language) }
    public var languageName: String { MediaInfo.languageName(language) }
    public var label: String {
        let layout = Self.layoutName(channels)
        let name = MediaInfo.languageName(language)
        return [name, layout, codec.uppercased(), title].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

public struct SubtitleTrack: Identifiable, Hashable, Sendable {
    public let id: Int  // position among the subtitle tracks
    public let codec: String, language: String, title: String
    public var isSigns: Bool
    let bytes: Int

    public var isEnglish: Bool { MediaInfo.isEnglish(language) }
    public var isImage: Bool { codec == "hdmv_pgs_subtitle" }
    public var isConvertible: Bool {
        // The text recognition is set up for English only
        isImage ? isEnglish : ["subrip", "ass", "ssa", "mov_text", "webvtt", "text"].contains(codec)
    }
    public var name: String { title.isEmpty ? (isSigns ? "Signs & Songs" : "Full") : title }
    public var label: String {
        "\(MediaInfo.languageName(language)) · \(name)" + (isImage ? " · text recognition" : "")
    }
}

/// Dolby Vision is stored on top of a normal picture, which other players use alone.
public struct DolbyVision: Sendable, Equatable {
    let profile: Int
    /// What the normal picture is: 1 and 6 = HDR10, 2 = SDR, 4 = HLG, 0 = there is none
    let compatibility: Int

    /// Without the Dolby data, the colors of profile 5 are wrong. Blu-rays always have a normal picture.
    var hasNormalPicture: Bool { profile == 7 || (profile != 5 && compatibility != 0) }
    /// What is left in the MP4
    var normalPicture: String { profile == 7 ? "HDR10" : [2: "SDR", 4: "HLG"][compatibility] ?? "HDR10" }
    var name: String { "Dolby Vision profile \(profile)" + (profile == 8 ? ".\(compatibility)" : "") }
}

public struct MediaInfo: Sendable {
    public internal(set) var url: URL
    public let duration: Double
    public let videoCodec: String
    public let width: Int, height: Int
    public let isHDR: Bool
    public internal(set) var dolbyVision: DolbyVision?
    public let frameRate: Double
    public let title: String
    /// Tags of the whole file
    public let tags: [String: String]
    public let audio: [AudioTrack]
    public let subtitles: [SubtitleTrack]
    /// A poster or another picture for the whole file
    public internal(set) var hasCover = false

    static func isEnglish(_ language: String) -> Bool {
        language == "eng" || language == "en" || language.hasPrefix("en-") || language.hasPrefix("eng-")
    }
    static func languageName(_ code: String) -> String {
        code.isEmpty || code == "und" ? "Unknown language" : Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    public static func read(_ url: URL) async throws -> MediaInfo {
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw RemuxError("The file does not exist or may not be read: \(url.path)")
        }
        let json = try await ProcessRunner.output(
            Tools.locate("ffprobe"), ["-v", "error", "-show_streams", "-show_format", "-of", "json", url.path])
        return try parse(Data(json.utf8), url: url)
    }

    // MARK: ffprobe output

    private struct Probe: Decodable {
        struct Stream: Decodable {
            var codec_type: String?, codec_name: String?, profile: String?, bit_rate: String?, duration: String?, avg_frame_rate: String?, color_transfer: String?
            var width: Int?, height: Int?, channels: Int?
            var tags: [String: String]?
            var disposition: [String: Int]?
            var side_data_list: [SideData]?
        }
        struct SideData: Decodable { var dv_profile: Int?, dv_bl_signal_compatibility_id: Int? }
        struct Format: Decodable { var duration: String?, tags: [String: String]? }
        var streams: [Stream]?
        var format: Format?
    }

    /// Seconds in all "DURATION" tags. After cutting, a new one can stand next to the "DURATION-eng" of the whole file.
    static func lengths(_ tags: [String: String]?) -> [Double] {
        (tags ?? [:]).filter { $0.key == "DURATION" || $0.key.hasPrefix("DURATION-") }.map { $0.value.split(separator: ":").compactMap { Double($0) }.reduce(0) { $0 * 60 + $1 } }
    }

    private static func size(of s: Probe.Stream, length: Double) -> Int64? {
        func tag(_ name: String) -> String? { s.tags?.first { $0.key == name || $0.key.hasPrefix(name + "-") }?.value }
        if let bytes = tag("NUMBER_OF_BYTES").flatMap({ Int64($0) }), bytes > 0 {
            // Cutting a file can leave the numbers of the whole one
            let lengths = lengths(s.tags)
            if !lengths.isEmpty, lengths.allSatisfy({ abs($0 - length) < max(5, length * 0.02) }) { return bytes }
        }
        guard let rate = s.bit_rate.flatMap({ Double($0) }), rate > 0, length > 0 else { return nil }
        return Int64(rate / 8 * (s.duration.flatMap { Double($0) } ?? length))
    }

    static func parse(_ data: Data, url: URL) throws -> MediaInfo {
        let probe = try JSONDecoder().decode(Probe.self, from: data)
        let streams = probe.streams ?? []
        guard let video = streams.first(where: { $0.codec_type == "video" && $0.disposition?["attached_pic"] != 1 }) else {
            throw RemuxError("No video track found.")
        }
        let audio = streams.filter { $0.codec_type == "audio" }.enumerated().map { i, s in
            // MP4 files call it "name"
            let title = s.tags?["title"] ?? s.tags?["name"] ?? ""
            return AudioTrack(
                id: i, codec: s.codec_name ?? "", language: s.tags?["language"] ?? "", title: title,
                channels: s.channels ?? 0, isDefault: s.disposition?["default"] == 1,
                isCommentary: s.disposition?["comment"] == 1 || title.localizedCaseInsensitiveContains("commentary"),
                rank: AudioQuality.rank(
                    AudioQuality.format(codec: s.codec_name ?? "", profile: s.profile ?? ""), channels: s.channels ?? 0, isAtmos: s.profile?.contains("Atmos") == true),
                isAtmos: s.profile?.contains("Atmos") == true, bytes: size(of: s, length: Double(probe.format?.duration ?? "") ?? 0))
        }
        guard !audio.isEmpty else { throw RemuxError("No audio track found.") }

        var subtitles = streams.filter { $0.codec_type == "subtitle" }.enumerated().map { i, s in
            let title = s.tags?["title"] ?? s.tags?["name"] ?? ""
            return SubtitleTrack(
                id: i, codec: s.codec_name ?? "", language: s.tags?["language"] ?? "", title: title,
                isSigns: s.disposition?["forced"] == 1 || ["sign", "song", "forced"].contains { title.localizedCaseInsensitiveContains($0) },
                bytes: Int(s.tags?.first { $0.key.hasPrefix("NUMBER_OF_BYTES") }?.value ?? "") ?? 0)
        }
        // A track much smaller than another one of the same language only has signs and songs
        for i in subtitles.indices where subtitles[i].bytes > 0 {
            let largest = subtitles.filter { $0.codec == subtitles[i].codec && $0.language == subtitles[i].language }.map(\.bytes).max() ?? 0
            if subtitles[i].bytes * 3 < largest { subtitles[i].isSigns = true }
        }

        let rate = (video.avg_frame_rate ?? "").split(separator: "/").compactMap { Double($0) }
        return MediaInfo(
            url: url, duration: Double(probe.format?.duration ?? "") ?? 0, videoCodec: video.codec_name ?? "",
            width: video.width ?? 0, height: video.height ?? 0,
            isHDR: ["smpte2084", "arib-std-b67"].contains(video.color_transfer ?? ""),
            dolbyVision: video.side_data_list?.lazy.compactMap { d in d.dv_profile.map { .init(profile: $0, compatibility: d.dv_bl_signal_compatibility_id ?? 0) } }.first,
            frameRate: rate.count == 2 && rate[1] > 0 ? rate[0] / rate[1] : 0,
            title: probe.format?.tags?["title"] ?? "", tags: probe.format?.tags ?? [:], audio: audio, subtitles: subtitles, hasCover: streams.contains { $0.disposition?["attached_pic"] == 1 })
    }

    /// macOS, iPhone and Apple TV have no decoder for VC-1, which some older Blu-rays use. Copying it gives an MP4 that doesn't play.
    public var videoProblem: String? {
        if ["vc1", "wmv3"].contains(videoCodec) { return "Apple devices can't play VC-1 video, so this file is not converted." }
        if let dolbyVision, !dolbyVision.hasNormalPicture {
            return "This \(dolbyVision.name) video has no normal HDR picture. Its colors would be wrong in the MP4, so it is not converted."
        }
        return nil
    }

    /// Discs have profile 7, which can be turned into 8.1
    public var canKeepDolbyVision: Bool { dolbyVision?.profile == 7 && url.pathExtension.lowercased() == "mkv" }

    /// Not a problem, but good to know before converting
    public var videoNote: String? {
        guard let dolbyVision, videoProblem == nil else { return nil }
        return "Will be saved as \(dolbyVision.normalPicture), without Dolby Vision."
    }

    /// Apple's flag for the resolution: 0 = SD, 1 = 720p, 2 = 1080p, 3 = 4K.
    var resolutionFlag: Int { Self.resolutionFlag(width, height) }
    static func resolutionFlag(_ width: Int, _ height: Int) -> Int {
        if width >= 3000 || height >= 2000 { return 3 }
        if width >= 1800 || height >= 1000 { return 2 }
        return width >= 1200 || height >= 700 ? 1 : 0
    }

    // MARK: Automatic choice

    /// The best English track (not commentary), else the best of any English, else the default track, else the first.
    public var preferredAudio: Int {
        let english = audio.filter(\.isEnglish)
        let main = english.filter { !$0.isCommentary }, best = (main.isEmpty ? english : main).max { ($0.rank, $1.id) < ($1.rank, $0.id) }
        return (best ?? audio.first(where: \.isDefault) ?? audio[0]).id
    }
    /// The best tracks in these languages, without commentary
    public func tracks(in languages: Set<String>, besides main: Int) -> Set<Int> {
        let names = Set(languages.map(Self.languageName))
        let found = Dictionary(grouping: audio.filter { $0.id != main && !$0.isCommentary && names.contains($0.languageName) }, by: \.languageName)
        return Set(found.values.compactMap { $0.max { ($0.rank, $1.id) < ($1.rank, $0.id) }?.id })
    }

    /// The best tracks in the languages of these tracks of another file, for the same choice in every episode
    public func tracks(like extra: [AudioTrack], besides main: Int) -> Set<Int> {
        var found: Set<Int> = []
        for wanted in extra {
            // By name, because German can be "deu" or "ger"
            let same = audio.filter { $0.id != main && !found.contains($0.id) && $0.languageName == wanted.languageName && $0.isCommentary == wanted.isCommentary }
            if let best = same.max(by: { ($0.rank, $1.id) < ($1.rank, $0.id) }) { found.insert(best.id) }
        }
        return found
    }
    public var preferredSubtitles: Set<Int> { Set(subtitles.filter { $0.isEnglish && $0.isConvertible }.map(\.id)) }

    public var summary: String {
        let size = width >= 3000 ? "4K" : height > 0 ? "\(width)×\(height)" : ""
        return [size, videoCodec == "vc1" ? "VC-1" : videoCodec.uppercased(), dolbyVision?.name ?? (isHDR ? "HDR" : ""), formatDuration(duration)].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

public func formatDuration(_ seconds: Double) -> String {
    let s = Int(max(0, seconds).rounded())
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}
