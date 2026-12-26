import Foundation

/// Whether a program that the app needs is installed and starts
public struct ToolStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable { case found(version: String), missing, broken(String) }
    public let name: String
    public let state: State
    public let path: String

    public var works: Bool { if case .found = state { true } else { false } }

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
