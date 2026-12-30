import Foundation

/// What is missing or odd in a file
extension FileReport {
    public struct Problem: Sendable, Equatable, Identifiable {
        public let text: String
        /// The queue can repair it
        public let canBeFixed: Bool
        public var id: String { text }
    }

    public var problems: [Problem] {
        var all: [String] = [], fixable = repairs
        let main = audio.filter { !$0.isSigns }, isEnglish = { (t: Track) in t.language == "English" }
        if audio.isEmpty { all.append("No sound") } else if !audio.contains(where: isEnglish) { all.append("No English sound") }
        if let first = audio.first(where: \.isDefault), !isEnglish(first), main.contains(where: isEnglish) { all.append("The default sound is \(first.language), not English") }
        if let first = audio.first(where: \.isDefault), first.isSigns { all.append("The default sound is a commentary") }
        for (n, track) in audio.enumerated() {
            let late = track.start - picture.start
            if abs(late) > 0.5 { all.append("Audio track \(n + 1) starts \(Self.seconds(abs(late))) \(late > 0 ? "after" : "before") the picture") }
            if let end = track.end, duration > 0, duration - end > 5 { all.append("Audio track \(n + 1) ends \(Self.seconds(duration - end)) before the file") }
        }
        for (kind, tracks) in [("Audio", audio), ("Subtitle", subtitles)] {
            let unknown = tracks.indices.filter { tracks[$0].language == "Unknown language" }.map { "\($0 + 1)" }
            if !unknown.isEmpty { all.append("\(kind) track\(unknown.count == 1 ? "" : "s") \(unknown.joined(separator: ", ")) without a language") }
        }
        if !subtitles.contains(where: { isEnglish($0) && !$0.isSigns }) { all.append("No full English subtitles") }
        if chapters.count < 2, duration > 1200 { all.append("No chapters") }
        if picture.isMP4 {
            if !general.contains(where: { $0.label == "Title" }) { fixable.append("No title") }
            if !tags.contains(where: { $0.label == "Description" }) { fixable.append("No description") }
        }
        return all.map { Problem(text: $0, canBeFixed: false) } + fixable.map { Problem(text: $0, canBeFixed: true) }
    }
    private static func seconds(_ value: Double) -> String { value >= 60 ? "\(formatDuration(value)) minutes" : String(format: "%.1f seconds", value) }

    /// The same checks as in the queue. Other files can't be updated.
    public func readRepairs() async -> [String] {
        guard Metadata.isSupported(url), let info = try? await MediaInfo.read(url) else { return [] }
        return await Self.repairs(of: info)
    }
    static func repairs(of info: MediaInfo) async -> [String] {
        let url = info.url
        var all: [String] = []
        if await ChapterRepair.needed(for: url) != nil { all.append("The chapters have wrong times") }
        if !AudioNames.changes(for: info).isEmpty { all.append("Wrong names of audio tracks") }
        if await Metadata.needsTrackNames(url) { all.append("Some players don't show the names of the tracks") }
        return all
    }

    // MARK: Text

    /// "the MKV" and "the MP4", or left and right
    static func names(_ left: FileReport, _ right: FileReport) -> [String] {
        let types = [left, right].map { $0.url.pathExtension.uppercased() }
        return types[0] != types[1] ? types.map { "the \($0)" } : ["the left file", "the right file"]
    }

    /// The whole report to paste somewhere else. Only the names of the files, not their folders.
    public static func text(_ left: FileReport, _ right: FileReport?, check: [FrameCheck.Line] = []) -> String {
        var all = [left.url.lastPathComponent + (right.map { "\ncompared with\n\($0.url.lastPathComponent)" } ?? "")]
        if let right { all.append(([verdict(left, right)] + check.map(\.text)).joined(separator: "\n")) }
        for file in [left, right].compactMap({ $0 }) where !file.problems.isEmpty {
            all.append("Worth a look in \(file.url.lastPathComponent)\n" + file.problems.map { "- \($0.text)" }.joined(separator: "\n"))
        }
        for section in sections(left, right) where !section.lines.isEmpty {
            all.append(section.title + "\n" + section.lines.map { line in
                let l = line.left ?? "–", r = line.right ?? "–"
                return "- \(line.label): " + (right == nil || l == r ? l : "\(l) | \(r)")
            }.joined(separator: "\n"))
        }
        return all.joined(separator: "\n\n") + "\n"
    }
}

/// For the picture view
extension FileReport {
    public var framesPerSecond: Double { picture.frameRate > 0 ? picture.frameRate : 24 }
    public var hasFEL: Bool { dolby?.hasSecondLayer == true && details?.layer == .fel }
    public var needsDolbyColors: Bool { dolby?.profile == 5 }
}
