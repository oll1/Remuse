import Foundation

/// What Shortcuts and other apps can open: remuse://convert?file=/path/to/video.mkv, or remuse://info with one or more files or folders.
/// A link never starts a conversion or changes a file.
public enum AppLink: Equatable, Sendable {
    case convert([URL]), info([URL])

    public static let scheme = "remuse"

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let files = (parts.queryItems ?? []).filter { $0.name == "file" }.compactMap { item -> URL? in
            guard let text = item.value, !text.isEmpty else { return nil }
            if let file = URL(string: text), file.isFileURL { return file.standardizedFileURL }
            let path = (text as NSString).expandingTildeInPath
            return path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL : nil
        }
        guard !files.isEmpty else { return nil }
        switch parts.host?.lowercased() {
        case "convert": self = .convert(files)
        case "info": self = .info(files)
        default: return nil
        }
    }
}
