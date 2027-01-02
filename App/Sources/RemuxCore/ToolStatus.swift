import Foundation

/// Whether a program that the app needs is installed and starts
public struct ToolStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable { case found(version: String), missing, broken(String) }
    public let name: String
    public let state: State
    public let path: String

    public var works: Bool { if case .found = state { true } else { false } }

    /// Its name in Homebrew. Nil when it can't be installed from there.
    var formula: String? {
        // Homebrew links to …/Cellar/<name>/<version>/…, which may be another edition such as ffmpeg-full
        if case .broken = state {
            let folders = URL(fileURLWithPath: path).resolvingSymlinksInPath().pathComponents
            if let i = folders.firstIndex(of: "Cellar"), i + 1 < folders.count { return folders[i + 1] }
        }
        return switch name {
        case "ffmpeg", "ffprobe": "ffmpeg"
        case "MKVToolNix": "mkvtoolnix"
        default: nil
        }
    }

    /// What to enter in Terminal so that all of them work, empty when Homebrew can't help or nothing is wrong
    public static func commands(for programs: [ToolStatus]) -> [String] {
        func names(_ isBroken: Bool) -> [String] {
            programs.filter { !$0.works && ($0.state != .missing) == isBroken }.compactMap(\.formula)
        }
        return [("install", names(false)), ("reinstall", names(true))].filter { !$0.1.isEmpty }.map { "brew \($0.0) \($0.1.joined(separator: " "))" }
    }
    public static var hasHomebrew: Bool { (try? Tools.locate("brew")) != nil }

    /// ffmpeg and ffprobe come together, so the first one with a problem counts
    public static func ffmpeg() async -> ToolStatus { await ffmpeg { try? Tools.locate($0) } }

    static func ffmpeg(locate: (String) -> URL?) async -> ToolStatus {
        var result: ToolStatus?
        for name in ["ffmpeg", "ffprobe"] {
            guard let tool = locate(name) else { return .init(name: name, state: .missing, path: "") }
            do {
                // A Homebrew update can leave it behind with missing libraries, so it has to start as well
                let text = try await ProcessRunner.output(tool, ["-version"], patience: 20)
                let version = text.firstMatch(of: #/version (\S+)/#).map { String($0.1) } ?? "unknown version"
                result = result ?? .init(name: name, state: .found(version: version), path: tool.path)
            } catch { return .init(name: name, state: .broken(error.localizedDescription), path: tool.path) }
        }
        return result!
    }

    private static let includedPath = "Included in Remuse"
    public var isIncluded: Bool { path == Self.includedPath }

    /// The included one, or a newer one from Homebrew
    public static func doviTool() async -> ToolStatus {
        guard let tool = try? await DoviTool.shared.choice() else { return .init(name: "dovi_tool", state: .missing, path: "") }
        return .init(name: "dovi_tool", state: .found(version: tool.version), path: tool.isIncluded ? includedPath : tool.url.path)
    }

    /// Only needed for checksums and details in MKVs
    public static func mkvToolNix() async -> ToolStatus {
        guard let tool = MKVTags.locate("mkvpropedit"), MKVTags.locate("mkvextract") != nil else { return .init(name: "MKVToolNix", state: .missing, path: "") }
        do {
            let text = try await ProcessRunner.output(tool, ["--version"], patience: 20)
            return .init(name: "MKVToolNix", state: .found(version: text.firstMatch(of: #/ v(\d\S*)/#).map { String($0.1) } ?? "unknown version"), path: tool.path)
        } catch { return .init(name: "MKVToolNix", state: .broken(error.localizedDescription), path: tool.path) }
    }

    /// Only looks at the app. Starting the command line tool could access the drive.
    public static func makeMKV() -> ToolStatus { makeMKV(at: MakeMKV.locate()) }

    static func makeMKV(at tool: URL?) -> ToolStatus {
        guard let tool else { return .init(name: "MakeMKV", state: .missing, path: "") }
        let app = tool.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let version = (info?["CFBundleShortVersionString"] as? String ?? "unknown version").trimmingPrefix("v")
        return .init(name: "MakeMKV", state: .found(version: String(version)), path: app.path)
    }
}
