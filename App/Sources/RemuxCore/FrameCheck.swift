import Foundation

/// Compares picture and sound of any two files completely, for the Info view
public enum FrameCheck {
    public struct Line: Sendable, Equatable, Identifiable {
        public let text: String
        public let isSame: Bool
        public var id: String { text }
        public init(text: String, isSame: Bool) { self.text = text; self.isSame = isSame }
    }
    /// `stored`: the data as it is in the file. `decoded`: the sound itself, which is the same in every lossless format.
    /// `mixed`: the 5.1 mix of 7.1, as Remuse makes it.
    struct Sound: Equatable { var stored: String, decoded: String? = nil, mixed: String? = nil }
    struct Sums { var picture = "", sound: [Sound] = [] }

    /// `progress` gets 0 for the left and 1 for the right file, and how much of it is done
    public static func run(_ left: FileReport, _ right: FileReport, _ progress: @escaping @Sendable (Int, Double) -> Void) async throws -> [Line] {
        // Reading two files at once would slow down hard disks and networks
        let isFast = [left, right].allSatisfy { (try? $0.url.resourceValues(forKeys: [.volumeIsInternalKey]))?.volumeIsInternal == true }
        if isFast {
            async let a = sums(left, for: right) { progress(0, $0) }
            async let b = sums(right, for: left) { progress(1, $0) }
            return try await lines(left, a, right, b)
        }
        let a = try await sums(left, for: right) { progress(0, $0) }
        let b = try await sums(right, for: left) { progress(1, $0) }
        return lines(left, a, right, b)
    }

    enum Kind: Equatable { case stored, decoded, mixed }

    /// Decoding takes most of the time, so it is only done when a track of the other file could have the same sound in another format
    static func plan(_ file: FileReport, for other: FileReport) -> [(track: Int, kind: Kind)] {
        func isPlain(_ t: FileReport.Track) -> Bool { ["alac", "flac"].contains(t.codec) || t.codec.hasPrefix("pcm_") }
        func isLossless(_ t: FileReport.Track) -> Bool { isPlain(t) || t.codec == "truehd" || t.profile.contains("HD MA") }
        func canMatch(_ a: FileReport.Track, _ b: FileReport.Track) -> Bool { isPlain(a) || isPlain(b) || (isLossless(a) && isLossless(b) && a.codec != b.codec) }
        return file.audio.enumerated().flatMap { n, track in
            let others = other.audio.filter { canMatch(track, $0) }
            var kinds = [Kind.stored]
            if others.contains(where: { $0.channels == track.channels || ($0.channels > 7 && track.channels == 6) }) { kinds.append(.decoded) }
            if track.channels > 7, others.contains(where: { $0.channels == 6 }) { kinds.append(.mixed) }
            return kinds.map { (n, $0) }
        }
    }

    static func arguments(_ file: FileReport, _ plan: [(track: Int, kind: Kind)], output: String) -> [String] {
        // Without it, ffmpeg would cut what players skip at the start of MP4s
        var a = ["-nostdin", "-hide_banner", "-loglevel", "error", "-nostats", "-progress", "pipe:1"] + (file.picture.isMP4 ? ["-ignore_editlist", "1"] : []) + ["-i", file.url.path, "-map", "0:v:0", "-c:v", "copy"]
        // Only the picture that all players show, without filler and Dolby Vision
        if file.picture.codec == "hevc" { a += ["-bsf:v", "filter_units=remove_types=38|62|63"] }
        for (n, entry) in plan.enumerated() {
            a += ["-map", "0:a:\(entry.track)"]
            if entry.kind == .mixed { a += ["-filter:a:\(n)", "aformat=channel_layouts=5.1"] }
            a += ["-c:a:\(n)", entry.kind == .stored ? "copy" : "pcm_s24le"]
        }
        return a + ["-f", "streamhash", "-hash", "md5", "-y", output]
    }

    private static func sums(_ file: FileReport, for other: FileReport, _ progress: @escaping @Sendable (Double) -> Void) async throws -> Sums {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString)"), plan = plan(file, for: other)
        defer { try? FileManager.default.removeItem(at: output) }
        try await ProcessRunner.run(Tools.locate("ffmpeg"), arguments(file, plan, output: output.path)) { line in
            guard file.duration > 0, line.hasPrefix("out_time_us="), let time = Double(line.dropFirst(12)) else { return }
            progress(min(1, max(0, time / 1e6 / file.duration)))
        }
        // The video is stream 0
        let found = QualityCheck.hashes(try String(contentsOf: output, encoding: .utf8))
        guard let picture = found["0"], found.count == plan.count + 1 else { throw RemuxError("The checksums could not be read.") }
        var sums = Sums(picture: picture, sound: file.audio.map { _ in Sound(stored: "") })
        for (n, entry) in plan.enumerated() {
            let hash = found["\(n + 1)"]
            switch entry.kind {
            case .stored: sums.sound[entry.track].stored = hash ?? ""
            case .decoded: sums.sound[entry.track].decoded = hash
            case .mixed: sums.sound[entry.track].mixed = hash
            }
        }
        return sums
    }

    static func lines(_ left: FileReport, _ a: Sums, _ right: FileReport, _ b: Sums) -> [Line] {
        let names = FileReport.names(left, right)
        func name(_ track: Int, _ file: FileReport, _ name: String) -> String {
            "track \(track + 1) of \(name) (\(file.audio[track].format) \(AudioTrack.layoutName(file.audio[track].channels)))"
        }
        func line(_ text: String, _ isSame: Bool) -> Line { Line(text: text.prefix(1).uppercased() + text.dropFirst() + ".", isSame: isSame) }
        var all: [Line] = []
        // A Blu-ray stream stores the same video in another form
        let areComparable = [left, right].allSatisfy { $0.picture.isMP4 || $0.picture.isMKV }
        if a.picture == b.picture { all.append(line("the picture is bit-identical" + ([left, right].contains { $0.dolby != nil } ? " (without Dolby Vision, which is not compared)" : ""), true)) }
        else { all.append(line(areComparable || left.picture.codec != right.picture.codec ? "the picture is different" : "the picture can't be compared in these containers", false)) }

        var used: Set<Int> = []
        for (r, sound) in b.sound.enumerated() {
            let mine = name(r, right, names[1])
            func find(_ rule: (Sound) -> Bool) -> Int? {
                let found = a.sound.indices.first { rule(a.sound[$0]) }
                if let found { used.insert(found) }
                return found
            }
            if let l = find({ $0.stored == sound.stored }) { all.append(line("\(mine) is bit-identical to \(name(l, left, names[0]))", true)) }
            else if let l = find({ $0.decoded != nil && $0.decoded == sound.decoded }) {
                // The extra data of Atmos and DTS:X is not part of the decoded sound
                let isObject = [left.audio[l], right.audio[r]].contains { $0.format.contains("Atmos") || $0.format.contains("DTS:X") }
                all.append(line("\(mine) has exactly the sound of \(name(l, left, names[0]))" + (isObject ? ", but not its 3D sound" : ""), true))
            }
            else if let l = find({ ($0.mixed != nil && $0.mixed == sound.decoded) || (sound.mixed != nil && sound.mixed == $0.decoded) }) { 
                let isMix = a.sound[l].mixed != nil && a.sound[l].mixed == sound.decoded
                all.append(line(isMix ? "\(mine) is an exact 5.1 mix of \(name(l, left, names[0]))" : "\(name(l, left, names[0])) is an exact 5.1 mix of \(mine)", true))
            }
            else { all.append(line("\(mine) has no identical track in \(names[0])", false)) }
        }
        for l in a.sound.indices where !used.contains(l) { all.append(line("\(name(l, left, names[0])) has no identical track in \(names[1])", false)) }
        return all
    }
}
