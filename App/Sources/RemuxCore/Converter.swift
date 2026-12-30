import Foundation

public struct ConversionProgress: Sendable, Equatable {
    public var step: String, detail: String
    public var fraction: Double
    public var secondsLeft: Double?
    public init(step: String, detail: String = "", fraction: Double = 0, secondsLeft: Double? = nil) {
        self.step = step; self.detail = detail; self.fraction = min(1, max(0, fraction)); self.secondsLeft = secondsLeft
    }

    public static func timed(_ step: String, _ detail: String, _ fraction: Double, since start: Date) -> ConversionProgress {
        let elapsed = Date().timeIntervalSince(start)
        let left = fraction > 0.01 && fraction < 1 && elapsed > 3 ? elapsed * (1 - fraction) / fraction : nil
        return .init(step: step, detail: detail, fraction: fraction, secondsLeft: left)
    }
}

enum FFmpeg {
    /// `frames` is the number of video frames when video is written, which is more exact than the time.
    static func run(
        _ arguments: [String], step: String, length: Double, frames: Double = 0, report: @escaping @Sendable (ConversionProgress) -> Void
    ) async throws {
        final class State: @unchecked Sendable { var time = 0.0, size = 0.0 }
        let state = State(), start = Date()
        report(.init(step: step, detail: "Starting"))
        try await ProcessRunner.run(Tools.locate("ffmpeg"), ["-nostdin", "-nostats", "-progress", "pipe:1"] + arguments) { line in
            let p = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard p.count == 2 else { return }
            switch p[0] {
            case "frame": if frames > 0, let f = Double(p[1]) { state.time = min(1, f / frames) * length }
            case "out_time_us": if frames <= 0, let t = Double(p[1]) { state.time = t / 1e6 }
            case "total_size": state.size = Double(p[1]) ?? 0
            case "progress":
                let fraction = length > 0 ? state.time / length : 0
                var detail = "\(formatDuration(state.time)) of \(formatDuration(length))"
                if frames > 0, state.size > 0 { detail += String(format: " · %.2f GB", state.size / 1e9) }
                if fraction > 0.995 { detail += " · finishing file" }
                report(.timed(step, detail, fraction, since: start))
            default: break
            }
        }
    }
}

public struct ConversionResult: Sendable, Equatable {
    public let file: URL
    public let quality: QualityCheck
    public var original = Original.kept
    /// To be run when there is time for it, only for a file that was copied to another drive
    public var copyCheck: CopyCheck?
    /// What happened to the damaged MP4 that was replaced
    public var replaced: Original?
    /// Why the MKV did not get checksums. Nil when it has them, or was not meant to get them.
    public var checksumsProblem: String?
}

/// Not a failure: there is nothing to do
public struct AlreadyConverted: LocalizedError, Equatable {
    public let file: URL
    public var errorDescription: String? { "\(file.lastPathComponent) already exists." }
}

public struct Converter: Sendable {
    let info: MediaInfo
    let settings: JobSettings
    let outputFolder: URL
    let replaceExisting: Bool
    /// Only when the finished MP4 is bit-identical
    let removesOriginal: Bool
    /// Asks for a check of all of the copy. The original is only removed after it.
    let checksCopy: Bool
    /// Puts episodes into "Show/Season 01" below the output folder
    let useSeasonFolders: Bool
    /// Corrected subtitles by track, from the editor
    let checkedSubtitles: [Int: [SubtitleCue]]
    /// Stored as the picture of the MP4
    let poster: Poster?
    let report: @Sendable (ConversionProgress) -> Void
    /// For checks: acts as if the original and the MP4 were on another drive with this speed in MB/s
    var pretendedSpeed: Double?
    /// A damaged MP4 whose place the new one takes, whatever its name is. The original is then checked before, and never removed.
    public var replaces: URL?
    /// Stores checksums in an MKV that has none, so that the MP4 can remember the ID made from them
    public var addsChecksums = false

    public init(
        info: MediaInfo, settings: JobSettings, outputFolder: URL, replaceExisting: Bool, removesOriginal: Bool = false, checksCopy: Bool = false, useSeasonFolders: Bool = false, checkedSubtitles: [Int: [SubtitleCue]] = [:], poster: Poster? = nil,
        report: @escaping @Sendable (ConversionProgress) -> Void
    ) {
        self.info = info; self.settings = settings; self.outputFolder = outputFolder
        self.replaceExisting = replaceExisting; self.removesOriginal = removesOriginal; self.checksCopy = checksCopy; self.useSeasonFolders = useSeasonFolders; self.checkedSubtitles = checkedSubtitles; self.poster = poster; self.report = report
    }

    private var length: Double { settings.testSeconds > 0 ? min(info.duration, Double(settings.testSeconds)) : info.duration }
    private var fm: FileManager { .default }
    private var keepsDolbyVision: Bool { settings.keepsDolbyVision && info.canKeepDolbyVision }

    /// Where the MP4 goes
    private static func output(_ settings: JobSettings, in folder: URL, useSeasonFolders: Bool) -> URL {
        (useSeasonFolders ? SeasonFolder.resolve(settings, in: folder) : folder).appendingPathComponent(settings.fileName)
    }

    /// The MP4 that an earlier conversion with these settings made. Can take a moment on a network drive.
    public static func existing(_ source: URL, _ settings: JobSettings, in folder: URL, useSeasonFolders: Bool) -> URL? {
        guard settings.problem == nil else { return nil }
        let file = output(settings, in: folder, useSeasonFolders: useSeasonFolders)
        return FileManager.default.fileExists(atPath: file.path) && !Original.isSameFile(file, source) ? file : nil
    }

    /// Converts the file and compares the finished MP4 with the original.
    public func run() async throws -> ConversionResult {
        if let problem = info.videoProblem ?? settings.problem { throw RemuxError(problem) }
        if replaces != nil, settings.testSeconds > 0 { throw RemuxError("A test with the first seconds can't replace a whole file.") }
        let output = replaces ?? Self.output(settings, in: outputFolder, useSeasonFolders: useSeasonFolders), folder = output.deletingLastPathComponent()
        if output.standardizedFileURL == info.url.standardizedFileURL || Original.isSameFile(output, info.url) { throw RemuxError("The output would replace the source file.") }
        if fm.fileExists(atPath: output.path) && !replaceExisting && replaces == nil { throw AlreadyConverted(file: output) }
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: outputFolder.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw RemuxError("The folder \(outputFolder.path) does not exist. Is the network drive connected?")
        }

        if keepsDolbyVision { try await DolbyVisionMP4.checkTools() }

        let work = fm.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let plan = try await makePlan(work)
        // The final name only appears once the file is complete
        let partial = folder.appendingPathComponent(".\(UUID().uuidString).partial")
        var newFolders: [URL] = []
        defer {
            try? fm.removeItem(at: partial)
            // Folders made for a conversion that failed; rmdir only removes empty ones
            if !fm.fileExists(atPath: output.path) { for f in newFolders { rmdir(f.path) } }
        }
        let target = plan.writesLocally ? work.appendingPathComponent("output.mp4") : partial
        guard Self.audio(info, settings).count == settings.audioTracks.count else { throw RemuxError("The file does not have the chosen audio track.") }
        try checkSpace(outputFolder)

        newFolders = try SeasonFolder.create(folder)

        let before = CopyCheck.Stamp(info.url)
        var source = info
        let download = work.appendingPathComponent("original", isDirectory: true)
        if plan.copiesOriginal {
            try fm.createDirectory(at: download, withIntermediateDirectories: true)
            source.url = download.appendingPathComponent(info.url.lastPathComponent)
            try await Drive.copy(info.url, to: source.url, step: "Copying original to this Mac", report: report)
        }

        // Copying a damaged picture would go unnoticed, because the MP4 is only compared with this file
        let damaged = replaces == nil ? nil : await ContentHash.stored(in: output)
        if replaces != nil, let stored = ContentHash(tags: info.tags) {
            let start = Date()
            let now = try await stored.current(source.url) { [report] in report(.timed("Checking the original", "", $0, since: start)) }
            guard stored.isSame(now) == true else { throw RemuxError("The MKV is damaged as well, so nothing was changed. A backup copy is needed.") }
        }

        let subtitles = try await exportSubtitles(of: source, to: work)
        let picture = try poster.map { poster in
            let file = work.appendingPathComponent(poster.isPNG ? "poster.png" : "poster.jpg")
            try poster.data.write(to: file)
            return file
        }
        let checksums = work.appendingPathComponent("original.txt"), audio = Self.audioInMP4(info, settings)
        try await FFmpeg.run(
            Self.arguments(info: source, settings: settings, subtitles: subtitles, poster: picture, created: await Self.created(), output: target)
                + QualityCheck.arguments(
                    audio: audio.map { .init(id: $0.track.id, isMixedDown: $0.isMixedDown, isCopied: $0.isCopied) }, onlyPicture: keepsDolbyVision,
                    seconds: settings.testSeconds, output: checksums.path),
            step: "Writing MP4", length: length, frames: length * info.frameRate, report: report)
        if keepsDolbyVision {
            report(.init(step: "Converting Dolby Vision"))
            try await DolbyVisionMP4.convert(target, from: source.url, in: work)
        }
        try TrackNames.write(to: target, programs: Self.programs(subtitles.map(\.track)))
        // ffmpeg only writes Apple's own tags
        if settings.tmdbID != nil { try TrackNames.edit(target) { try Metadata.apply([.init(key: JobSettings.tmdbTag, value: settings.tmdb)], to: $0) } }
        if !addsChecksums { try? fm.removeItem(at: download) }
        try await verify(target)
        // Before copying, because reading everything back from a slow drive takes long
        let quality = try await compare(target, with: checksums, in: work)
        if quality.isDifferent, fm.fileExists(atPath: output.path) { throw RemuxError("\(quality.text) The existing MP4 was not replaced.") }
        var checksumsProblem: String?
        if !quality.isDifferent {
            checksumsProblem = try await addChecksums(reading: source.url, since: before, quality)
            try? fm.removeItem(at: download)
            // Mostly still in the memory of this Mac
            let start = Date()
            let hash = try await ContentHash.make(target, fromDrive: false) { [report] in report(.timed("Storing checksums", "", $0, since: start)) }
            // Without checksums in the MKV, only those of the damaged MP4 tell whether the picture is still the same
            if let damaged, !damaged.isBroken, damaged.kind == hash.kind, damaged.video != hash.video, !keepsDolbyVision, ContentHash(tags: info.tags) == nil {
                throw RemuxError("The picture is not the one the damaged MP4 had at first. This MKV is another version, or damaged as well. Nothing was changed.")
            }
            // Read again, because the MKV may have got checksums since it was opened
            try hash.write(to: target, source: await ContentHash.originID(of: info.url) ?? ContentHash.originID(info))
        }
        let size = Self.size(target)
        var checksum: Data?
        if plan.writesLocally { checksum = try await Drive.copy(target, to: partial, step: "Copying to destination", withChecksum: checksCopy || replaces != nil, report: report) }

        if replaces != nil {
            if let checksum { try await check(partial, checksum) }
            return ConversionResult(file: output, quality: quality, replaced: try Repair.exchange(output, with: partial))
        }
        if fm.fileExists(atPath: output.path) {
            guard replaceExisting else { throw AlreadyConverted(file: output) }
            _ = try fm.replaceItemAt(output, withItemAt: partial)
        } else { try fm.moveItem(at: partial, to: output) }
        guard let checksum, let size else {
            return ConversionResult(file: output, quality: quality, original: removeOriginal(quality, output: output, size: size), checksumsProblem: checksumsProblem)
        }
        let removes = removesOriginal && settings.testSeconds == 0 && quality.isIdentical, stamp = removes ? CopyCheck.Stamp(info.url) : nil
        return ConversionResult(
            file: output, quality: quality,
            original: stamp != nil ? .waitsForCheck : removesOriginal && settings.testSeconds == 0 ? .keptNotIdentical : .kept,
            copyCheck: .init(file: output, size: size, checksum: checksum, original: stamp), checksumsProblem: checksumsProblem)
    }

    /// Only for an MKV that stays and has none. A problem is no reason to give up the finished MP4, which then remembers the ID that every MKV has.
    private func addChecksums(reading copy: URL, since stamp: CopyCheck.Stamp?, _ quality: QualityCheck) async throws -> String? {
        guard addsChecksums, replaces == nil, settings.testSeconds == 0, !(removesOriginal && quality.isIdentical), MKVTags.isSupported(info.url), MKVTags.hasTools else { return nil }
        let start = Date()
        do {
            try await MKVTags.addChecksums(info.url, reading: copy, since: stamp, fromDrive: false) { [report] in report(.timed("Adding checksums to the MKV", "", $0, since: start)) }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return error.localizedDescription
        }
        try Task.checkCancellation()
        return nil
    }

    private func removeOriginal(_ quality: QualityCheck, output: URL, size: Int64?) -> Original {
        // A test has only the first seconds
        guard removesOriginal, settings.testSeconds == 0 else { return .kept }
        guard quality.isIdentical else { return .keptNotIdentical }
        // The last look at the MP4 under its final name
        guard let size, size > 0, Self.size(output) == size else { return .notRemoved("The MP4 could not be found in its folder.") }
        guard !Original.isSameFile(info.url, output) else { return .kept }
        return Original.remove(info.url)
    }

    private static func size(_ file: URL) -> Int64? { (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int64 }

    /// Files on a slow drive are copied to this Mac, those on a fast one stay where they are.
    private func makePlan(_ work: URL) async throws -> Drive.Plan {
        let isOriginalElsewhere = pretendedSpeed != nil || !Drive.areSame(info.url, work)
        let isOutputElsewhere = pretendedSpeed != nil || !Drive.areSame(outputFolder, work)
        let sameDrive = Drive.areSame(info.url, outputFolder)
        // Reading subtitles needs the whole file, and converting reads it again
        let readsTwice = !subtitlesToRead.isEmpty && settings.testSeconds == 0
        var speed = pretendedSpeed
        if speed == nil, isOriginalElsewhere, settings.testSeconds == 0, readsTwice || (isOutputElsewhere && sameDrive) {
            report(.init(step: "Checking drive speed"))
            speed = try await Drive.speed(of: info.url)
        }
        return Drive.plan(
            original: isOriginalElsewhere, output: isOutputElsewhere, sameDrive: sameDrive, readsTwice: readsTwice, speed: speed,
            size: Int64((try info.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), free: Drive.freeSpace(work).bytes)
    }

    /// Chosen tracks in the order of the MP4
    static func audio(_ info: MediaInfo, _ settings: JobSettings) -> [AudioTrack] {
        settings.audioTracks.compactMap { id in info.audio.first { $0.id == id } }
    }

    struct AudioInMP4 { let track: AudioTrack, isCopied: Bool, isMixedDown: Bool }
    /// Every audio track of the MP4. The untouched TrueHD track is the last one, so that all players start with one they can play.
    static func audioInMP4(_ info: MediaInfo, _ settings: JobSettings) -> [AudioInMP4] {
        let chosen = audio(info, settings)
        return chosen.map { .init(track: $0, isCopied: $0.isCopied(settings), isMixedDown: $0.isMixedDown(settings)) }
            + (keepsTrueHD(info, settings) ? chosen.prefix(1).map { .init(track: $0, isCopied: true, isMixedDown: false) } : [])
    }
    static func keepsTrueHD(_ info: MediaInfo, _ settings: JobSettings) -> Bool { settings.keepsTrueHD && settings.audioFormat != .trueHD && audio(info, settings).first?.isTrueHD == true }

    // MARK: ffmpeg arguments

    /// With the version, which only the app has
    private static var program: String { "Remuse" + ((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).map { " \($0)" } ?? "") }
    /// Subtitles that were pictures are made by Remuse. Text only gets another format.
    static func programs(_ tracks: [SubtitleTrack]) -> [String?] { tracks.map { $0.isImage ? "\(program), text recognition" : nil } }

    /// When the MP4 was made and with what, such as "Remuse 2026.12.dc823ca, ffmpeg 9.1"
    static func created(_ date: Date = .now) async -> [String] {
        var by = program
        if case .found(let version) = await ToolStatus.ffmpeg().state { by += ", ffmpeg \(version)" }
        return ["creation_time=\(date.formatted(.iso8601))", "encoding_tool=\(by)"]
    }

    static func arguments(info: MediaInfo, settings: JobSettings, subtitles: [(track: SubtitleTrack, file: URL)], poster: URL? = nil, created: [String], output: URL) -> [String] {
        var a = ["-hide_banner", "-loglevel", "error", "-i", info.url.path]
        for s in subtitles { a += ["-f", "srt", "-i", s.file.path] }
        if let poster { a += ["-i", poster.path] }
        if settings.testSeconds > 0 { a += ["-t", "\(settings.testSeconds)"] }
        let audio = audioInMP4(info, settings)
        a += ["-map", "0:v:0"] + audio.flatMap { ["-map", "0:a:\($0.track.id)"] }
        for (n, s) in subtitles.enumerated() {
            a += ["-map", "\(n + 1):s:0", "-metadata:s:s:\(n)", "language=\(s.track.language.isEmpty ? "und" : s.track.language)"]
            a += ["-metadata:s:s:\(n)", "title=\(s.track.name)", "-metadata:s:s:\(n)", "handler_name=\(s.track.name)"]
        }
        if !subtitles.isEmpty { a += ["-c:s", "mov_text", "-time_base:s", "1:1000"] }  // the default unit overflows after 35 minutes without a subtitle
        if poster != nil { a += ["-map", "\(subtitles.count + 1):v:0", "-disposition:v:1", "attached_pic"] }
        a += ["-c:v", "copy"]
        // Not for the poster
        if info.videoCodec == "hevc" { a += ["-tag:v:0", "hvc1"] }
        if settings.keepsDolbyVision && info.canKeepDolbyVision { a += ["-bsf:v:0", "dovi_split=mode=bl_rpu", "-strict", "unofficial"] }
        // ffmpeg calls TrueHD in MP4 experimental. This also allows Dolby Vision.
        if audio.contains(where: { $0.isCopied && $0.track.isTrueHD }) { a += ["-strict", "experimental"] }
        for (n, entry) in audio.enumerated() {
            let track = entry.track, isCopied = entry.isCopied
            if entry.isMixedDown { a += ["-filter:a:\(n)", "aformat=channel_layouts=5.1"] }
            a += isCopied ? ["-c:a:\(n)", "copy"] : settings.audioFormat == .eac3 ? ["-c:a:\(n)", "eac3", "-b:a:\(n)", "768k"] : ["-c:a:\(n)", "alac"]
            let name = isCopied ? track.copiedName : track.convertedName(settings.audioFormat)
            a += ["-metadata:s:a:\(n)", "title=\(name)", "-metadata:s:a:\(n)", "handler_name=\(name)"]
            // Otherwise the default of the original would count
            if audio.count > 1 { a += ["-disposition:a:\(n)", n == 0 ? "default" : "0"] }
        }
        // With subtitles ffmpeg picks a time unit so fine that chapters after a few minutes overflow
        a += ["-map_chapters", "0", "-movie_timescale", "48000", "-movflags", "+faststart", "-map_metadata:g", "-1"]
        for tag in settings.tags + ["hd_video=\(info.resolutionFlag)"] + created { a += ["-metadata", tag] }
        let names = audio.map { $0.isCopied ? $0.track.copiedName : $0.track.convertedName(settings.audioFormat) } + subtitles.map(\.track.name)
        return a + ["-metadata", TrackNames.placeholder(for: names, room: ContentHash.room(audio: audio.count) + TrackNames.room(programs(subtitles.map(\.track)))), "-f", "mp4", "-y", output.path]
    }

    // MARK: Steps

    private var wantedSubtitles: [SubtitleTrack] { info.subtitles.filter { settings.subtitles.contains($0.id) && $0.isConvertible } }
    /// Checked subtitles are used as they are, only the others have to be read
    private var subtitlesToRead: [SubtitleTrack] { wantedSubtitles.filter { checkedSubtitles[$0.id] == nil } }

    private func exportSubtitles(of source: MediaInfo, to work: URL) async throws -> [(track: SubtitleTrack, file: URL)] {
        // The first track is the one players prefer: signs for English audio, else full
        let english = info.audio.first { $0.id == settings.audioTrack }?.isEnglish ?? false
        let wanted = wantedSubtitles
        let tracks = wanted.filter { $0.isSigns == english } + wanted.filter { $0.isSigns != english }
        guard !tracks.isEmpty else { return [] }

        for t in tracks {
            guard let cues = checkedSubtitles[t.id] else { continue }
            try SRT.write(cues, limit: Double(settings.testSeconds)).write(to: SubtitleReader.file(t, "srt", in: work), atomically: true, encoding: .utf8)
        }
        try await SubtitleReader.export(tracks.filter { checkedSubtitles[$0.id] == nil }, of: source, testSeconds: settings.testSeconds, to: work, store: nil, report: report)
        // Tracks without any subtitle in the converted part are left out
        return tracks.map { ($0, SubtitleReader.file($0, "srt", in: work)) }.filter {
            ((try? fm.attributesOfItem(atPath: $0.1.path)[.size] as? Int) ?? 0) > 0
        }
    }

    /// Reads all of a file back from its drive
    private func check(_ file: URL, _ checksum: Data) async throws {
        let start = Date(), size = Double(max(1, Self.size(file) ?? 1))
        let reading = Task.detached { [report] in try Drive.checksum(of: file) { report(.timed("Checking the copy", "", Double($0) / size, since: start)) } }
        let found = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
        try Task.checkCancellation()
        guard found == checksum else { throw RemuxError("The new MP4 was not stored correctly on its drive, so the damaged one was kept. Check the drive.") }
    }

    private func verify(_ file: URL) async throws {
        report(.init(step: "Checking result", fraction: 1))
        let result = try await MediaInfo.read(file)
        if length > 0, abs(result.duration - length) > max(5, length * 0.01) {
            throw RemuxError("The MP4 is \(formatDuration(result.duration)) long instead of \(formatDuration(length)). The source file may be damaged.")
        }
    }

    private func compare(_ file: URL, with original: URL, in work: URL) async throws -> QualityCheck {
        let result = work.appendingPathComponent("copy.txt")
        // All stored sound counts. When it starts later than the picture, ffmpeg would leave out as much at the end.
        try await FFmpeg.run(
            ["-hide_banner", "-loglevel", "error", "-ignore_editlist", "1", "-i", file.path] + QualityCheck.arguments(
                audio: Self.audioInMP4(info, settings).enumerated().map { .init(id: $0.offset, isMixedDown: false, isCopied: $0.element.isCopied) }, onlyPicture: keepsDolbyVision, output: result.path),
            step: "Comparing with the original", length: length, frames: length * info.frameRate, report: report)
        return QualityCheck(original: try QualityCheck.read(original), copy: try QualityCheck.read(result), info: info, settings: settings)
    }

    private func checkSpace(_ folder: URL) throws {
        guard settings.testSeconds == 0 else { return }
        let needed = Int64((try info.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let (free, volume) = Drive.freeSpace(folder)
        if free > 0 && free < needed {
            let f = ByteCountFormatter()
            throw RemuxError("Not enough space on \(volume): \(f.string(fromByteCount: needed)) needed, \(f.string(fromByteCount: free)) free.")
        }
    }
}
