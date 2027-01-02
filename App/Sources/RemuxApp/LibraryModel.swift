import AppKit
import Observation
import RemuxCore

/// All videos of a folder, such as a series on a network drive
@MainActor @Observable
final class LibraryModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", problems = "Worth a Look", copies = "Copies", missing = "Missing", withoutMP4 = "No MP4"
        var id: String { rawValue }
        func fits(_ row: Library.Row) -> Bool {
            switch self {
            case .all: true
            case .problems: row.problemCount > 0
            case .copies: !row.others.isEmpty
            case .missing: row.missing > 0
            case .withoutMP4: row.needsMP4
            }
        }
    }

    @ObservationIgnored weak var queue: QueueModel?
    private(set) var folders: [URL] = []
    private(set) var rows: [Library.Row] = [] { didSet { overview = Library.overview(rows) } }
    private(set) var overview = Library.overview([])
    /// Files that were read, and all files
    private(set) var done = 0
    private(set) var total = 0
    enum Step { case searching, reading, asking, checking, renaming, copying, looking, writing }
    /// Nil when nothing is going on
    private(set) var step: Step?
    private(set) var note: String?
    var filter = Filter.all
    /// Typed text and filters, together with the one above
    var search = Library.Search() {
        didSet { if comesFromCovers, search.group == nil { (comesFromCovers, layout) = (false, .covers) } }
    }
    enum Layout: String, CaseIterable { case list, groups, covers }
    var layout = Layout(rawValue: UserDefaults.standard.string(forKey: "libraryLayout") ?? "") ?? .list { didSet { if !comesFromCovers { UserDefaults.standard.set(layout.rawValue, forKey: "libraryLayout") } } }
    /// A cover was clicked, so the way back leads there
    private var comesFromCovers = false
    /// Groups that are open. While searching, all are open except for those closed by hand.
    private var opened: Set<Library.Row.ID> = []
    private var closed: Set<Library.Row.ID> = []
    let covers = CoverStore()
    var order = [KeyPathComparator(\Library.Row.order)]
    var selection: Set<Library.Row.ID> = []

    /// MP4s whose name does not fit their details
    private(set) var renamings: [Renaming] = []
    var isRenaming = false
    /// The last renaming, to undo it
    private(set) var renamed: [Renaming] = []
    /// MKVs that can get the details of their MP4
    private(set) var copies: [DetailsCopy] = []
    var isCopying = false
    /// Details that are missing or different on TMDB
    private(set) var reloads: [DetailsReload.Item] = []
    var isReloading = false
    var showsOverview = false
    var showsUpgrades = false
    /// While looking for damage or copying details
    private(set) var progress = ConversionProgress(step: "")

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var episodes: [Library.Season: [Int: TMDB.Details]] = [:]
    @ObservationIgnored private var files: [Library.File] = []
    @ObservationIgnored private var waiting: [Int] = []

    var isOpen: Bool { !folders.isEmpty }
    private var found: [Library.Row] { search.filter(filter == .all ? rows : rows.filter(filter.fits)) }
    var shown: [Library.Row] { found.sorted(using: order) }
    var tree: [Library.Branch] { Library.tree(found, of: rows, sortedBy: order) }
    var tiles: [Library.Tile] { Library.tiles(found) }
    var selected: [Library.Row] { found.filter { selection.contains($0.id) } }
    var isFiltered: Bool { filter != .all || search.isActive }

    func isOpen(_ id: Library.Row.ID) -> Bool { isFiltered ? !closed.contains(id) : opened.contains(id) }
    func open(_ id: Library.Row.ID, _ on: Bool) {
        if isFiltered { if on { closed.remove(id) } else { closed.insert(id) } } else if on { opened.insert(id) } else { opened.remove(id) }
    }

    /// Files instead of the lines above them
    func files(_ ids: Set<Library.Row.ID>) -> Set<Library.Row.ID> {
        guard ids.contains(where: { $0.hasPrefix("group ") }) else { return ids }
        func members(_ branch: Library.Branch) -> [Library.Row.ID] { ids.contains(branch.id) ? branch.row.heading?.members ?? [] : branch.branches.flatMap(members) }
        return ids.filter { !$0.hasPrefix("group ") }.union(tree.flatMap(members))
    }

    /// What the menu works on: the selected files, otherwise those that are shown. Nil for all.
    var scope: Set<Library.Row.ID>? {
        let chosen = layout == .covers ? [] : files(selection).intersection(found.map(\.id))
        return chosen.count > 1 ? chosen : isFiltered ? Set(found.map(\.id)) : nil
    }
    var scopeText: String {
        let chosen = layout == .covers ? 0 : files(selection).intersection(found.map(\.id)).count, count = found.count { $0.file != nil }
        return chosen > 1 ? "For the \(chosen) selected files" : isFiltered ? "For the \(count) file\(count == 1 ? "" : "s") shown" : "For all files"
    }

    /// From the overview or the upgrades
    func show(_ new: Library.Search) {
        comesFromCovers = false
        if layout == .covers { layout = .groups }
        (filter, selection, closed, search) = (.all, [], [], new)
    }
    func show(_ tile: Library.Tile) {
        comesFromCovers = true
        layout = .groups
        (selection, closed) = ([], [])
        search.group = tile.search
    }
    func clearSearch() {
        filter = .all
        search = .init()
    }
    var summary: String {
        let text = Library.summary(rows)
        return isFiltered ? "\(found.count { $0.file != nil }) shown of " + text : text
    }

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
        clearSearch()
        (comesFromCovers, opened, closed, showsUpgrades) = (false, [], [], false)
        covers.clear()
        (renamings, renamed, isRenaming, episodes) = ([], [], false, [:])
        (copies, isCopying) = ([], false)
        (reloads, isReloading, showsOverview) = ([], false, false)
    }

    func stop() { task?.cancel() }

    /// Files that did not change are not read again
    func read(note: String? = nil) {
        task?.cancel()
        (renamings, copies, reloads) = ([], [], [])
        let folders = folders, known = Dictionary(files.map { ($0.url, $0) }) { a, _ in a }
        (step, self.note, done, total) = (.searching, note, 0, 0)
        task = Task {
            // Searching a folder on a network drive can take a while
            let urls = await Task.detached {
                var seen: Set<URL> = []
                return folders.flatMap(VideoFiles.find).filter { seen.insert($0).inserted }
            }.value
            guard !Task.isCancelled else { return ended(folders) }
            guard !urls.isEmpty else {
                (files, rows, step) = ([], [], nil)
                self.note = "There are no videos in this folder, or Remuse may not read it. macOS asks once for permission. It can be changed in System Settings, Privacy & Security, Files and Folders."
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
            let found = await askTMDB()
            guard !Task.isCancelled else { return ended(folders) }
            episodes = found
            rows = Library.rows(files, episodes: episodes)
            selection.formIntersection(rows.map(\.id))
            // Looks into the folders again
            let rows = rows, names = await Task.detached { rows.compactMap(\.renaming) }.value
            guard !Task.isCancelled else { return ended(folders) }
            renamings = names
            copies = Library.detailsToCopy(rows)
            step = nil
        }
    }

    /// Stopped by hand, or replaced by another folder
    private func ended(_ old: [URL]) {
        guard task?.isCancelled == true, folders == old, step != nil else { return }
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
            add("Without a TMDB key, only gaps between the episodes are shown as missing.")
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
                add("\(error.localizedDescription) Only gaps between the episodes are shown as missing.")
                return found
            }
        }
        if !unknown.isEmpty { add("Not clearly found on TMDB, so only gaps are shown as missing: \(unknown.prefix(5).joined(separator: ", "))\(unknown.count > 5 ? " and \(unknown.count - 5) more" : "").") }
        return found
    }

    private func add(_ text: String) { note = [note, text].compactMap { $0 }.joined(separator: "\n") }

    // MARK: Actions

    /// Adds them to the queue, where they can be checked before starting
    func convert(episodes: Bool) {
        guard let queue else { return }
        queue.add(withoutMP4(episodes: episodes, scope).compactMap(\.file?.url))
        queue.tab = .convert
    }
    func withoutMP4(episodes: Bool, _ ids: Set<Library.Row.ID>? = nil) -> [Library.Row] { rows.filter { $0.needsMP4 && $0.isEpisode == episodes && ids?.contains($0.id) ?? true } }

    /// The IDs of the rows are the paths of the files
    func renamings(_ ids: Set<Library.Row.ID>?) -> [Renaming] { renamings.filter { ids?.contains($0.id.path) ?? true } }
    func copies(_ ids: Set<Library.Row.ID>?) -> [DetailsCopy] {
        guard let ids else { return copies }
        return copies.filter { ids.contains($0.mkv.path) || ids.contains($0.mp4.path) }
    }

    func rename(_ chosen: [Renaming]) { move(chosen, isUndo: false) }
    func undoRenaming() { move(renamed.reversed().map(\.reversed), isUndo: true) }
    private func move(_ all: [Renaming], isUndo: Bool) {
        guard step == nil, !all.isEmpty else { return }
        // Not a file that is being converted or updated right now
        let busy = Set(queue?.items.filter(\.isWorking).map(\.url.path) ?? []), free = all.filter { !busy.contains($0.file.from.path) }
        (step, note) = (.renaming, nil)
        // Not stopped halfway
        Task {
            let result = await Task.detached { Renaming.run(free) }.value
            await DamageCheck.shared.move(result.done.flatMap { [$0.file] + $0.others })
            for item in result.done { queue?.renamed(item.file) }
            renamed = isUndo ? [] : result.done
            let errors = result.errors + (free.count < all.count ? ["\(all.count - free.count) left out, because the queue is working on them."] : [])
            step = nil
            guard isOpen else { return }
            read(note: (["\(result.done.count) file\(result.done.count == 1 ? "" : "s") renamed."] + errors).joined(separator: "\n"))
        }
    }

    /// Title, description, cover and so on from the MP4s to their MKVs, one after the other
    func copyDetails(_ chosen: [DetailsCopy], linksOrigin: Bool, addsChecksums: Bool) {
        guard step == nil, !chosen.isEmpty else { return }
        let folders = folders
        (step, note, progress) = (.copying, nil, .init(step: "Starting"))
        task = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying details")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            var done = 0, errors: [String] = []
            let start = Date.now
            // Reading for the checksums takes nearly all of the time
            func weight(_ item: DetailsCopy) -> Double { 5e7 + (addsChecksums && item.needsChecksums ? Double(item.bytes) : 0) }
            let total = chosen.reduce(0) { $0 + weight($1) }
            var before = 0.0
            for (n, item) in chosen.enumerated() where !Task.isCancelled {
                let step = "\(n + 1) of \(chosen.count)", name = item.mkv.lastPathComponent, first = before, share = weight(item)
                before += share
                progress = .timed(step, name, first / total, since: start)
                // The queue may be converting or updating one of them right now
                let busy = queue?.items.contains { $0.isWorking && [item.mkv, item.mp4, $0.replaces].contains($0.url) } == true
                if busy { errors.append("\(item.mkv.lastPathComponent): the queue is working on it."); continue }
                do {
                    try await item.run(linksOrigin: linksOrigin, addsChecksums: addsChecksums) { value in
                        Task { @MainActor in if self.step == .copying, self.progress.step == step { self.progress = .timed(step, name, (first + value * share) / total, since: start) } }
                    }
                    done += 1
                } catch {
                    if !Task.isCancelled { errors.append("\(item.mkv.lastPathComponent): \(error.localizedDescription)") }
                }
            }
            let isStopped = Task.isCancelled
            guard self.folders == folders, step == .copying else { return }
            step = nil
            read(note: (["\(isStopped ? "Stopped. " : "")\(done) MKV\(done == 1 ? "" : "s") updated."] + errors.prefix(10) + (errors.count > 10 ? ["\(errors.count - 10) more problems"] : [])).joined(separator: "\n"))
        }
    }

    /// All that can be looked up, or only some of them
    func reloadable(_ ids: Set<Library.Row.ID>? = nil) -> [Library.Row] {
        let hasTool = queue?.tools.mkvToolNix?.works == true
        return rows.filter { row in row.canReload && (ids?.contains(row.id) ?? true) && (hasTool || row.file.map { Metadata.isSupported($0.url) } == true) }
    }
    /// Compares the files with TMDB. Nothing is written until the list is confirmed.
    func findDetails(_ ids: Set<Library.Row.ID>? = nil) {
        let chosen = reloadable(ids)
        guard step == nil, let queue, !chosen.isEmpty else { return }
        guard Preferences.tmdbKey != nil else { note = "Reloading details needs a free TMDB key, which can be entered in Settings."; return }
        let folders = folders
        (step, note, done, total, reloads) = (.looking, nil, 0, chosen.count, [])
        task = Task {
            (toLookUp, foundItems) = (Array(chosen.enumerated()), [:])
            async let a: Void = lookUp(queue), b: Void = lookUp(queue), c: Void = lookUp(queue)
            _ = await (a, b, c)
            guard self.folders == folders, step == .looking else { return }
            step = nil
            if Task.isCancelled { note = "Stopped. Nothing was changed."; return }
            reloads = foundItems.sorted { $0.key < $1.key }.map(\.value).filter(\.isUseful)
            if reloads.isEmpty { note = "Nothing is missing or different in \(chosen.count == 1 ? "this file" : "these \(chosen.count) files")." } else { isReloading = true }
        }
    }
    @ObservationIgnored private var toLookUp: [(offset: Int, element: Library.Row)] = []
    @ObservationIgnored private var foundItems: [Int: DetailsReload.Item] = [:]
    private func lookUp(_ queue: QueueModel) async {
        while !Task.isCancelled, !toLookUp.isEmpty {
            let (n, row) = toLookUp.removeFirst(), item = await item(row, queue)
            guard !Task.isCancelled else { return }
            foundItems[n] = item
            done += 1
        }
    }
    private func item(_ row: Library.Row, _ queue: QueueModel) async -> DetailsReload.Item? {
        guard let url = row.file?.url else { return nil }
        do {
            let info = try await MediaInfo.read(url), settings = Metadata.known(info).settings
            // A private video could have the same name as a movie
            if settings.kind == .movie, settings.year.isEmpty, settings.tmdbID == nil { return .init(url: url, rows: [], note: "Not looked up, because the year is missing.") }
            let found = await queue.reload(info, settings)
            // Only what TMDB found, because the rest is a guess from the name of the file
            guard found.problem == nil else { return .init(url: url, rows: [], note: found.tmdbID == nil ? "Not clearly found on TMDB. “Show Info” and “Reload Details…” let you choose it." : found.problem) }
            let isUnsure = row.reloadWarning != nil && !(found.rows.isEmpty && found.poster.isEmpty)
            return .init(url: url, rows: found.rows, poster: found.poster, note: isUnsure ? row.reloadWarning : nil, isUnsure: isUnsure)
        } catch { return .init(url: url, rows: [], note: error.localizedDescription) }
    }

    /// Writes the chosen details, one file after the other
    func writeDetails(_ items: [DetailsReload.Item], covers: Bool) {
        guard step == nil, let queue else { return }
        func poster(_ item: DetailsReload.Item) -> String { covers && !item.isUnsure ? item.poster : "" }
        let chosen = items.filter { !$0.chosen.isEmpty || !poster($0).isEmpty }, folders = folders
        guard !chosen.isEmpty else { return }
        (step, note, progress) = (.writing, nil, .init(step: "Starting"))
        task = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Writing details")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            var done = 0, errors: [String] = []
            let start = Date.now
            for (n, item) in chosen.enumerated() where !Task.isCancelled {
                let name = item.url.lastPathComponent
                progress = .timed("\(n + 1) of \(chosen.count)", name, Double(n) / Double(chosen.count), since: start)
                if queue.items.contains(where: { $0.isWorking && [$0.url, $0.replaces].contains(item.url) }) { errors.append("\(name): the queue is working on it."); continue }
                do {
                    let path = poster(item), picture = path.isEmpty ? nil : try await queue.poster(path)
                    // Not stopped in the middle of a file
                    try await Task { try await DetailsReload.write(item.chosen, poster: picture, to: item.url) }.value
                    done += 1
                } catch { if !Task.isCancelled { errors.append("\(name): \(error.localizedDescription)") } }
            }
            let isStopped = Task.isCancelled
            guard self.folders == folders, step == .writing else { return }
            step = nil
            read(note: (["\(isStopped ? "Stopped. " : "")\(done) file\(done == 1 ? "" : "s") updated."] + errors.prefix(10) + (errors.count > 10 ? ["\(errors.count - 10) more problems"] : [])).joined(separator: "\n"))
        }
    }

    /// A file was replaced. When something is going on, it is seen the next time.
    func repaired() { if isOpen, step == nil { read() } }

    /// Files that may be the origin or a backup of this one
    func candidates(for url: URL) -> [URL] { Library.related(files, to: url) }

    /// Completely checked files are left out for this long, so that a stopped check goes on where it was
    static let pause = 14
    /// Reads samples or everything, and compares it with the last time
    func checkDamage(full: Bool, only ids: Set<Library.Row.ID>? = nil) {
        guard step == nil else { return }
        let folders = folders
        var urls = rows.filter { ids?.contains($0.id) ?? true }.compactMap(\.file?.url)
        (step, note, progress) = (.checking, nil, .init(step: "Starting"))
        task = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Checking files")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            await Notifications.allow()
            var recent = 0
            if full, ids == nil {
                let checked = await DamageCheck.shared.checked(urls, since: .now - Double(Self.pause) * 86400)
                recent = checked.count
                urls = await DamageCheck.shared.sorted(urls.filter { !checked.contains($0) })
            }
            let sizes = urls.map { url in Double(rows.first { $0.file?.url == url }?.bytes ?? 0) }
            let work = full ? sizes : sizes.map { _ in 1 }, all = max(1, work.reduce(0, +)), start = Date.now
            var before = 0.0, counts: [DamageCheck.Result: Int] = [:], failed: [String] = []
            for (n, url) in urls.enumerated() where !Task.isCancelled {
                let done = before, name = url.lastPathComponent
                @MainActor func show(_ now: Double) {
                    guard step == .checking else { return }
                    let fraction = (done + now) / all, time = Date.now.timeIntervalSince(start)
                    progress = .init(step: "\(n + 1) of \(urls.count)", detail: name, fraction: fraction, secondsLeft: time > 5 && fraction > 0.001 ? time * (1 - fraction) / fraction : nil)
                }
                show(0)
                do {
                    let result = try await DamageCheck.shared.check(url, full: full) { bytes in
                        if full { Task { @MainActor in if done == before { show(Double(bytes)) } } }
                    }
                    counts[result, default: 0] += 1
                    mark(url, result == .damaged ? "Damaged: the content changed since the last check, although nobody edited the file"
                        : result == .contentDamaged ? "Damaged or changed by another program: picture or sound does not fit the checksums in the file" : nil)
                } catch {
                    if Task.isCancelled { break }
                    failed.append(name)
                    mark(url, "Could not be read for the damage check: \(error.localizedDescription)")
                }
                before += work[n]
            }
            await DamageCheck.shared.save()
            // Closed or replaced by another folder
            guard self.folders == folders, step == .checking else { return }
            step = nil
            let parts = [(DamageCheck.Result.damaged, "damaged"), (.contentDamaged, "with wrong picture or sound"), (.same, "unchanged"), (.contentSame, "with the right checksums inside"), (.changed, "edited since the last check"), (.new, "checked for the first time")]
            var text = parts.compactMap { result, word in counts[result].map { "\($0) \(word)" } }
            if !failed.isEmpty { text.append("\(failed.count) could not be read") }
            if recent > 0 { text.append("\(recent) left out, because they were completely checked in the last \(Self.pause) days") }
            let summary = text.isEmpty ? "Nothing was checked" : text.joined(separator: ", ")
            note = (Task.isCancelled ? "Stopped. " : "") + (full ? "Full check: " : "Quick check: ") + summary + "."
            let bad = counts.reduce(failed.count) { $0 + ($1.key.isDamage ? $1.value : 0) }
            if bad > 0 { filter = .problems }
            if !Task.isCancelled { Notifications.send(bad > 0 ? "Files with problems found" : "Files checked", summary) }
        }
    }

    private func mark(_ url: URL, _ text: String?) {
        guard let i = files.firstIndex(where: { $0.url == url }), files[i].damage != text else { return }
        files[i].damage = text
        rows = Library.rows(files, episodes: episodes)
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
