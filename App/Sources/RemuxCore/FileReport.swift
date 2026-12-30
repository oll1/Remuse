import Foundation

/// Everything worth knowing about a video file, for the Info view
public struct FileReport: Sendable {
    public struct Row: Sendable, Equatable {
        public let label: String, value: String
        /// The result of a check, shown next to the value
        var note: FrameCheck.Line?
        init(_ label: String, _ value: String) { self.label = label; self.value = value }
    }
    struct Track: Sendable {
        let language: String, format: String, channels: Int
        /// Signs of subtitles, commentary of audio
        let isSigns: Bool
        let codec: String, profile: String, bytes: Int64?
        let isDefault: Bool
        /// Seconds. The end is nil when the file doesn't say.
        let start: Double, end: Double?
        var rows: [Row]
    }

    public let url: URL
    public let duration: Double
    let general: [Row], video: [Row], tags: [Row], chapters: [Row]
    /// Something that can be copied to an MKV
    public var hasDetails: Bool { !tags.isEmpty || general.contains { ["Title", "Cover picture"].contains($0.label) } }
    let audio: [Track], subtitles: [Track]
    let dolby: Dolby?
    let width: Int, height: Int
    let picture: Picture
    /// Read after the rest, because it takes a moment
    public var details: Details?
    /// Things that Remuse can repair in an MP4, read after the rest
    public var repairs: [String] = []
    /// Only on request, because all of the file is read
    public var measured: Measured?
    /// The ID that an MKV has by itself. Shown as its "Unique ID" as long as it has no checksums.
    let matroskaID: String?
    /// Checksums that Remuse stored when converting
    public let contentHash: ContentHash?
    /// Also those that can't be read
    public var hasChecksums: Bool { general.contains { $0.label == "Checksums" } }
    /// It has no unique ID, but can get one. Not when its checksums are damaged, because a new ID would hide that.
    public var canGetID: Bool { !isEarlier && !general.contains { $0.label == Self.idLabel } && (Metadata.isSupported(url) || MKVTags.isSupported(url)) && (!hasChecksums || contentHash?.isBroken == false) }
    /// Those of the file as it is now. Only on request, because all of the file is read.
    public var currentHash: ContentHash?

    /// What the file said before an update. Picture and sound are those of the present file.
    public private(set) var isEarlier = false
    /// The file still contains such an earlier version
    public private(set) var hasEarlier = false
    public var name: String { url.lastPathComponent + (isEarlier ? " (earlier version)" : "") }

    /// What the score and the advice about Apple devices need
    struct Picture: Sendable {
        let codec: String, tag: String, depth: Int, hdr: String, transfer: String, primaries: String, start: Double, frameRate: Double
        /// All of the video track, and all of the file
        let bytes: Int64?, fileBytes: Int64?
        let isMP4: Bool, isMKV: Bool
        /// MakeMKV copies the video of a disc
        let isFromMakeMKV: Bool
        /// The program that compressed the video, such as "x265, CRF 18". Nil when it left no mark.
        let encoder: String?
    }

    struct Dolby: Sendable { let profile: Int, compatibility: Int, level: Int, hasPicture: Bool, hasSecondLayer: Bool, hasData: Bool, isHEVC: Bool }
    /// The tools only know Dolby Vision in HEVC. AV1 has it as well.
    public var canReadDolby: Bool { dolby?.isHEVC == true && dolby?.hasData == true && duration > 0 }

    // MARK: Reading

    public static func read(_ url: URL) async throws -> FileReport {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw RemuxError("The file does not exist or may not be read: \(url.path)") }
        async let earlier = Task.detached { MP4Index.earlier(in: url) != nil }.value
        var report = try await read(url, as: url.path, kinds: Metadata.isSupported(url) ? try? ContentHash.kinds(of: url) : nil)
        report.hasEarlier = await earlier
        return report
    }

    /// Erases what the file said before updates. Picture, sound and the present details are not touched.
    public static func removeEarlier(_ url: URL) async throws {
        try await Task.detached {
            guard MP4Index.earlier(in: url) != nil else { throw RemuxError("There is no earlier version in this file any more.") }
            try MP4Index.removeEarlier(in: url)
            guard MP4Index.earlier(in: url) == nil else { throw RemuxError("The earlier version could not be removed.") }
        }.value
    }

    /// The same from an index that an update has switched off
    public static func readEarlier(_ url: URL) async throws -> FileReport {
        guard let old = await Task.detached(operation: { MP4Index.earlier(in: url) }).value else { throw RemuxError("There is no earlier version in this file any more.") }
        var report = try await old.view(of: url) { try await read(url, as: $0, kinds: try? ContentHash.kinds(in: old.index)) }
        report.isEarlier = true
        return report
    }

    /// `input`: what ffmpeg reads
    private static func read(_ url: URL, as input: String, kinds: [String]?) async throws -> FileReport {
        let tool = try Tools.locate("ffprobe")
        async let all = ProcessRunner.output(tool, ["-v", "error", "-show_streams", "-show_format", "-show_chapters", "-of", "json", input])
        // Brightness and HDR10+ are stored in the picture
        async let first = try? ProcessRunner.output(tool, ["-v", "error", "-select_streams", "v:0", "-read_intervals", "%+#1", "-show_frames", "-of", "json", input])
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
        async let start = try? beginning(of: input)
        return try await parse(Data(all.utf8), frame: Data((first ?? "").utf8), start: start ?? Data(), bytes: bytes, url: url, kinds: kinds ?? [], matroskaID: MKVTags.uniqueID(url))
    }

    /// The first frame as it is stored, where encoders leave their name
    private static func beginning(of input: String) async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let ffmpeg = try Tools.locate("ffmpeg")
        // In some files the mark is in the header, which this filter puts in front of the frame
        for filter in ["hevc_mp4toannexb", "h264_mp4toannexb"] {
            let arguments = ["-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", input, "-map", "0:v:0", "-c", "copy", "-frames:v", "1", "-bsf:v", filter, "-f", "data", file.path]
            if (try? await ProcessRunner.output(ffmpeg, arguments)) != nil { return try Data(contentsOf: file) }
        }
        return Data()
    }

    /// x264 and x265 write their name and settings into the video. Other programs only leave a tag in the file.
    static func encoder(in start: Data, tag: String, program: String) -> String? {
        let text = String(data: start, encoding: .isoLatin1) ?? ""
        for (name, mark) in [("x265", "x265 (build"), ("x264", "x264 - core")] {
            guard let at = text.range(of: mark) else { continue }
            let settings = text[at.lowerBound...].prefix(6000)
            func value(_ key: String) -> Double? {
                settings.range(of: "\\b\(key)=[0-9.]+", options: .regularExpression).flatMap { Double(settings[$0].dropFirst(key.count + 1)) }
            }
            if let crf = value("crf") { return "\(name), CRF \(crf.formatted(.number.precision(.fractionLength(0...1)).locale(locale)))" }
            return value("bitrate").map { "\(name), \(rate($0 * 1000))" } ?? name
        }
        // "Lavc63.24.100 hevc_videotoolbox"
        if tag.hasPrefix("Lavc"), let name = tag.split(separator: " ").last, !name.hasPrefix("Lavc") { return name.hasPrefix("lib") ? String(name.dropFirst(3)) : String(name) }
        return program.hasPrefix("HandBrake") ? "HandBrake" : nil
    }

    private struct Probe: Decodable {
        struct Stream: Decodable {
            var codec_type: String?, codec_name: String?, codec_tag_string: String?, profile: String?, pix_fmt: String?, bit_rate: String?, start_time: String?, duration: String?, avg_frame_rate: String?, r_frame_rate: String?
            var color_transfer: String?, color_primaries: String?, color_range: String?, field_order: String?, sample_rate: String?, bits_per_raw_sample: String?, nb_frames: String?, channel_layout: String?
            var width: Int?, height: Int?, level: Int?, channels: Int?, bits_per_sample: Int?
            var tags: [String: String]?, disposition: [String: Int]?, side_data_list: [SideData]?
        }
        struct SideData: Decodable {
            var side_data_type: String?, dv_profile: Int?, dv_level: Int?, dv_bl_signal_compatibility_id: Int?, rpu_present_flag: Int?, el_present_flag: Int?, bl_present_flag: Int?
            var min_luminance: String?, max_luminance: String?, max_content: Int?, max_average: Int?
        }
        struct Format: Decodable { var format_name: String?, duration: String?, tags: [String: String]? }
        struct Chapter: Decodable { var start_time: String?, tags: [String: String]? }
        struct Frame: Decodable { var side_data_list: [SideData]? }
        var streams: [Stream]?, format: Format?, chapters: [Chapter]?, frames: [Frame]?
    }

    static func parse(_ data: Data, frame: Data = Data(), start: Data = Data(), bytes: Int64?, url: URL, kinds: [String] = [], matroskaID: String? = nil) throws -> FileReport {
        let probe = try JSONDecoder().decode(Probe.self, from: data), streams = probe.streams ?? []
        let isPicture = { (s: Probe.Stream) in s.disposition?["attached_pic"] == 1 }
        guard let v = streams.first(where: { $0.codec_type == "video" && !isPicture($0) }) else { throw RemuxError("No video track found.") }
        let length = Double(probe.format?.duration ?? "") ?? 0
        let inPicture = (try? JSONDecoder().decode(Probe.self, from: frame))?.frames?.first?.side_data_list ?? []
        let sideData = inPicture + (v.side_data_list ?? [])

        func lines(_ rows: [(String, String?)]) -> [Row] { rows.compactMap { label, value in value.flatMap { $0.isEmpty ? nil : Row(label, $0) } } }
        /// MakeMKV and mkvmerge write statistics, in some versions with a language after the name
        func statistic(_ s: Probe.Stream, _ name: String) -> String? {
            func tag(_ name: String) -> String? { s.tags?.first { $0.key == name || $0.key.hasPrefix(name + "-") }?.value }
            // Cutting a file can leave the numbers of the whole one. Subtitles end earlier than the video.
            let lengths = MediaInfo.lengths(s.tags)
            guard !lengths.isEmpty, lengths.allSatisfy({ s.codec_type == "subtitle" ? $0 <= length + 5 : abs($0 - length) < max(5, length * 0.02) }) else { return nil }
            return tag(name)
        }
        func size(_ s: Probe.Stream) -> Int64? {
            if let bytes = statistic(s, "NUMBER_OF_BYTES").flatMap({ Int64($0) }), bytes > 0 { return bytes }
            guard let rate = s.bit_rate.flatMap({ Double($0) }), rate > 0, length > 0 else { return nil }
            return Int64(rate / 8 * (s.duration.flatMap { Double($0) } ?? length))
        }
        func rate(_ bytes: Int64?) -> String? { bytes.flatMap { length > 0 ? Self.rate(Double($0) * 8 / length) : nil } }
        func startTime(_ s: Probe.Stream) -> Double { Double(s.start_time ?? "") ?? 0 }
        func end(_ s: Probe.Stream) -> Double? {
            // The tags of MKVs give the time of the end, the numbers of MP4s the length
            if let length = s.duration.flatMap({ Double($0) }) { return startTime(s) + length }
            return statistic(s, "DURATION") == nil ? nil : MediaInfo.lengths(s.tags).max().map { $0 + startTime(s) }
        }
        func language(_ s: Probe.Stream) -> String { MediaInfo.languageName(s.tags?["language"] ?? "") }
        func isOn(_ s: Probe.Stream, _ name: String) -> Bool { s.disposition?[name] == 1 }

        let tags = Dictionary((probe.format?.tags ?? [:]).map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        // Next to the tracks they belong to
        let hash = ContentHash(tags: tags), sounds = streams.count { $0.codec_type == "audio" }
        let audioHashes = hash.map { hash in
            hash.places(kinds.isEmpty ? [String](repeating: "", count: sounds) : Array(kinds.dropFirst()), hashes: nil).map { $0.map { hash.audio[$0] } }
        } ?? []
        let hashLabel = "Checksum (\(hash?.kind == .md5 ? "MD5" : "XXH3"))"
        let container = probe.format?.format_name ?? ""
        let general = lines([
            ("Container", container.contains("matroska") ? "Matroska (MKV)" : container.contains("mp4") ? "MP4" : container == "mpegts" ? "Blu-ray stream (M2TS)" : container),
            ("Size", bytes.map(Self.size)), ("Length", length > 0 ? formatDuration(length) : nil), ("Bit rate", rate(bytes)),
            ("Title", tags["title"]), ("Created at", tags["creation_time"].map(Self.localTime)), ("Created by", tags["encoder"]),
            ("Cover picture", streams.contains(where: isPicture) ? "Yes" : nil), ("Checksums", ContentHash.origin(tags)), (Self.idLabel, ContentHash.storedID(tags) ?? matroskaID), (Self.originLabel, ContentHash.sourceID(tags)),
        ])

        let codec = v.codec_name ?? "", width = v.width ?? 0, height = v.height ?? 0
        let level = v.level.flatMap { $0 > 0 ? String(format: "%.1f", Double($0) / (codec == "hevc" ? 30 : 10)) : nil }
        // The average is slightly off in short files
        let average = Self.fraction(v.avg_frame_rate) ?? 0, exact = Self.fraction(v.r_frame_rate) ?? 0
        let frames = abs(average - exact) < exact * 0.005 ? exact : average
        let dolby = sideData.first { $0.dv_profile != nil }.map {
            Dolby(
                profile: $0.dv_profile ?? 0, compatibility: $0.dv_bl_signal_compatibility_id ?? 0, level: $0.dv_level ?? 0, hasPicture: $0.bl_present_flag == 1, hasSecondLayer: $0.el_present_flag == 1,
                hasData: $0.rpu_present_flag == 1, isHEVC: codec == "hevc")
        }
        let isPlus = sideData.contains { $0.side_data_type?.contains("2094-40") == true }
        let hdr = dolby?.profile == 5 ? "None without Dolby Vision" : v.color_transfer == "smpte2084" ? (isPlus ? "HDR10+" : "HDR10") : v.color_transfer == "arib-std-b67" ? "HLG" : "SDR"
        let mastering = sideData.first { $0.max_luminance != nil }, light = sideData.first { $0.max_content != nil }
        let videoBytes = size(v)
        let video = lines([
            ("Format", [["hevc": "HEVC (H.265)", "h264": "H.264", "vc1": "VC-1", "av1": "AV1", "mpeg2video": "MPEG-2"][codec] ?? codec.uppercased(), v.profile ?? "", ["hevc", "h264"].contains(codec) ? level.map { "level \($0)" } ?? "" : ""].filter { !$0.isEmpty }.joined(separator: ", ")),
            ("Codec tag", v.codec_tag_string.flatMap { $0.hasPrefix("[") ? nil : $0 }),
            ("Resolution", width > 0 ? "\(width) × \(height)" : nil),
            ("Frame rate", frames > 0 ? String(format: "%.3f per second", frames) : nil),
            ("Interlaced", ["tt", "bb", "tb", "bt"].contains(v.field_order ?? "") ? "Yes" : nil),
            ("Frames", (v.nb_frames ?? statistic(v, "NUMBER_OF_FRAMES")).flatMap { Int($0) }.map(Self.number)),
            ("Colors", v.pix_fmt.map(Self.colors)), ("HDR", hdr),
            ("Color space", v.color_primaries.map { ["bt2020": "BT.2020", "bt709": "BT.709", "smpte432": "P3"][$0] ?? $0 }),
            ("Mastered on", mastering.flatMap { m in
                guard let low = Self.fraction(m.min_luminance), let high = Self.fraction(m.max_luminance) else { return nil }
                return "\(low.formatted(.number.precision(.fractionLength(0...4)).locale(Self.locale))) to \(Self.number(Int(high))) nits"
            }),
            ("Brightest pixel (MaxCLL)", light?.max_content.map { $0 > 0 ? "\(Self.number($0)) nits" : "Not given" }), ("Brightest frame (MaxFALL)", light?.max_average.map { $0 > 0 ? "\(Self.number($0)) nits" : "Not given" }),
            ("Bit rate", rate(videoBytes)), ("Size", videoBytes.map(Self.size)), (hashLabel, hash?.video),
        ])

        let audio = streams.filter { $0.codec_type == "audio" }.enumerated().map { i, s in
            let format = Self.audioFormat(s.codec_name ?? "", s.profile ?? ""), depth = s.bits_per_raw_sample.flatMap { Int($0) } ?? s.bits_per_sample ?? 0, bytes = size(s)
            return Track(
                language: language(s), format: format, channels: s.channels ?? 0, isSigns: isOn(s, "comment") || (s.tags?["title"] ?? "").localizedCaseInsensitiveContains("commentary"),
                codec: s.codec_name ?? "", profile: s.profile ?? "", bytes: bytes, isDefault: isOn(s, "default"), start: startTime(s), end: end(s),
                rows: lines([
                    ("Track", "\(i + 1)"), ("Name", s.tags?["title"] ?? s.tags?["name"]), ("Language", language(s)), ("Format", format), ("Channels", s.channels.map(AudioTrack.layoutName)),
                    ("Sample rate", s.sample_rate.flatMap { Double($0) }.map { "\(($0 / 1000).formatted(.number.precision(.fractionLength(0...1)).locale(Self.locale))) kHz" }), ("Bit depth", depth > 0 ? "\(depth) bit" : nil),
                    ("Bit rate", rate(bytes)), ("Size", bytes.map(Self.size)), ("Default", isOn(s, "default") ? "Yes" : "No"), ("Commentary", isOn(s, "comment") ? "Yes" : nil),
                    (hashLabel, audioHashes.indices.contains(i) ? audioHashes[i] : nil),
                ]))
        }
        let words = streams.filter { $0.codec_type == "subtitle" }
        let sizes = words.map { Int(statistic($0, "NUMBER_OF_BYTES") ?? "") ?? 0 }
        let subtitles = words.enumerated().map { i, s in
            let title = s.tags?["title"] ?? s.tags?["name"] ?? "", codec = s.codec_name ?? "", made = s.tags?["encoder"] ?? "", program = made.hasPrefix("Remuse") ? made : ""
            let largest = words.indices.filter { words[$0].codec_name == s.codec_name && language(words[$0]) == language(s) }.map { sizes[$0] }.max() ?? 0
            // The same rule as for converting, see `MediaInfo`
            let isSigns = isOn(s, "forced") || ["sign", "song", "forced"].contains { title.localizedCaseInsensitiveContains($0) } || (sizes[i] > 0 && sizes[i] * 3 < largest)
            return Track(
                language: language(s), format: codec, channels: 0, isSigns: isSigns, codec: codec, profile: "", bytes: size(s), isDefault: isOn(s, "default"), start: startTime(s), end: end(s),
                rows: lines([
                    ("Track", "\(i + 1)"), ("Name", title), ("Language", language(s)), ("Kind", isSigns ? "Signs & Songs" : "Full"),
                    ("Format", ["hdmv_pgs_subtitle": "Pictures (PGS)", "dvd_subtitle": "Pictures (DVD)", "subrip": "Text (SRT)", "mov_text": "Text (MP4)", "ass": "Text (ASS)"][codec] ?? codec),
                    ("Size", size(s).map(Self.size)), ("Default", isOn(s, "default") ? "Yes" : "No"), ("Forced", isOn(s, "forced") ? "Yes" : "No"),
                    // Only when it was made from pictures. Otherwise the date is that of the file.
                    ("Created at", program.isEmpty ? nil : s.tags?["creation_time"].map(Self.localTime)), ("Created by", program),
                ]))
        }
        let chapters = (probe.chapters ?? []).enumerated().map { i, c in
            Row("Chapter \(i + 1)", formatDuration(Double(c.start_time ?? "") ?? 0) + (c.tags?["title"].map { " · \($0)" } ?? ""))
        }
        let program = tags["encoder"] ?? "", pixels = v.pix_fmt ?? ""
        let picture = Picture(
            codec: codec, tag: v.codec_tag_string ?? "", depth: Self.depth(pixels), hdr: hdr, transfer: v.color_transfer ?? "", primaries: v.color_primaries ?? "", start: startTime(v), frameRate: frames, bytes: videoBytes, fileBytes: bytes, isMP4: container.contains("mp4"), isMKV: container.contains("matroska"),
            isFromMakeMKV: program.contains("makemkv"), encoder: encoder(in: start, tag: v.tags?.first { $0.key.lowercased() == "encoder" }?.value ?? "", program: program))
        return FileReport(
            url: url, duration: length, general: general, video: video, tags: Self.details(container.contains("matroska") ? MKVDetails.translated(tags, flag: MediaInfo.resolutionFlag(width, height)) : tags), chapters: chapters, audio: audio, subtitles: subtitles, dolby: dolby, width: width, height: height, picture: picture,
            matroskaID: matroskaID, contentHash: hash)
    }

    public static let detailsTitle = "Details", generalTitle = "General"
    private static func details(_ tags: [String: String]) -> [Row] {
        var tags = tags
        if let id = tags.removeValue(forKey: JobSettings.tmdbTag) { tags["tmdb_id"] = id }  // from an MKV
        for key in ["title", "encoder", "creation_time", "major_brand", "minor_version", "compatible_brands"] + ContentHash.tags.map({ $0.lowercased() }) { tags[key] = nil }
        if tags["synopsis"] == tags["description"] { tags["synopsis"] = nil }
        let names = [
            ("media_type", "Type"), ("show", "Series"), ("season_number", "Season"), ("episode_sort", "Episode"), ("episode_id", "Episode ID"), ("date", "Date"), ("genre", "Genre"), ("network", "Network"), ("itunextc", "Rating"),
            ("hd_video", "HD/4K flag"), ("description", "Description"), ("synopsis", "Long description"), ("comment", "Comment"), ("tmdb_id", tmdbLabel),
        ]
        let values = ["media_type": ["9": "Movie", "10": "TV show"], "hd_video": ["0": "SD", "1": "720p", "2": "1080p", "3": "4K"]]
        let known = names.compactMap { key, name in tags.removeValue(forKey: key).map { Row(name, key == "itunextc" ? rating($0) : values[key]?[$0] ?? $0) } }
        return (known + tags.sorted { $0.key < $1.key }.flatMap { appleList($0.key, $0.value) ?? [Row($0.key, $0.value)] }).filter { !$0.value.isEmpty }
    }
    public static let tmdbLabel = "TMDB ID"
    /// Details can be added to these files
    public var canReload: Bool { !isEarlier && DetailsReload.isSupported(url) }
    /// Apple's tag "iTunEXTC", such as "us-tv|TV-MA|600|Violence": system, rating, a number to sort by, and reasons.
    /// Any other text stays as it is.
    static func rating(_ text: String) -> String {
        let parts = text.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count >= 3, !parts[0].isEmpty, !parts[1].isEmpty else { return text }
        let system = parts[0].lowercased().split(separator: "-").map(String.init)
        let name = system == ["mpaa"] ? "US movies"
            : system.count == 2 && ["tv", "movie"].contains(system[1]) ? system[0].uppercased() + (system[1] == "tv" ? " TV" : " movies") : parts[0]
        return "\(parts[1]) (\(name))" + (parts.count > 3 && !parts[3].isEmpty ? ": \(parts[3])" : "")
    }
    /// Between the name of a tag and the name of an entry in it
    static let sublist = " › "
    /// Apple's tag "iTunMOVI" is a list in XML, with the cast, the studio and so on. Nil for other tags and when it can't be read.
    static func appleList(_ tag: String, _ text: String) -> [Row]? {
        guard tag.lowercased() == "itunmovi", let list = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [String: Any], !list.isEmpty else { return nil }
        func plain(_ value: Any) -> String {
            switch value {
            case let all as [Any]: all.map(plain).filter { !$0.isEmpty }.joined(separator: ", ")
            // People are stored as a list with only a name
            case let entry as [String: Any]: entry.count == 1 && entry["name"] != nil ? plain(entry["name"]!) : entry.sorted { $0.key < $1.key }.map { "\($0.key): \(plain($0.value))" }.joined(separator: ", ")
            case let data as Data: size(Int64(data.count))
            default: "\(value)".trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let order = ["studio", "directors", "codirectors", "screenwriters", "producers", "cast"]
        func place(_ key: String) -> Int { order.firstIndex(of: key) ?? order.count }
        return list.sorted { (place($0.key), $0.key) < (place($1.key), $1.key) }.map { key, value in
            // ffprobe's name for it is read in lower case
            Row("iTunMOVI" + sublist + (key == "codirectors" ? "Co-directors" : key.prefix(1).uppercased() + key.dropFirst()), plain(value))
        }
    }

    // MARK: Words

    /// Always like the rest of the app, which is in English
    static let locale = Locale(identifier: "en_US")
    /// "2026-03-27T15:21:44.000000Z" in the time zone of this Mac
    static func localTime(_ text: String) -> String {
        guard let date = try? Date(String(text.prefix(19)) + "Z", strategy: .iso8601) else { return text }
        return date.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian)))
    }
    static func number(_ n: Int) -> String { n.formatted(.number.locale(locale)) }
    static func size(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.2f GB", Double(bytes) / 1e9) : bytes >= 1_000_000 ? String(format: "%.1f MB", Double(bytes) / 1e6) : bytes >= 1000 ? "\(bytes / 1000) KB" : "\(bytes) bytes"
    }
    static func rate(_ bits: Double) -> String { bits >= 1e6 ? String(format: "%.1f Mbit/s", bits / 1e6) : "\(Int((bits / 1000).rounded())) kbit/s" }
    private static func fraction(_ text: String?) -> Double? {
        let parts = (text ?? "").split(separator: "/").compactMap { Double($0) }
        return parts.count == 2 && parts[1] > 0 ? parts[0] / parts[1] : nil
    }
    private static func colors(_ format: String) -> String {
        "\(depth(format)) bit, " + (format.contains("444") ? "4:4:4" : format.contains("422") ? "4:2:2" : "4:2:0")
    }
    private static func depth(_ format: String) -> Int { format.contains("p10") ? 10 : format.contains("p12") ? 12 : 8 }
    static func audioFormat(_ codec: String, _ profile: String) -> String {
        let name = ["truehd": "Dolby TrueHD", "eac3": "Dolby Digital Plus (E-AC-3)", "ac3": "Dolby Digital (AC-3)", "alac": "ALAC (lossless)", "flac": "FLAC (lossless)", "aac": "AAC", "opus": "Opus", "mp3": "MP3"][codec]
            ?? (codec == "dts" ? (profile.isEmpty ? "DTS" : profile.replacingOccurrences(of: " + DTS:X", with: " with DTS:X")) : codec.hasPrefix("pcm_") ? "PCM (lossless)" : codec.uppercased())
        return name + (profile.contains("Atmos") ? " with Atmos" : "")
    }

    // MARK: Dolby Vision

    public struct Details: Sendable, Equatable {
        var layer: DolbyLayer?, version: String?
        /// Top, bottom, left and right. Empty when the samples differ.
        var bars: [Int]?

        /// How many samples were read
        let count: Int

        init(_ samples: [String]) {
            count = samples.count
            let layers = samples.map(DolbyLayer.parse)
            layer = layers.contains(.fel) ? .fel : layers.contains(.mel) ? .mel : nil
            func values(_ name: String) -> [String] {
                samples.compactMap { $0.split(whereSeparator: \.isNewline).first { $0.contains(name) }.map { $0.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? "" } }
            }
            version = values("DM version").first.flatMap { text in text.range(of: #"CM v[\d.]+"#, options: .regularExpression).map { String(text[$0].dropFirst(3)) } }
            let found = Set(values("L5 offsets"))
            if let one = found.first {
                let numbers = one.split(separator: ",").compactMap { $0.split(separator: "=").last.flatMap { Int($0) } }
                bars = found.count == 1 && numbers.count == 4 ? numbers : []
            }
        }
    }

    /// Looks at one second in five places
    public func readDetails() async throws -> Details {
        // Not with a task group, see `StillModel.show`
        @Sendable func sample(_ n: Int) async throws -> String { try await DolbyVisionMP4.summary(of: url, at: duration * DolbyVisionMP4.places[n]) }
        async let a = sample(0), b = sample(1), c = sample(2), d = sample(3), e = sample(4)
        return try await Details([a, b, c, d, e])
    }

    public struct Measured: Sendable, Equatable {
        /// Bytes
        public internal(set) var all: Int64 = 0, second: Int64 = 0, data: Int64 = 0, picture: Int64 = 0
        /// Bits in the biggest second
        var peak: Int64 = 0
    }

    /// Counts how much of the video belongs to each layer. All of it is read: 20 GB took 18 seconds from the internal disk.
    public func measure(_ progress: @escaping @Sendable (Double) -> Void) async throws -> Measured {
        // The same video four times: everything, the second layer (type 63), and the Dolby data (type 62) with the filler that Remuse writes next to it (type 38), and the rest. framecrc lists the size of each frame.
        let one = ["-map", "0:v:0"], count = Counter(length: duration, progress)
        try await ProcessRunner.run(
            Tools.locate("ffmpeg"),
            ["-nostdin", "-hide_banner", "-loglevel", "error", "-i", url.path] + one + one + one + one + ["-c", "copy", "-bsf:v:1", "filter_units=pass_types=63", "-bsf:v:2", "filter_units=pass_types=62|38", "-bsf:v:3", "filter_units=remove_types=62|63|38", "-f", "framecrc", "-"]
        ) { count.add($0) }
        guard count.result.all > 0 else { throw RemuxError("The video could not be read.") }
        return count.result
    }

    /// Only used by the one thread that reads the output
    final class Counter: @unchecked Sendable {
        private var found = Measured(), seconds: [Int: Int64] = [:], unit = 0.0, percent = -1
        private let length: Double, progress: @Sendable (Double) -> Void
        init(length: Double, _ progress: @escaping @Sendable (Double) -> Void) { self.length = length; self.progress = progress }

        var result: Measured {
            var r = found
            r.peak = (seconds.values.max() ?? 0) * 8
            return r
        }
        /// "0,  1001,  2002,  42,  123456, 0x…" is stream, time in the file, time shown, length and size
        func add(_ line: String) {
            if line.hasPrefix("#tb 0:") { unit = FileReport.fraction(line.dropFirst(6).trimmingCharacters(in: .whitespaces)) ?? 0 }
            let parts = line.split(separator: ",", maxSplits: 5).map { $0.trimmingCharacters(in: .whitespaces) }
            guard !line.hasPrefix("#"), parts.count >= 5, let size = Int64(parts[4]) else { return }
            switch parts[0] {
            case "1": found.second += size
            case "2": found.data += size
            case "3": found.picture += size
            default:
                found.all += size
                let time = (Double(parts[1]) ?? 0) * unit
                seconds[Int(time.rounded(.down)), default: 0] += size
                let now = length > 0 ? min(100, max(0, Int(time / length * 100))) : 0
                if now > percent { percent = now; progress(Double(now) / 100) }
            }
        }
    }

    private var dolbyRows: [Row] {
        guard let dolby else { return [] }
        let fits = [1: "HDR10", 2: "SDR", 4: "HLG", 6: "HDR10"][dolby.compatibility]
        let kind = dolby.profile == 7 ? "7 (disc)" : dolby.profile == 5 ? "5 (streaming)" : "\(dolby.profile).\(dolby.compatibility)" + (fits.map { " (on top of \($0))" } ?? "")
        let parts = [dolby.hasPicture ? "Picture" : "", dolby.hasSecondLayer ? "second layer" : "", dolby.hasData ? "Dolby data" : ""].filter { !$0.isEmpty }
        var rows = [Row("Profile", kind), Row("Level", "\(dolby.level)"), Row("Contains", parts.joined(separator: " + "))]
        if !dolby.hasSecondLayer { rows.append(Row("Second layer", "None")) }
        else if let layer = details?.layer { rows.append(Row("Second layer", layer == .mel ? "MEL (no picture detail)" : "FEL (can have extra picture detail)")) }
        if let measured {
            if dolby.hasSecondLayer || measured.second > 0 { rows.append(Row("Size of the second layer", Self.size(measured.second))) }
            rows += [Row("Size of the Dolby data", Self.size(measured.data)), Row("Size of the picture", Self.size(measured.picture)), Row("Highest bit rate", Self.rate(Double(measured.peak)) + " in one second")]
        }
        if let version = details?.version { rows.append(Row("Metadata version", version)) }
        if let bars = details?.bars {
            let w = width - (bars.count == 4 ? bars[2] + bars[3] : 0), h = height - (bars.count == 4 ? bars[0] + bars[1] : 0)
            rows.append(Row("Without black bars", bars.isEmpty ? "Changes during the video" : h > 0 ? "\(w) × \(h) (\(String(format: "%.2f", Double(w) / Double(h))):1)" : "Unknown"))
        }
        return rows
    }

    /// With the result of the check next to the checksum, once there is one
    private func checkedVideo(_ isDisc: Bool) -> [Row] {
        videoRows(isDisc).map { row in
            guard let contentHash, let currentHash, row.label.hasPrefix(Self.checksum) else { return row }
            var row = row
            row.note = contentHash.note(contentHash.video == currentHash.video)
            return row
        }
    }
    /// Only after the check it is sure which checksum belongs to which track
    private var checkedAudio: [Track] {
        guard let contentHash, let currentHash, currentHash.audio.count == audio.count else { return audio }
        return zip(audio, contentHash.results(currentHash)).map { track, result in
            var track = track
            track.rows.removeAll { $0.label.hasPrefix(Self.checksum) }
            if let result {
                var row = Row(Self.checksum + "\(contentHash.kind == .md5 ? "MD5" : "XXH3"))", result.hash)
                row.note = result.note
                track.rows.append(row)
            }
            return track
        }
    }
    private static let checksum = "Checksum ("
    static let originLabel = "Source Unique ID"
    public static let idLabel = "Unique ID"
    public static let dolbyTitle = "Dolby Vision"
    /// Says when the file next to it is the one that this one was made from
    private func general(next other: FileReport?, _ side: String) -> [Row] {
        general.map { row in
            // Not the ID that every MKV has, which says nothing about the content
            if row.label == Self.idLabel, row.value.count == 64, let contentHash, let currentHash {
                var row = row
                row.note = contentHash.idNote(row.value, currentHash)
                return row
            }
            // The other file may only have the ID of the other kind, which says nothing
            guard row.label == Self.originLabel, !isEarlier, other?.isEarlier != true, let ids = other?.ids.filter({ $0.count == row.value.count }), !ids.isEmpty else { return row }
            var row = row
            let isOrigin = ids.contains(row.value)
            row.note = .init(text: isOrigin ? "Made from the file on the \(side)" : "Not made from the file on the \(side)", isSame: isOrigin)
            return row
        }
    }

    // MARK: Side by side

    public struct Line: Sendable, Equatable, Identifiable {
        public let label: String, left: String?, right: String?
        public let isDifferent: Bool
        /// Results of a check
        public var leftNote: FrameCheck.Line?, rightNote: FrameCheck.Line?
        public var id: String { label }
        /// For an entry of a list inside a tag: the name of the tag
        public var parent: String? { label.range(of: sublist).map { String(label[..<$0.lowerBound]) } }
        public var name: String { label.range(of: sublist).map { String(label[$0.upperBound...]) } ?? label }
    }
    public struct Section: Sendable, Equatable, Identifiable {
        public let title: String, lines: [Line]
        /// A track that only one of two files has. It counts as one difference.
        var isMissing = false
        /// Without the lines that are the same. What a missing track is stays visible.
        public var onlyDifferences: Section? {
            let found = isMissing ? lines : lines.filter(\.isDifferent)
            return found.isEmpty ? nil : Section(title: title, lines: found, isMissing: isMissing)
        }
        public var id: String { title }
    }

    /// One file, or two next to each other. Tracks are matched by what they contain, because their order can differ.
    /// The score is left out while something is still being read, because it would change.
    public static func sections(_ left: FileReport?, _ right: FileReport?, withScore: Bool = true) -> [Section] {
        let isPair = left != nil && right != nil, isSameFile = left?.isEarlier == true || right?.isEarlier == true
        func section(_ title: String, _ a: [Row]?, _ b: [Row]?, isMissing: Bool = false, always: String? = nil, isKept: Bool = false) -> Section? {
            let a = a ?? [], b = b ?? []
            guard !a.isEmpty || !b.isEmpty || isKept else { return nil }
            func row(_ rows: [Row], _ label: String) -> Row? { rows.first { $0.label == label } }
            // Rows that only one file has stay where they belong
            var labels = a.map(\.label), place = 0
            for row in b {
                if let at = labels.firstIndex(of: row.label) { place = at + 1 } else { labels.insert(row.label, at: place); place += 1 }
            }
            if let always, !labels.contains(always) { labels.insert(always, at: labels.firstIndex(of: originLabel) ?? labels.count) }
            return Section(title: title, lines: labels.map { label in
                let first = row(a, label), second = row(b, label), l = first?.value, r = second?.value
                // A file without checksums says nothing about its content. The ID that an MKV has by itself is another kind, with another length.
                // In versions of the same file, it was added or removed.
                let isUnknown = !isSameFile && (label.hasPrefix("Checksum") || label == "Unique ID" || label == Self.originLabel) && (l == nil || r == nil || (label.hasSuffix("Unique ID") && l?.count != r?.count))
                return Line(label: label, left: l, right: r, isDifferent: isPair && l != r && !isUnknown && (!isMissing || label == "Track"), leftNote: first?.note, rightNote: second?.note)
            }, isMissing: isMissing)
        }
        func tracks(_ title: String, _ a: [Track], _ b: [Track], _ rules: [(Track, Track) -> Bool]) -> [Section] {
            let pairs = match(a, b, rules)
            let missing = [Row("Track", "Not in this file")]
            return pairs.enumerated().compactMap { n, pair in
                section(pairs.count == 1 ? title : "\(title) \(n + 1)", pair.0?.rows ?? (left == nil ? nil : missing), pair.1?.rows ?? (right == nil ? nil : missing), isMissing: isPair && (pair.0 == nil || pair.1 == nil))
            }
        }
        let isDisc = isDiscVideo(left, right)
        var all = [
            withScore ? section("Quality", left?.scoreRows(isDisc), right?.scoreRows(isDisc)) : nil, section(generalTitle, left?.general(next: right, "right"), right?.general(next: left, "left"), always: idLabel),
            // Also without details, because they can be added there
            section(detailsTitle, left?.tags, right?.tags, isKept: left?.canReload == true || right?.canReload == true),
            section("Video", left?.checkedVideo(isDisc), right?.checkedVideo(isDisc)), section(dolbyTitle, left?.dolbyRows, right?.dolbyRows),
        ].compactMap { $0 }
        all += tracks("Audio", left?.checkedAudio ?? [], right?.checkedAudio ?? [], [
            { $0.language == $1.language && $0.format == $1.format && $0.channels == $1.channels && $0.isSigns == $1.isSigns }, { $0.language == $1.language && $0.isSigns == $1.isSigns },
        ])
        // Full subtitles next to signs would look like a change of the text
        all += tracks("Subtitles", left?.subtitles ?? [], right?.subtitles ?? [], [
            { $0.language == $1.language && $0.isSigns == $1.isSigns && $0.format == $1.format }, { $0.language == $1.language && $0.isSigns == $1.isSigns },
        ])
        return all + [section("Chapters", left?.chapters, right?.chapters)].compactMap { $0 }
    }

    /// The first rule is the strictest one
    private static func match(_ a: [Track], _ b: [Track], _ rules: [(Track, Track) -> Bool]) -> [(Track?, Track?)] {
        var partner: [Int: Int] = [:], free = Array(b.indices)
        for rule in rules {
            for i in a.indices where partner[i] == nil {
                if let at = free.firstIndex(where: { rule(a[i], b[$0]) }) { partner[i] = free.remove(at: at) }
            }
        }
        return a.indices.map { (a[$0], partner[$0].map { b[$0] }) } + free.map { (nil, b[$0]) }
    }
}
