import AppKit
import Observation
import RemuxCore

/// All videos of a folder, such as a series on a network drive
@MainActor @Observable
final class LibraryModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", problems = "Worth a Look", copies = "Copies", missing = "Missing"
        var id: String { rawValue }
        func fits(_ row: Library.Row) -> Bool {
            switch self {
            case .all: true
            case .problems: row.problemCount > 0
            case .copies: !row.others.isEmpty
            case .missing: row.missing > 0
            }
        }
    }

    @ObservationIgnored weak var queue: QueueModel?
    private(set) var folders: [URL] = []
    private(set) var rows: [Library.Row] = []
    /// Files that were read, and all files
    private(set) var done = 0
    private(set) var total = 0
    enum Step { case searching, reading, asking }
    /// Nil when nothing is going on
    private(set) var step: Step?
    private(set) var note: String?
    var filter = Filter.all
    var order = [KeyPathComparator(\Library.Row.order)]
    var selection: Set<Library.Row.ID> = []

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var files: [Library.File] = []
    @ObservationIgnored private var waiting: [Int] = []

    var isOpen: Bool { !folders.isEmpty }
    var shown: [Library.Row] { rows.filter(filter.fits).sorted(using: order) }
    var selected: [Library.Row] { rows.filter { selection.contains($0.id) && filter.fits($0) } }
    var summary: String { Library.summary(rows) }

    func open(_ new: [URL]) {
        close()
        folders = new
        read()
    }

    func close() {
        task?.cancel()
        task = nil
        (folders, files, rows, selection, step, note) = ([], [], [], [], nil, nil)
        (filter, done, total) = (.all, 0, 0)
    }

    func stop() { task?.cancel() }

    /// Files that did not change are not read again
    func read() {
        task?.cancel()
        let folders = folders, known = Dictionary(files.map { ($0.url, $0) }) { a, _ in a }
        (step, note, done, total) = (.searching, nil, 0, 0)
        task = Task {
            // Searching a folder on a network drive can take a while
            let urls = await Task.detached {
                var seen: Set<URL> = []
                return folders.flatMap(VideoFiles.find).filter { seen.insert($0).inserted }
            }.value
            guard !Task.isCancelled else { return ended(folders) }
            guard !urls.isEmpty else {
                (files, rows, step) = ([], [], nil)
                note = "There are no videos in this folder, or Remuse may not read it. macOS asks once for permission. It can be changed in System Settings, Privacy & Security, Files and Folders."
                return
            }
            files = urls.map { known[$0] ?? Library.File($0) }
            (step, total, waiting) = (.reading, urls.count, Array(urls.indices))
            rows = Library.rows(files, isComplete: false)
            // A few at once are faster, more would only slow down a hard disk
            async let a: Void = work(), b: Void = work(), c: Void = work()
            _ = await (a, b, c)
            guard !Task.isCancelled else { return ended(folders) }
            step = .asking
            let episodes = await askTMDB()
            guard !Task.isCancelled else { return ended(folders) }
            rows = Library.rows(files, episodes: episodes)
            selection.formIntersection(rows.map(\.id))
            step = nil
        }
    }

    /// Stopped by hand, or replaced by another folder
    private func ended(_ old: [URL]) {
        guard task?.isCancelled == true, folders == old else { return }
        step = nil
        rows = Library.rows(files, isComplete: false)
        note = "Stopped. Missing episodes and copies are only shown when all files were read."
    }

    @ObservationIgnored private var lastUpdate = Date.distantPast
    private func work() async {
        while !Task.isCancelled, !waiting.isEmpty {
            let i = waiting.removeFirst(), file = files[i]
            let new = await Task.detached { file.isCurrent }.value ? file : await Library.File.read(file.url)
            guard !Task.isCancelled else { return }
            files[i] = new
            done += 1
            // Not for every file, which would be slow in big folders
            if Date.now.timeIntervalSince(lastUpdate) > 1 {
                lastUpdate = .now
                rows = Library.rows(files, isComplete: false)
            }
        }
    }

    /// Episodes and their lengths. Everything else works without them.
    private func askTMDB() async -> [Library.Season: [Int: TMDB.Details]] {
        let all = Library.series(files)
        guard !all.isEmpty else { return [:] }
        guard let key = Preferences.tmdbKey, let queue else {
            note = "Without a TMDB key, only gaps between the episodes are shown as missing."
            return [:]
        }
        var found: [Library.Season: [Int: TMDB.Details]] = [:], unknown: [String] = []
        for series in all {
            do {
                guard let id = try await queue.match(series.name, .tvShow, key: key)?.id else { unknown.append(series.name); continue }
                for number in series.seasons where !Task.isCancelled {
                    // A season that TMDB does not have
                    if let season = try? await queue.seasonDetails(id, number, key: key) { found[series.season(number)] = season }
                }
            } catch {
                if Task.isCancelled { return [:] }
                note = "\(error.localizedDescription) Only gaps between the episodes are shown as missing."
                return found
            }
        }
        if !unknown.isEmpty { note = "Not clearly found on TMDB, so only gaps are shown as missing: \(unknown.prefix(5).joined(separator: ", "))\(unknown.count > 5 ? " and \(unknown.count - 5) more" : "")." }
        return found
    }

    /// The file itself, or two to compare. With a single one, its first copy.
    func toCompare(_ ids: Set<Library.Row.ID>) -> [URL]? {
        let chosen = rows.filter { ids.contains($0.id) && $0.file?.report != nil }
        if chosen.count == 2 { return chosen.compactMap(\.file?.url) }
        guard chosen.count == 1, let url = chosen[0].file?.url, let other = chosen[0].others.first else { return nil }
        return [url, other]
    }

    func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Library.text(shown), forType: .string)
    }
}
