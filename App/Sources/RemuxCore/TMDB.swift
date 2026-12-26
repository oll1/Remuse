import Foundation

/// Search on The Movie Database. Needs a free API key (v3) or read access token (v4).
public struct TMDB: Sendable {
    public struct Match: Identifiable, Hashable, Sendable {
        public let id: Int
        public let title: String, year: String, overview: String
        public let poster: URL?
    }

    let key: String
    let session: URLSession
    public init(key: String, session: URLSession = .shared) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines); self.session = session
    }

    public func search(_ text: String, kind: MediaKind) async throws -> [Match] {
        struct Page: Decodable {
            struct Item: Decodable {
                var id: Int
                var title: String?, name: String?, release_date: String?, first_air_date: String?, overview: String?, poster_path: String?
            }
            var results: [Item]
        }
        var query = ["query": text, "include_adult": "false"]
        // "Name (2015)": the year narrows the search down, but must not be part of the name
        if let m = text.firstMatch(of: #/^(.+?) *\(((?:19|20)\d{2})\) *$/#) {
            query["query"] = String(m.1)
            query[kind == .movie ? "year" : "first_air_date_year"] = String(m.2)
        }
        let page: Page = try await get(kind == .movie ? "search/movie" : "search/tv", query)
        return page.results.prefix(8).map {
            Match(
                id: $0.id, title: $0.title ?? $0.name ?? "", year: String(($0.release_date ?? $0.first_air_date ?? "").prefix(4)),
                overview: $0.overview ?? "", poster: $0.poster_path.flatMap { URL(string: "https://image.tmdb.org/t/p/w92\($0)") })
        }
    }

    /// The match for "Name (2015)" from a file name, or nil when it is not certain
    public func match(_ text: String, kind: MediaKind) async throws -> Match? {
        let m = text.firstMatch(of: #/^(.+?) *\(((?:19|20)\d{2})\) *$/#)
        let name = m.map { String($0.1) } ?? text, year = m.map { String($0.2) }
        let found = try await search(text, kind: kind).filter { year == nil || $0.year == year }
        let same = found.filter { Self.simplified($0.title) == Self.simplified(name) }
        // The same name twice needs the year. With a year, a single result may have another spelling.
        if same.count == 1 { return same[0] }
        return year != nil && same.isEmpty && found.count == 1 ? found[0] : nil
    }

    private static func simplified(_ s: String) -> String {
        String(s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber })
    }

    /// Tags for the MP4. Empty where TMDB knows nothing.
    public struct Details: Sendable, Equatable {
        public var episodeTitle = "", description = "", date = "", genre = "", network = ""
        /// Length of an episode, 0 when unknown. Only read for whole seasons.
        public var minutes = 0
        public init() {}
    }

    public func movie(_ id: Int) async throws -> Details {
        struct Reply: Decodable { var overview: String?, release_date: String?, genres: [Named]? }
        let r: Reply = try await get("movie/\(id)", [:])
        var d = Details()
        d.description = r.overview ?? ""; d.date = r.release_date ?? ""; d.genre = r.genres?.first?.name ?? ""
        return d
    }

    /// Genre and network, the same for all episodes
    public func series(_ id: Int) async throws -> Details {
        struct Reply: Decodable { var genres: [Named]?, networks: [Named]? }
        let r: Reply = try await get("tv/\(id)", [:])
        var d = Details()
        d.genre = r.genres?.first?.name ?? ""; d.network = r.networks?.first?.name ?? ""
        return d
    }

    public func episode(series: Int, season: Int, episode: Int) async throws -> Details {
        struct Reply: Decodable { var name: String?, overview: String?, air_date: String? }
        let r: Reply = try await get("tv/\(series)/season/\(season)/episode/\(episode)", [:])
        var d = Details()
        d.episodeTitle = r.name ?? ""; d.description = r.overview ?? ""; d.date = r.air_date ?? ""
        return d
    }

    /// All episodes of a season by number, in one request
    public func season(series: Int, season: Int) async throws -> [Int: Details] {
        struct Reply: Decodable {
            struct Episode: Decodable { var episode_number: Int, name: String?, overview: String?, air_date: String?, runtime: Int? }
            var episodes: [Episode]?
        }
        let r: Reply = try await get("tv/\(series)/season/\(season)", [:])
        return Dictionary((r.episodes ?? []).map { e in
            var d = Details()
            d.episodeTitle = e.name ?? ""; d.description = e.overview ?? ""; d.date = e.air_date ?? ""; d.minutes = e.runtime ?? 0
            return (e.episode_number, d)
        }) { a, _ in a }
    }

    private struct Named: Decodable { var name: String? }

    func request(_ path: String, _ query: [String: String]) -> URLRequest {
        var c = URLComponents(string: "https://api.themoviedb.org/3/\(path)")!
        var items = query.merging(["language": "en-US"]) { a, _ in a }
        let isToken = key.count > 40
        if !isToken { items["api_key"] = key }
        c.queryItems = items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // "+" would be read as a space
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var r = URLRequest(url: c.url!, timeoutInterval: 15)
        if isToken { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        let (data, response) = try await session.data(for: request(path, query))
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return try JSONDecoder().decode(T.self, from: data)
        case 401: throw RemuxError("TMDB does not accept the API key. Check it in Settings.")
        case 404: throw RemuxError("Not found on TMDB.")
        case 429: throw RemuxError("Too many TMDB requests, try again in a moment.")
        case let code: throw RemuxError("TMDB error \(code).")
        }
    }
}
