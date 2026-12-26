import Foundation

/// "Show (2015)/Season 01" below the output folder
public enum SeasonFolder {
    /// Folders still to be added below `base`. Empty for movies or when `base` already is the season folder.
    public static func path(for settings: JobSettings, in base: URL) -> [String] {
        guard settings.kind == .tvShow, settings.problem == nil else { return [] }
        let series = settings.seriesFolderName, season = String(format: "Season %02d", settings.season)
        let last = base.lastPathComponent
        if isSeason(last, settings.season) { return [] }
        if isSame(last, series) { return [season] }
        // The original is in the folder of another season
        if last.wholeMatch(of: anySeason) != nil, isSame(base.deletingLastPathComponent().lastPathComponent, series) { return ["..", season] }
        return [series, season]
    }

    /// Uses folders that are already there, such as "Season 1" instead of "Season 01"
    static func resolve(_ settings: JobSettings, in base: URL) -> URL {
        path(for: settings, in: base).reduce(base) { folder, name in
            if name == ".." { return folder.deletingLastPathComponent() }
            let existing = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            let isSeasonName = name.wholeMatch(of: anySeason) != nil
            return existing.first { $0.lastPathComponent == name }
                ?? existing.first { isSeasonName ? isSeason($0.lastPathComponent, settings.season) : isSame($0.lastPathComponent, name) }
                ?? folder.appendingPathComponent(name, isDirectory: true)
        }
    }

    /// Creates the missing folders below `base` and returns them, the innermost first
    static func create(_ folder: URL) throws -> [URL] {
        var missing: [URL] = [], next = folder
        while !FileManager.default.fileExists(atPath: next.path) { missing.append(next); next = next.deletingLastPathComponent() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return missing
    }

    private static var anySeason: Regex<(Substring, Substring)> { #/(?i)season[ ._]*(\d+)/# }
    private static func isSeason(_ name: String, _ number: Int) -> Bool {
        name.wholeMatch(of: anySeason).flatMap { Int($0.1) } == number
    }
    private static func isSame(_ a: String, _ b: String) -> Bool {
        a.precomposedStringWithCanonicalMapping.caseInsensitiveCompare(b.precomposedStringWithCanonicalMapping) == .orderedSame
    }
}
