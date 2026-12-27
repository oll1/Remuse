import Foundation

/// The tool for Dolby Vision data. One is included in the app. A newer one from Homebrew is used instead.
actor DoviTool {
    static let shared = DoviTool(
        included: (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent().appendingPathComponent("dovi_tool"),
        installed: ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0).appendingPathComponent("dovi_tool") })

    struct Choice: Sendable, Equatable { let url: URL, version: String, isIncluded: Bool }
    private let included: URL, installed: [URL]
    /// Starting it for its version is only needed after a change
    private var known: [URL: (date: Date, version: String?)] = [:]
    /// Those that did not work. They are not tried again until they change.
    private var bad: [URL: Date] = [:]

    init(included: URL, installed: [URL]) { (self.included, self.installed) = (included, installed) }

    private func date(_ url: URL) -> Date? {
        // Homebrew only has a link in its folder
        let file = url.resolvingSymlinksInPath()
        guard FileManager.default.isExecutableFile(atPath: file.path) else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }
    private func version(_ url: URL) async -> String? {
        guard let date = date(url) else { return nil }
        if let old = known[url], old.date == date { return old.version }
        let text = try? await ProcessRunner.output(url, ["--version"], patience: 20)
        let version = text?.firstMatch(of: #/dovi_tool v?(\d+(?:\.\d+)+)/#).map { String($0.1) }
        if !Task.isCancelled { known[url] = (date, version) }
        return version
    }
    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    func choice() async throws -> Choice {
        guard date(included) != nil else { throw RemuxError("dovi_tool is missing in this app.") }
        var best = Choice(url: included, version: await version(included) ?? "0", isIncluded: true)
        for url in installed where bad[url] == nil || bad[url] != date(url) {
            if let v = await version(url), Self.isNewer(v, than: best.version) { best = Choice(url: url, version: v, isIncluded: false) }
        }
        return best
    }

    /// `isRight` looks at the result. When a newer version can't do it, the included one does.
    func run<T: Sendable>(_ work: @Sendable (URL) async throws -> T, isRight: @Sendable (T) -> Bool = { _ in true }) async throws -> T {
        let tool = try await choice()
        if tool.isIncluded { return try await work(tool.url) }
        do {
            let result = try await work(tool.url)
            if isRight(result) { return result }
        } catch where Task.isCancelled { throw error } catch {}
        // Only its fault when the included one can do it
        let result = try await work(included)
        if isRight(result) { bad[tool.url] = date(tool.url) }
        return result
    }
}
