import Foundation

/// Points for what a file contains: 60 for the picture, 30 for the sound, 10 for extras.
/// This says nothing about how good a film looks: a poor disc gets many points as well.
extension FileReport {
    struct Item: Equatable {
        /// `isAbsent`: the text says that something is not there
        let text: String, points: Double, isAbsent: Bool
        init(_ text: String, _ points: Double, isAbsent: Bool = false) { self.text = text; self.points = points; self.isAbsent = isAbsent }
    }
    struct Score {
        let picture: [Item], sound: [Item], extras: [Item]
        static func points(_ items: [Item]) -> Int { Int(items.reduce(0) { $0 + $1.points }.rounded()) }
        var total: Int { Self.points(picture) + Self.points(sound) + Self.points(extras) }
    }

    // MARK: Points

    func score(_ isDisc: Bool) -> Score {
        let size = max(Double(width) / 3840, Double(height) / 2160)
        let resolution = size > 0.8 ? Item("4K", 20) : size > 0.45 ? Item("1080p", 12) : size > 0.32 ? Item("720p", 6) : Item("SD", 2)
        var range = ["HDR10+": Item("HDR10+", 9), "HDR10": Item("HDR10", 8), "HLG": Item("HLG", 7)][picture.hdr] ?? Item("SDR", 0)
        if let dolby, dolby.hasData { range = dolby.hasSecondLayer && details?.layer == .fel ? Item("Dolby Vision with the FEL layer", 12) : Item("Dolby Vision", 10) }
        let isCompressed = picture.encoder != nil && !isDisc
        var items = [resolution, range, isCompressed ? Item("re-encoded video", 3) : Item("no sign of re-encoding", 10)]
        if let bits = bitsPerPixel {
            // Newer formats need fewer bits for the same picture. More than 0.2 in HEVC, about 40 Mbit/s in 4K, hardly helps.
            let worths: [String: Double] = ["hevc": 1, "av1": 1.2, "h264": 0.6, "vc1": 0.5, "mpeg2video": 0.3]
            let worth = worths[picture.codec] ?? 0.5
            items.append(Item("\(Self.bits(bits)) bits per pixel", 18 * min(1, (bits * worth / 0.2).squareRoot())))
        } else { items.append(Item("unknown bit rate", 9)) }

        let sound = bestAudio.map { [Item("\($0.format) \(AudioTrack.layoutName($0.channels))", Self.points($0))] } ?? [Item("no sound", 0, isAbsent: true)]
        let full = subtitles.filter { !$0.isSigns }, isEnglish = full.contains { $0.language == "English" }
        let extras = [
            isEnglish ? Item("full English subtitles", 6) : full.isEmpty ? Item("no full subtitles", 0, isAbsent: true) : Item("full subtitles, but not in English", 3),
            chapters.count > 1 ? Item("chapters", 4) : Item("no chapters", 0, isAbsent: true),
        ]
        return Score(picture: items, sound: sound, extras: extras)
    }

    private var mainAudio: [Track] {
        let main = audio.filter { !$0.isSigns }, english = main.filter { $0.language == "English" }
        return english.isEmpty ? main : english
    }
    private var bestAudio: Track? { mainAudio.max { Self.points($0) < Self.points($1) } }

    private static func isLossless(_ track: Track) -> Bool { ["truehd", "mlp", "flac", "alac"].contains(track.codec) || track.codec.hasPrefix("pcm_") || track.profile.contains("HD MA") }
    static func points(_ track: Track) -> Double {
        let format: Double = isLossless(track) ? 15 : ["eac3": 10, "dts": 10, "ac3": 8, "aac": 7, "opus": 7][track.codec] ?? 5
        let channels: Double = [1: 2, 2: 4, 6: 8, 7: 9][track.channels] ?? (track.channels > 7 ? 10 : 5)
        return format + channels + (track.profile.contains("Atmos") || track.profile.contains("DTS:X") ? 5 : 0)
    }

    // MARK: Bit rate

    /// The picture alone once it was measured. Without statistics in the file, everything that is not sound counts as video.
    private var pictureBytes: Int64? {
        if let measured { return measured.picture }
        if let bytes = picture.bytes { return bytes }
        let sound = audio.compactMap(\.bytes)
        guard let all = picture.fileBytes, sound.count == audio.count else { return nil }
        return max(0, all - sound.reduce(0, +))
    }
    var bitsPerPixel: Double? {
        let pixels = Double(width * height) * picture.frameRate * duration
        return pixels > 0 ? pictureBytes.map { Double($0) * 8 / pixels } : nil
    }
    private static func bits(_ value: Double) -> String { String(format: "%.2f", value) }

    // MARK: Re-encoded

    /// Some discs are made with x264 or x265. When MakeMKV copied one of the files, the same mark in the other one doesn't mean that it was compressed again.
    static func isDiscVideo(_ left: FileReport?, _ right: FileReport?) -> Bool {
        let files = [left, right].compactMap { $0 }
        return files.contains { $0.picture.isFromMakeMKV } && Set(files.map { $0.picture.encoder ?? "" }).count == 1
    }
    func videoRows(_ isDisc: Bool) -> [Row] {
        var rows = video
        if let bits = bitsPerPixel {
            let isWithLayer = measured == nil && dolby?.hasSecondLayer == true
            rows.insert(Row("Bits per pixel", Self.bits(bits) + (isWithLayer ? " (with the second layer)" : "")), at: rows.firstIndex { $0.label == "Size" } ?? rows.count)
        }
        rows.append(Row("Re-encoded", picture.encoder.map { isDisc ? "No, the disc itself was made with \($0)" : "Probably, with \($0)" } ?? "No sign of it"))
        return rows
    }

    // MARK: Apple devices

    enum Apple: Equatable { case yes(String), partly(String), no(String) }

    /// Checked with Apple's own player on an Intel Mac with macOS 26 and an M4 with macOS 27, see player-test.sh. Apps such as Infuse play much more.
    var apple: Apple {
        guard picture.isMP4 else { return .no("they need an MP4") }
        switch picture.codec {
        case "hevc":
            guard ["hvc1", "dvh1"].contains(picture.tag) else { return .no("the codec tag has to be hvc1, not \(picture.tag)") }
            if dolby?.profile == 7 { return .partly("not made for Dolby Vision profile 7") }
        case "h264": if picture.depth > 8 { return .partly("H.264 with \(picture.depth) bit only on newer devices") }
        case "av1": return .partly("AV1 only on newer devices")
        case "mpeg2video": return .partly("MPEG-2 only on the Mac")
        default: return .no("the video format")
        }
        let silent = audio.filter { !["alac", "aac", "ac3", "eac3", "flac", "opus"].contains($0.codec) }
        if !audio.isEmpty, silent.count == audio.count { return .partly("without sound, because of \(silent[0].format)") }
        return .yes(silent.isEmpty ? "" : "without the track in \(silent[0].format)")
    }
    private var appleText: String {
        switch apple {
        case .yes(let note): note.isEmpty ? "Yes" : "Yes, \(note)"
        case .partly(let note): "Partly: \(note)"
        case .no(let note): "No: \(note)"
        }
    }

    // MARK: One line in a list

    var resolutionText: String { score(false).picture[0].text }
    var rangeText: String { dolby?.hasData == true ? "Dolby Vision" : picture.hdr }
    /// Of the best track
    var soundKind: String {
        guard let best = bestAudio else { return "None" }
        return best.profile.contains("Atmos") ? "Dolby Atmos" : best.profile.contains("DTS:X") ? "DTS:X" : Self.isLossless(best) ? "Lossless" : "Compressed"
    }
    public var pictureText: String {
        let size = score(false).picture[0].text
        guard let dolby, dolby.hasData else { return "\(size) \(picture.hdr)" }
        let kind = dolby.profile == 5 || dolby.profile == 7 ? "\(dolby.profile)" : "\(dolby.profile).\(dolby.compatibility)"
        return "\(size) Dolby Vision \(kind)" + (dolby.hasSecondLayer ? details?.layer.map { " \($0.name)" } ?? "" : "")
    }
    public var soundText: String {
        guard let best = bestAudio else { return "None" }
        let name = best.format.replacingOccurrences(of: #" \((lossless|E-AC-3|AC-3)\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "Dolby TrueHD", with: "TrueHD").replacingOccurrences(of: " with ", with: " ")
        return "\(name) \(AudioTrack.layoutName(best.channels))" + (best.language == "English" ? "" : ", \(best.language)")
    }
    public var appleShort: String { switch apple { case .yes: "Yes"; case .partly: "Partly"; case .no: "No" } }
    public var bytes: Int64 { picture.fileBytes ?? 0 }
    public static func sizeText(_ bytes: Int64) -> String { size(bytes) }

    // MARK: Text

    func scoreRows(_ isDisc: Bool) -> [Row] {
        let score = score(isDisc)
        func row(_ label: String, _ items: [Item], of most: Int) -> Row {
            let text = items.map(\.text).joined(separator: ", ")
            return Row(label, "\(Score.points(items)) of \(most) · " + text.prefix(1).uppercased() + text.dropFirst())
        }
        return [
            Row("Score", "\(score.total) of 100"), row("Picture", score.picture, of: 60), row("Sound", score.sound, of: 30), row("Extras", score.extras, of: 10), Row("Plays on Apple devices", appleText),
        ]
    }

    /// Which of two files is better, and why
    public static func verdict(_ left: FileReport, _ right: FileReport) -> String {
        if left.isEarlier || right.isEarlier { return "The \(left.isEarlier ? "left" : "right") side shows what this file said before an update. Picture and sound are only stored once, so they are the same." }
        let isDisc = isDiscVideo(left, right), a = left.score(isDisc), b = right.score(isDisc)
        let names = names(left, right)
        func advantages(_ x: Score, _ y: Score) -> String {
            zip(x.picture + x.sound + x.extras, y.picture + y.sound + y.extras).filter { $0.points - $1.points >= 1 }
                .map { mine, theirs in
                    // "Dolby Vision with the FEL layer" next to "Dolby Vision"
                    let same = theirs.text + " with "
                    if mine.text.hasPrefix(same) { return String(mine.text.dropFirst(same.count)) }
                    return theirs.isAbsent || mine.text.hasSuffix("subtitles") ? mine.text : "\(mine.text) instead of \(theirs.text)"
                }.formatted(.list(type: .and).locale(locale))
        }
        func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
        let isLeft = a.total >= b.total, better = isLeft ? names[0] : names[1], other = isLeft ? names[1] : names[0]
        let plus = isLeft ? advantages(a, b) : advantages(b, a), minus = isLeft ? advantages(b, a) : advantages(a, b)
        var text: [String] = []
        if abs(left.duration - right.duration) > max(5, left.duration * 0.01) { text.append("The lengths are different, so these may be different versions.") }
        let isEqual = abs(a.total - b.total) <= 3
        text.append(isEqual ? "Practically equal, with \(a.total) and \(b.total) points." : "\(sentence(better)) is better, with \(max(a.total, b.total)) to \(min(a.total, b.total)) points.")
        if !plus.isEmpty { text.append("\(sentence(better)) has \(plus).") }
        if !minus.isEmpty { text.append("\(sentence(other)) has \(minus).") }
        let english = [left, right].map { $0.audio.contains { $0.language == "English" && !$0.isSigns } }
        if english[0] != english[1] { text.append("Only \(english[0] ? names[0] : names[1]) has English sound.") }
        let plays = [left, right].map { file in
            switch file.apple { case .yes: 2; case .partly: 1; case .no: 0 }
        }
        if plays[0] != plays[1] {
            let best = max(plays[0], plays[1]), limit = best == 1 ? ", with limits" : min(plays[0], plays[1]) == 1 ? " without limits" : ""
            text.append("Only \(plays[0] == best ? names[0] : names[1]) plays on Apple devices\(limit).")
        }
        return text.joined(separator: " ")
    }
}
