import Foundation
@testable import RemuxCore

/// What an MP4 said before an update
func checkEarlier(in folder: URL) async throws {
    let fm = FileManager.default, ffmpeg = try Tools.locate("ffmpeg")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    // Characters that mean something to ffmpeg
    let mp4 = folder.appendingPathComponent("One | two, start:3,,: ü.mp4")
    _ = try await ProcessRunner.output(ffmpeg, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=24:d=4", "-f", "lavfi", "-i", "anoisesrc=d=4:seed=1", "-c:v", "libx265", "-x265-params", "log-level=error", "-tag:v", "hvc1", "-c:a", "alac",
        "-metadata", "title=First", "-metadata", "genre=Drama", "-movflags", "+faststart", mp4.path])
    let first = try await FileReport.read(mp4)
    check("earlier: none in a new file", !first.hasEarlier && MP4Index.earlier(in: mp4) == nil)
    await fails("earlier: message when there is none", containing: "no earlier version") { _ = try await FileReport.readEarlier(mp4) }

    _ = try await Metadata.update(mp4, [.init(key: "title", value: "Second"), .init(key: "genre", value: ""), .init(key: "synopsis", value: String(repeating: "Long. ", count: 200))], addsChecksums: true)
    let bytes = try Data(contentsOf: mp4), now = try await FileReport.read(mp4), old = try await FileReport.readEarlier(mp4)
    func value(_ r: FileReport, _ label: String) -> String? { (r.general + r.tags).first { $0.label == label }?.value }
    check("earlier: found after an update", now.hasEarlier && !now.isEarlier && old.isEarlier)
    check("earlier: old details", value(old, "Title") == "First" && value(old, "Genre") == "Drama" && value(old, "Long description") == nil && !old.hasChecksums)
    check("earlier: present details", value(now, "Title") == "Second" && value(now, "Genre") == nil && now.hasChecksums)
    check("earlier: the same as it was read then", old.general.map(\.value).filter { $0 != value(old, "Size") && $0 != value(old, "Bit rate") } == first.general.map(\.value).filter { $0 != value(first, "Size") && $0 != value(first, "Bit rate") }
        && old.video.map(\.value) == first.video.map(\.value) && old.audio.map(\.rows) == first.audio.map(\.rows), "\(old.video) \(first.video)")
    let different = Set(FileReport.sections(old, now).flatMap(\.lines).filter(\.isDifferent).map(\.label))
    check("earlier: only what the update changed is different", different.isSuperset(of: ["Title", "Genre", "Checksums", "Unique ID", "Checksum (XXH3)"]) && different.isDisjoint(with: ["Size", "Format", "Frames", "Bit rate", "Resolution"]), "\(different)")
    check("earlier: words", FileReport.verdict(old, now).contains("before an update") && FileReport.text(old, now).contains("(earlier version)") && !old.canGetID && !old.canReload)
    check("earlier: nothing is changed by looking", try Data(contentsOf: mp4) == bytes)

    // A part of it was used for something else
    let used = folder.appendingPathComponent("used.mp4"), place = bytes.range(of: Data("trak".utf8))!.lowerBound
    var other = bytes
    other.replaceSubrange(place - 4..<place + 8, with: Data(repeating: 0x55, count: 12))
    try other.write(to: used)
    check("earlier: not when it is incomplete", MP4Index.earlier(in: used) == nil)
    // More updates: whatever is found has to be one of the versions
    var titles = ["First", "Second"]
    for n in 3...6 {
        let title = "Title \(n) " + String(repeating: "x", count: n * 9000)
        _ = try await Metadata.update(mp4, [.init(key: "title", value: title)])
        let report = try await FileReport.read(mp4)
        if report.hasEarlier {
            let before = value(try await FileReport.readEarlier(mp4), "Title")
            if !titles.contains(before ?? "") { return check("earlier: after more updates", false, "\(n) \(before?.prefix(20) ?? "-")") }
        }
        titles.append(title)
    }
    check("earlier: after more updates", true)
}
