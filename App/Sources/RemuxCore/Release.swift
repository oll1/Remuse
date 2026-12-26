import Foundation

/// The latest version on GitHub
public struct Release: Sendable, Equatable, Decodable {
    public let version: String
    public let page: URL
    /// Of the commit it was built from. Versions contain a commit and can't be sorted by name.
    let date: Date

    enum CodingKeys: String, CodingKey { case version = "tag_name", page = "html_url", date = "created_at" }

    public enum Answer: Sendable, Equatable { case current, newer(Release), needsLogin, failed(String) }

    static func parse(_ data: Data) throws -> Release {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let release = try decoder.decode(Release.self, from: data)
        guard release.page.scheme == "https", release.page.host() == "github.com" else { throw RemuxError("GitHub sent an unexpected answer.") }
        return release
    }

    /// - commitDate: of the running app, from its Info.plist
    func isNewer(than version: String, _ commitDate: Date) -> Bool {
        date > commitDate && self.version != version.trimmingCharacters(in: ["+"])
    }

    private static let path = "repos/oll1/Remuse/releases/latest"

    /// Asks without a login first. GitHub hides private repositories that way, so then the login of its tool `gh` is used.
    public static func check(version: String, commitDate: Date) async -> Answer {
        await check(version: version, commitDate: commitDate, open: {
            var request = URLRequest(url: URL(string: "https://api.github.com/\(path)")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }, withLogin: {
            guard let gh = try? Tools.locate("gh") else { return nil }
            return Data(try await ProcessRunner.output(gh, ["api", "--hostname", "github.com", path], patience: 30).utf8)
        })
    }

    static func check(
        version: String, commitDate: Date, open: () async throws -> (Data, Int), withLogin: () async throws -> Data?
    ) async -> Answer {
        do {
            var (data, status) = try await open()
            if status == 404 {
                guard let answer = try? await withLogin() else { return .needsLogin }
                (data, status) = (answer, 200)
            }
            guard status == 200 else { return .failed("GitHub answered with error \(status).") }
            let release = try parse(data)
            return release.isNewer(than: version, commitDate) ? .newer(release) : .current
        } catch let error as DecodingError { _ = error; return .failed("GitHub sent an unexpected answer.") } catch { return .failed(error.localizedDescription) }
    }
}
