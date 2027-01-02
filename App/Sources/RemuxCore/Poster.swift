import Foundation

/// The poster of a film or series, stored as the picture of an MP4
public struct Poster: Sendable, Equatable {
    public let data: Data
    let isPNG: Bool

    /// Nil when it is neither a JPEG nor a PNG
    init?(_ data: Data) {
        let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        guard isPNG || data.starts(with: [0xFF, 0xD8, 0xFF]) else { return nil }
        (self.data, self.isPNG) = (data, isPNG)
    }

    /// `path` from TMDB, such as "/abc.jpg". 780 pixels wide are enough for a TV and only need about 150 KB.
    public static func url(_ path: String, width: Int = 780) -> URL? { path.hasPrefix("/") ? URL(string: "https://image.tmdb.org/t/p/w\(width)\(path)") : nil }

    public static func load(_ path: String, width: Int = 780, session: URLSession = .shared) async throws -> Poster {
        guard let url = url(path, width: width) else { throw RemuxError("There is no poster on TMDB.") }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 20))
        guard (response as? HTTPURLResponse)?.statusCode == 200, let poster = Poster(data) else { throw RemuxError("The poster could not be loaded from TMDB.") }
        return poster
    }

    // MARK: Pictures in files

    private struct Probe: Decodable {
        struct Stream: Decodable { var index: Int, disposition: [String: Int]?, tags: [String: String]? }
        var streams: [Stream]?
    }
    private static func pictures(in url: URL) async throws -> [(index: Int, name: String)] {
        let json = try await ProcessRunner.output(Tools.locate("ffprobe"), ["-v", "error", "-show_entries", "stream=index:stream_disposition=attached_pic:stream_tags=filename", "-of", "json", url.path])
        return try (JSONDecoder().decode(Probe.self, from: Data(json.utf8)).streams ?? []).filter { $0.disposition?["attached_pic"] == 1 }.map { ($0.index, $0.tags?["filename"] ?? "") }
    }
    private struct Contents: Decodable {
        struct Attachment: Decodable { var id: Int, file_name: String?, content_type: String? }
        var attachments: [Attachment]?
    }
    /// ffmpeg reads all of an MKV before it gives out the picture, which takes minutes on a NAS. MKVToolNix goes right to it.
    private static func attachments(in url: URL) async throws -> [(index: Int, name: String)]? {
        guard MKVTags.isSupported(url), let merge = MKVTags.locate("mkvmerge"), MKVTags.locate("mkvextract") != nil else { return nil }
        let json = try await ProcessRunner.output(merge, ["-J", url.path])
        return try (JSONDecoder().decode(Contents.self, from: Data(json.utf8)).attachments ?? []).filter { $0.content_type?.hasPrefix("image/") == true }.map { ($0.id, $0.file_name ?? "") }
    }
    /// Only MKVs have names for them
    static func names(in url: URL) async throws -> [String] {
        if let all = try await attachments(in: url) { return all.map(\.name) }
        return try await pictures(in: url).map(\.name)
    }

    /// The cover of an MP4 or MKV. Nil when there is none, or when it is neither a JPEG nor a PNG.
    public static func inside(_ url: URL) async throws -> Poster? { try await inside(url, attachments(in: url)) }

    static func inside(_ url: URL, _ attachments: [(index: Int, name: String)]?) async throws -> Poster? {
        let all = if let attachments { attachments } else { try await pictures(in: url) }
        // MKVs can also have a small and a wide one
        guard let picture = all.first(where: { $0.name.lowercased().hasPrefix("cover.") }) ?? all.first else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        if attachments != nil, let extract = MKVTags.locate("mkvextract") {
            _ = try await ProcessRunner.output(extract, [url.path, "attachments", "\(picture.index):\(file.path)"])
        } else {
            _ = try await ProcessRunner.output(Tools.locate("ffmpeg"), ["-nostdin", "-v", "error", "-y", "-i", url.path, "-map", "0:\(picture.index)", "-c", "copy", "-frames:v", "1", "-f", "data", file.path])
        }
        return Poster(try Data(contentsOf: file))
    }
}
