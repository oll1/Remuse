import Foundation

/// Gives finished MP4s the name that belongs to the details inside of them
public struct Renaming: Sendable, Identifiable, Equatable {
    public struct Move: Sendable, Equatable {
        public let from: URL, to: URL
    }
    public let file: Move
    /// Subtitles and pictures next to it with the same name
    public let others: [Move]
    /// The new name could be the wrong one, so a person has to choose it
    public let isUnsure: Bool
    public var id: URL { file.from }

    /// Nil when the name already fits, apart from punctuation. Only MP4s have reliable details inside.
    static func name(for url: URL, _ settings: JobSettings) -> String? {
        let old = url.deletingPathExtension().lastPathComponent, named = JobSettings.named(url)
        guard Metadata.isSupported(url), settings.problem == nil, !old.contains(#/\(test \d+ s\)$/#) else { return nil }
        var s = settings
        // The year is often only in one of them. The name of the file decides, so that all episodes stay alike.
        if s.kind == .tvShow, named.kind == .tvShow, !named.series.isEmpty, TMDB.simplified(Library.withoutYear(named.series).name) == TMDB.simplified(Library.withoutYear(s.series).name) { s.series = named.series }
        var new = s.name
        if s.kind == .tvShow, let quality = JobSettings.quality(in: old) { new += " - \(quality)" }
        // "{edition-…}" and "1080p - Extended" are fine as they are
        if s.kind == .movie, !s.edition.isEmpty, Edition.key(named.edition) == Edition.key(s.edition) {
            var same = s
            same.edition = named.edition
            if TMDB.simplified(named.name) == TMDB.simplified(same.name) { return nil }
        }
        return new.isEmpty || TMDB.simplified(new) == TMDB.simplified(old) ? nil : new
    }

    /// For one file. Looks into its folder, which can take a moment on a network drive.
    public static func suggestion(for url: URL, _ settings: JobSettings, isUnsure: Bool = false) -> Renaming? {
        guard let new = name(for: url, settings) else { return nil }
        let folder = url.deletingLastPathComponent(), old = url.deletingPathExtension().lastPathComponent
        let siblings = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(old + ".") && $0 != url.lastPathComponent }
        let hasOtherVideo = siblings.contains { ["mkv", "mp4", "m4v", "mov", "m2ts"].contains(($0 as NSString).pathExtension.lowercased()) }
        let others = hasOtherVideo ? [] : siblings.sorted().map { Move(from: folder.appendingPathComponent($0), to: folder.appendingPathComponent(new + $0.dropFirst(old.count))) }
        let named = JobSettings.named(url)
        // The title of a film can be anything in files from other programs
        let isOther = settings.kind == .movie && TMDB.simplified(named.title) != TMDB.simplified(settings.title)
        return Renaming(file: Move(from: url, to: folder.appendingPathComponent("\(new).\(url.pathExtension)")), others: others, isUnsure: isUnsure || isOther)
    }

    /// Never replaces a file. Two files can swap their names, together with their subtitles.
    public static func run(_ all: [Renaming]) -> (done: [Renaming], errors: [String]) {
        let videos = run(all.map(\.file)), moved = all.filter { videos.done.contains($0.file) }
        // Only next to videos that got their new name
        let others = run(moved.flatMap(\.others))
        let done = moved.map { item in Renaming(file: item.file, others: item.others.filter(others.done.contains), isUnsure: item.isUnsure) }
        return (done, videos.errors + others.errors)
    }

    private static func run(_ all: [Move]) -> (done: [Move], errors: [String]) {
        let fm = FileManager.default
        var waiting = all.map { (move: $0, now: $0.from) }, done: [Move] = [], errors: [String] = []
        while !waiting.isEmpty {
            if let i = waiting.firstIndex(where: { !fm.fileExists(atPath: $0.move.to.path) || Original.isSameFile($0.now, $0.move.to) }) {
                let (move, now) = waiting.remove(at: i)
                do { try fm.moveItem(at: now, to: move.to); done.append(move) } catch {
                    if now != move.from { try? fm.moveItem(at: now, to: move.from) }
                    errors.append("\(move.from.lastPathComponent): \(error.localizedDescription)")
                }
            } else if let i = waiting.firstIndex(where: { isInCircle($0, waiting) }) {
                // They wait for each other: put one of them aside for a moment
                let aside = waiting[i].now.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).renaming")
                do { try fm.moveItem(at: waiting[i].now, to: aside); waiting[i].now = aside } catch {
                    errors.append("\(waiting.remove(at: i).move.from.lastPathComponent): \(error.localizedDescription)")
                }
            } else {
                let (move, now) = waiting.removeFirst()
                if now != move.from { try? fm.moveItem(at: now, to: move.from) }
                errors.append("\(move.from.lastPathComponent) kept its name, because \(move.to.lastPathComponent) already exists.")
            }
        }
        return (done, errors)
    }

    /// Whether following the names leads back to this file
    private static func isInCircle(_ start: (move: Move, now: URL), _ all: [(move: Move, now: URL)]) -> Bool {
        guard start.now == start.move.from else { return false }
        var target = start.move.to.path
        for _ in all {
            if target == start.now.path { return true }
            guard let next = all.first(where: { $0.now.path == target }) else { return false }
            target = next.move.to.path
        }
        return false
    }

    public var reversed: Renaming {
        Renaming(file: Move(from: file.to, to: file.from), others: others.map { Move(from: $0.to, to: $0.from) }, isUnsure: false)
    }
}
