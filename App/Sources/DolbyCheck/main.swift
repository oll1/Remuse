import Foundation
import RemuxCore

/// Converts files with "Keep Dolby Vision": DolbyCheck <output folder> <seconds, 0 or "layer"> <file.mkv>...
/// dovi_tool must be next to this program.
let a = CommandLine.arguments
for path in a.dropFirst(3) {
    let info = try await MediaInfo.read(URL(fileURLWithPath: path))
    var s = JobSettings.suggested(for: info)
    (s.kind, s.title, s.keepsDolbyVision, s.testSeconds) = (.movie, info.url.deletingPathExtension().lastPathComponent, true, Int(a[2]) ?? 0)
    s.keepsTrueHD = true
    let start = Date()
    print("Layer:", try await DolbyLayer.read(info)?.name ?? "none", String(format: "| %.1f s", Date().timeIntervalSince(start)))
    if a[2] == "layer" { continue }
    do {
        let r = try await Converter(info: info, settings: s, outputFolder: URL(fileURLWithPath: a[1]), replaceExisting: true) { _ in }.run()
        print(info.summary, "->", r.file.lastPathComponent, "|", r.quality.text, String(format: "| %.1f s", Date().timeIntervalSince(start)))
    } catch { print("FAILED", info.url.lastPathComponent, error.localizedDescription) }
}
