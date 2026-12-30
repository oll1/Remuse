import CryptoKit
import Foundation

/// The latest version on GitHub
public struct Release: Sendable, Equatable, Decodable {
    public let version: String
    public let page: URL
    /// Of the commit it was built from. Versions contain a commit and can't be sorted by name.
    let date: Date

    let assets: [Asset]?

    enum CodingKeys: String, CodingKey { case version = "tag_name", page = "html_url", date = "created_at", assets }

    struct Asset: Sendable, Equatable, Decodable {
        let name: String, size: Int64, url: URL
        /// "sha256:…", calculated by GitHub when it was uploaded
        let digest: String?
        enum CodingKeys: String, CodingKey { case name, size, url = "browser_download_url", digest }
    }
    /// The disk image, when it can be checked after the download
    var installer: Asset? {
        assets?.first {
            $0.name == "Remuse.dmg" && $0.digest?.wholeMatch(of: #/sha256:[0-9a-f]{64}/#) != nil && (1..<500_000_000).contains($0.size)
                && $0.url.scheme == "https" && $0.url.host() == "github.com" && $0.url.path.hasPrefix("/oll1/Remuse/releases/download/")
        }
    }
    public var hasInstaller: Bool { installer != nil }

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

// MARK: Download

extension Release {
    /// Downloads the disk image and compares it with the checksum from GitHub. Nothing is left behind when it doesn't fit.
    public func download(to folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let installer else { throw RemuxError("This version has no disk image that can be checked. Get it from the download page.") }
        return try await Self.download(installer, version: version, to: folder, progress: progress)
    }

    static func download(_ asset: Asset, version: String, to folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let fm = FileManager.default, name = version.replacing(#/[^0-9A-Za-z.+-]/#, with: "_")
        let file = folder.appendingPathComponent("Remuse \(name).dmg"), part = folder.appendingPathComponent("\(UUID().uuidString).part")
        func fits(_ url: URL) -> Bool {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), Int64(data.count) == asset.size else { return false }
            return "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == asset.digest
        }
        // Downloaded before
        if fits(file) { return file }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: part) }
        try await fetch(asset.url, to: part, progress)
        try Task.checkCancellation()
        guard fits(part) else { throw RemuxError("The download is damaged or incomplete. Try again, or get it from the download page.") }
        // Like a download with a browser, so that macOS checks the signature before the app is opened
        var values = URLResourceValues(), checked = part
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Remuse", kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        try checked.setResourceValues(values)
        try? fm.removeItem(at: file)
        try fm.moveItem(at: part, to: file)
        return file
    }

    private static func fetch(_ url: URL, to file: URL, _ progress: @escaping @Sendable (Double) -> Void) async throws {
        let loading = Loading()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                let task = URLSession.shared.downloadTask(with: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)) { found, response, error in
                    // The file is gone after this block
                    done.resume(with: Result {
                        if let error { throw (error as? URLError)?.code == .cancelled ? CancellationError() : error }
                        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw RemuxError("GitHub answered with error \(status).") }
                        guard let found else { throw RemuxError("Nothing was downloaded.") }
                        try FileManager.default.moveItem(at: found, to: file)
                    })
                }
                loading.start(task, progress)
            }
        } onCancel: { loading.cancel() }
    }

    private final class Loading: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?, watching: NSKeyValueObservation?, isCancelled = false
        func start(_ new: URLSessionTask, _ progress: @escaping @Sendable (Double) -> Void) {
            lock.withLock {
                task = new
                watching = new.progress.observe(\.fractionCompleted) { now, _ in progress(now.fractionCompleted) }
                new.resume()
                if isCancelled { new.cancel() }
            }
        }
        func cancel() { lock.withLock { isCancelled = true; task?.cancel() } }
    }
}
