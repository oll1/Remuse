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

    public static func load(_ path: String, session: URLSession = .shared) async throws -> Poster {
        guard let url = url(path) else { throw RemuxError("There is no poster on TMDB.") }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 20))
        guard (response as? HTTPURLResponse)?.statusCode == 200, let poster = Poster(data) else { throw RemuxError("The poster could not be loaded from TMDB.") }
        return poster
    }
}
