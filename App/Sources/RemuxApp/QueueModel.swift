import AppKit
import Observation
import RemuxCore
import UniformTypeIdentifiers
import UserNotifications

@MainActor @Observable
final class QueueItem: Identifiable {
    enum State: Equatable { case reading, ready, running, done(ConversionResult), failed(String), unreadable(String), updated(URL) }

    let id = UUID()
    let url: URL
    var info: MediaInfo?
    var settings = JobSettings()
    /// Chosen folder, not used while saving next to the original
    var outputFolder: URL
    var state = State.reading
    var progress = ConversionProgress(step: "")
    /// The MP4 of an earlier conversion, which is not replaced
    var existing: URL?
    /// Settings and folder that `existing` belongs to
    @ObservationIgnored var target: Target?
    @ObservationIgnored var search: Task<Void, Never>?
    struct Target: Equatable { let settings: JobSettings, folder: URL, useSeasonFolders: Bool }

    /// Reading all of the copy back from the other drive
    enum FullCheck: Equatable {
        case waiting, running, same, different, failed(String)
        var isProblem: Bool { switch self { case .different, .failed: true; default: false } }
    }
    var fullCheck: FullCheck?
    var isWorking: Bool { state == .running || fullCheck == .running }
    /// Movie or series on TMDB
    var tmdbID: Int? { get { settings.tmdbID } set { settings.tmdbID = newValue } }
    /// The one that was in the file
    @ObservationIgnored var storedTMDB = ""
    /// Last answer from TMDB, nil before the first search
    var found: TMDB.Details?
    var lookUpMessage: String?
    /// Files with the same key belong to the same series
    var seriesKey = ""
    /// Series name that was not typed by hand
    var automaticSeries = ""
    /// Number of other episodes that got the series chosen here
    var sharedWith = 0
    /// Offered after an update
    var renaming: Renaming?
    /// Episodes that fit the length clearly better than the chosen one
    var fittingEpisodes: [Int] = []
    var hasWrongEpisode: Bool { state == .ready && !fittingEpisodes.isEmpty }
    /// Number of other files that got the audio languages chosen here
    var audioSharedWith: Int?
    var lookUp: Task<Void, Never>?
    var isLookingUp = false
    /// Read when the file is shown
    var dolbyLayer: DolbyLayer?
    /// Sizes of audio tracks, measured when the file is shown
    var audioSizes: [Int: AudioSize.Measured] = [:]
    /// Tracks with checked subtitles, which are used for converting
    var checkedTracks: Set<Int> = []
    /// Set while subtitles are read for the editor
    var checkProgress: ConversionProgress?
    var checkError: String?
    var isEditingSubtitles = false
    var checkTask: Task<Void, Never>?
    let store: SubtitleStore

    init(url: URL) {
        self.url = url
        outputFolder = url.deletingLastPathComponent()
        store = SubtitleStore(video: url)
    }

    /// Not converted while its subtitles are read or edited
    var isBusyWithSubtitles: Bool { checkProgress != nil || isEditingSubtitles }
    var subtitlesToCheck: [SubtitleTrack] { info?.subtitles.filter { settings.subtitles.contains($0.id) } ?? [] }
    /// Finished files are left alone, or they would have to be converted again
    var canBeFilled: Bool { if case .failed = state { true } else { state == .ready } }

    private static let foundFields: [(WritableKeyPath<JobSettings, String>, WritableKeyPath<TMDB.Details, String>)] = [
        (\.episodeTitle, \.episodeTitle), (\.description, \.description), (\.date, \.date), (\.genre, \.genre), (\.network, \.network),
    ]

    /// Anything typed or removed by hand is kept
    func fill(_ details: TMDB.Details, message: String? = nil) {
        lookUpMessage = message ?? (details.description.isEmpty ? "No description found on TMDB." : nil)
        var new = settings
        for (field, value) in Self.foundFields where settings[keyPath: field] == found?[keyPath: value] ?? "" {
            new[keyPath: field] = details[keyPath: value]
        }
        found = details
        settings = new
    }
    /// What the MKV says about itself. TMDB only adds what is missing.
    @ObservationIgnored private(set) var inMKV: TMDB.Details?
    func useDetailsInMKV() {
        var details = TMDB.Details()
        for (field, value) in Self.foundFields { details[keyPath: value] = settings[keyPath: field] }
        inMKV = details
        usesCover = info?.hasCover == true
    }
    /// The cover in the MKV goes into the MP4, instead of the poster from TMDB
    private(set) var usesCover = false

    /// The details belong to something else now
    func dropFound() {
        lookUpMessage = nil
        var new = settings
        for old in [found, inMKV].compactMap({ $0 }) {
            for (field, value) in Self.foundFields where settings[keyPath: field] == old[keyPath: value] { new[keyPath: field] = "" }
        }
        (found, inMKV, usesCover) = (nil, nil, false)
        guard new != settings else { return }
        settings = new
    }

    /// Wrong audio names of a finished MP4
    var nameChanges: [AudioNames.Change] = []
    /// A finished MP4 has track names that some players don't show yet
    var needsTrackNames = false
    /// The right chapters of a finished MP4, when its chapter track is broken
    var chapters: [ChapterRepair.Chapter]?
    /// Settings as they are stored in the MP4
    var stored: JobSettings?
    var tagChanges: [Metadata.Change] {
        guard let info, let stored else { return [] }
        return Metadata.changes(for: info, settings: settings, base: stored)
    }
    var hasUpdates: Bool { !nameChanges.isEmpty || needsTrackNames || chapters != nil || !tagChanges.isEmpty || needsPoster || needsChecksums }
    /// MP4s can be updated instead of converted
    var canUpdate: Bool { stored != nil }
    var onlyUpdates = false
    /// The switch for all files
    var addsPoster = false
    /// A picture that is already in the file is kept
    var needsPoster: Bool { addsPoster && (usesCover || found?.poster.isEmpty == false) && !(onlyUpdates && info?.hasCover == true) }
    /// The switch for all files. New MP4s always get them.
    var addsChecksums = false
    var hasChecksums: Bool { info.map(ContentHash.isComplete) ?? false }
    var needsChecksums: Bool { onlyUpdates && addsChecksums && info != nil && !hasChecksums }
    /// Why the MP4 was made without the poster
    var posterError: String?
    /// The damaged MP4 whose place the new one takes
    var replaces: URL?
    /// The cover of the damaged MP4
    @ObservationIgnored var oldCover: Poster?
    /// A track of the damaged MP4 was not found in the original
    var isMissingTracks = false
    /// Ripped to be converted, without pressing Start
    var convertsByItself = false
    var isReady: Bool { state == .ready && (onlyUpdates ? hasUpdates : problem == nil && existing == nil) }
    /// Why it is not converted
    var problem: String? { info?.videoProblem ?? settings.problem }
    /// Nothing the user enters can change this
    var isSkipped: Bool { state == .ready && !onlyUpdates && info?.videoProblem != nil }
    var isOriginalRemoved: Bool { if case .done(let result) = state { result.original.isRemoved } else { false } }
    /// A change would drop the check of the copy
    var isEditable: Bool { info != nil && !isWorking && fullCheck != .waiting && !isOriginalRemoved }
    var name: String {
        info == nil || onlyUpdates || settings.problem != nil ? url.lastPathComponent : String(settings.fileName.dropLast(4))
    }
}

@MainActor @Observable
final class QueueModel {
    var items: [QueueItem] = []
    var selection: QueueItem.ID?
    enum Tab { case convert, rip, info }
    var tab = Tab.convert { didSet { if tab == .rip { disc.open() } else { disc.close() } } }
    private(set) var isRunning = false
    /// False while only files that convert by themselves are worked on
    private var runsAll = false
    let disc = DiscModel()
    let info = InfoModel()
    let tools = ToolsModel()
    let updates = UpdateModel()
    let repair = RepairModel()
    let reload = ReloadModel()
    /// Applies to all files
    var replaceExisting = Preferences.replaceExisting { didSet { Preferences.replaceExisting = replaceExisting } }
    /// Applies to all files
    var saveNextToOriginal = Preferences.saveNextToOriginal {
        didSet {
            Preferences.saveNextToOriginal = saveNextToOriginal
            // The folder may have been the reason for an error. Finished files stay finished.
            for item in items { if case .failed = item.state { item.state = .ready } }
        }
    }
    /// Applies to all files
    var useSeasonFolders = Preferences.useSeasonFolders { didSet { Preferences.useSeasonFolders = useSeasonFolders } }
    /// Applies to all files
    var addsChecksumsToMKVs = Preferences.addsChecksumsToMKVs { didSet { Preferences.addsChecksumsToMKVs = addsChecksumsToMKVs } }
    /// Applies to all files
    var addsPoster = Preferences.addsPoster {
        didSet {
            Preferences.addsPoster = addsPoster
            for item in items {
                item.addsPoster = addsPoster
                if case .updated = item.state, item.needsPoster { item.state = .ready }
                // Complete MP4s were not looked up before
                if addsPoster, item.info != nil, item.found == nil, item.canBeFilled { lookUp(item) }
            }
        }
    }
    /// Applies to all files
    var addsChecksums = Preferences.addsChecksums {
        didSet {
            Preferences.addsChecksums = addsChecksums
            for item in items {
                item.addsChecksums = addsChecksums
                if case .updated = item.state, item.needsChecksums { item.state = .ready }
            }
        }
    }
    @ObservationIgnored private var posters: [String: Task<Poster, Error>] = [:]
    /// Episodes of a series load it only once
    private func poster(for item: QueueItem) async throws -> Poster? {
        if item.replaces != nil { return item.oldCover }
        guard item.needsPoster else { return nil }
        if item.usesCover, let cover = try? await Poster.inside(item.url) { return cover }
        guard let path = item.found?.poster, !path.isEmpty else { return nil }
        return try await poster(path)
    }
    /// A small one for the library. Nil when TMDB has none.
    func smallPoster(_ tile: Library.Tile) async throws -> Poster? {
        guard let key = Preferences.tmdbKey else { return nil }
        var id = tile.tmdbID
        if id == nil, let title = tile.title { id = try await match(title, tile.isShow ? .tvShow : .movie, key: key)?.id }
        guard let id else { return nil }
        let path = try await tile.isShow ? seriesDetails(id, key: key).poster : TMDB(key: key).movie(id).poster
        return path.isEmpty ? nil : try await Poster.load(path, width: 342)
    }
    func poster(_ path: String) async throws -> Poster {
        let loading = posters[path] ?? Task { try await Poster.load(path) }
        posters[path] = loading
        do { return try await loading.value } catch { posters[path] = nil; throw error }
    }
    private var task: Task<Void, Never>?

    var selected: QueueItem? { items.first { $0.id == selection } }
    var hasWork: Bool { items.contains { $0.isReady || $0.fullCheck == .waiting } }
    var isConverting: Bool { items.contains { $0.state == .running } }
    var canStart: Bool { hasWork && !(isRunning && (runsAll || !items.contains { $0.isReady && !$0.convertsByItself })) }

    init() {
        disc.queue = self
        tools.onRepaired = { [weak self] tools in
            if tools.ffmpeg?.works == true { self?.readAgain() }
            if tools.makeMKV.works { self?.disc.makeMKVFound() }
        }
        watch()
        watchLengths()
        info.library.queue = self
        repair.queue = self
        reload.queue = self
    }

    // MARK: Files that were converted before

    /// Called again whenever something changes that decides about the name or the folder of an MP4
    private func watch() {
        let targets = withObservationTracking { items.map { ($0, target(of: $0)) } } onChange: { [weak self] in
            Task { @MainActor in self?.watch() }
        }
        for (item, target) in targets where item.target != target { find(target, for: item) }
    }

    /// Nil when it doesn't matter whether the MP4 exists
    private func target(of item: QueueItem) -> QueueItem.Target? {
        guard item.state == .ready, !item.onlyUpdates, item.problem == nil, !replaceExisting, item.replaces == nil else { return nil }
        return .init(settings: item.settings, folder: folder(for: item), useSeasonFolders: useSeasonFolders)
    }

    private func find(_ target: QueueItem.Target?, for item: QueueItem) {
        // While typing, the last result stays until the next one is there
        let isTyping = item.target != nil
        item.target = target
        item.search?.cancel()
        item.search = nil
        guard let target else {
            if item.existing != nil { item.existing = nil }
            return
        }
        item.search = Task {
            if isTyping { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            // Network drives can be slow
            let url = item.url
            let file = await Task.detached { Converter.existing(url, target.settings, in: target.folder, useSeasonFolders: target.useSeasonFolders) }.value
            if !Task.isCancelled, item.target == target, item.existing != file { item.existing = file }
        }
    }

    /// The MP4 may have been deleted in the Finder
    func findDeleted() {
        for item in items where item.existing != nil { find(item.target, for: item) }
    }

    // MARK: Adding files

    func add(_ urls: [URL]) {
        Task {
            // Searching a folder on a network drive can take a while
            for url in await Task.detached(operation: { urls.flatMap(VideoFiles.find) }).value
            where !items.contains(where: { $0.url == url }) {
                let item = QueueItem(url: url)
                items.append(item)
                if selection == nil { selection = item.id }
                toRead.append(item)
            }
            await startReaders()
        }
    }

    private func startReaders() async {
        while readers < 4, !toRead.isEmpty {
            readers += 1
            Task {
                while !toRead.isEmpty {
                    let item = toRead.removeFirst()
                    await read(item)
                }
                readers -= 1
            }
            await Task.yield()
        }
    }

    /// Puts the MKV of a damaged MP4 into the queue, with the details and tracks of the MP4
    func convertAgain(_ damaged: URL, from original: URL) async throws {
        let url = original.standardizedFileURL
        if let old = items.first(where: { $0.url == url }) {
            guard !old.isWorking, old.fullCheck != .waiting else { throw RemuxError("The queue is working on this MKV. Try again when it is finished.") }
            remove(old)
        }
        async let one = MediaInfo.read(damaged), two = MediaInfo.read(url)
        let (mp4, mkv) = try await (one, two)
        if let problem = mkv.videoProblem { throw RemuxError(problem) }
        let cover = mp4.hasCover ? try? await Poster.inside(damaged) : nil, item = QueueItem(url: url), same = Repair.settings(of: mp4, for: mkv)
        (item.info, item.settings, item.replaces, item.oldCover, item.isMissingTracks) = (mkv, same.settings, damaged, cover, !same.isComplete)
        item.checkedTracks = Set(mkv.subtitles.map(\.id).filter { item.store.load(track: $0) != nil })
        item.outputFolder = damaged.deletingLastPathComponent()
        item.state = .ready
        items.append(item)
        selection = item.id
        tab = .convert
    }

    /// Files that could not be read while ffmpeg was missing
    private func readAgain() {
        for item in items { if case .unreadable = item.state { item.state = .reading; toRead.append(item) } }
        Task { await startReaders() }
    }

    /// Adds a ripped file with the names that were chosen for it
    func addRipped(_ url: URL, _ settings: JobSettings, tmdbID: Int?, languages: Set<String>) {
        ripped[Self.key(url)] = (settings, tmdbID, languages)
        add([url])
    }
    /// The same file can have several URLs
    private static func key(_ url: URL) -> String { url.resolvingSymlinksInPath().path }
    private var ripped: [String: (settings: JobSettings, tmdbID: Int?, languages: Set<String>)] = [:]
    private var toRead: [QueueItem] = []
    private var readers = 0

    private func read(_ item: QueueItem) async {
        do {
            let info = try await MediaInfo.read(item.url)
            let isFinished = Metadata.isSupported(item.url), known = Metadata.known(info)
            item.stored = isFinished ? Metadata.settings(of: info) : nil
            item.settings = known.settings
            item.storedTMDB = known.settings.tmdb
            Preferences.applyDefaults(to: &item.settings)
            let rip = ripped.removeValue(forKey: Self.key(item.url))
            if let rip {
                for field in [\JobSettings.title, \.year, \.edition, \.quality, \.series, \.episodeTitle] { item.settings[keyPath: field] = rip.settings[keyPath: field] }
                (item.settings.kind, item.settings.season, item.settings.episode) = (rip.settings.kind, rip.settings.season, rip.settings.episode)
                item.settings.extraAudio = info.tracks(in: rip.languages, besides: item.settings.audioTrack)
            }
            let series = item.settings.series.trimmingCharacters(in: .whitespaces).lowercased()
            // Without a name in the files, those of one folder belong together
            item.seriesKey = series.isEmpty ? item.url.deletingLastPathComponent().path : series
            item.automaticSeries = item.settings.series
            if item.settings.kind == .tvShow, isFinished || !known.hasDetails, let chosen = chosenSeries[item.seriesKey] { use(chosen, for: item) }
            if let id = rip?.tmdbID { item.tmdbID = id }
            item.checkedTracks = Set(info.subtitles.map(\.id).filter { item.store.load(track: $0) != nil })
            item.nameChanges = AudioNames.changes(for: info)
            item.chapters = await ChapterRepair.needed(for: item.url)
            item.needsTrackNames = await Metadata.needsTrackNames(item.url)
            item.onlyUpdates = isFinished
            item.addsPoster = addsPoster
            item.addsChecksums = addsChecksums
            item.info = info
            if !isFinished, known.hasDetails { item.useDetailsInMKV() }
            item.outputFolder = Preferences.outputFolder(for: item.settings.kind) ?? item.outputFolder
            item.state = .ready
            lookUp(item)
            if rip != nil {
                item.convertsByItself = true
                run()
            }
        } catch { item.state = .unreadable(error.localizedDescription) }
    }

    func setOnlyUpdates(_ on: Bool, for item: QueueItem) {
        item.onlyUpdates = on
        edited(item)
        lookUp(item)
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = Self.videoTypes + [.folder]
        if panel.runModal() == .OK { add(panel.urls) }
    }
    static let videoTypes = ["mkv", "m2ts", "mp4", "m4v", "mov"].compactMap { UTType(filenameExtension: $0) }

    /// Opens an MP4 in the queue, where its details can be added
    func showInQueue(_ file: URL) {
        let url = file.standardizedFileURL
        if let item = items.first(where: { $0.url == url }) { selection = item.id } else {
            selection = nil  // the new file is selected
            add([url])
        }
        tab = .convert
    }

    /// One file, or two next to each other
    func showInfo(_ files: [URL]) {
        info.show(files)
        // More of them as a list
        if files.count > 2, files.allSatisfy({ !$0.hasDirectoryPath }) {
            info.closeFiles()
            info.library.open(files)
        }
        tab = .info
    }

    // MARK: Editing

    func setKind(_ kind: MediaKind, for item: QueueItem) {
        guard item.settings.kind != kind else { return }
        // Keep what was already typed or recognized
        if kind == .tvShow, item.settings.series.isEmpty { item.settings.series = item.settings.title }
        if kind == .movie, item.settings.title.isEmpty { item.settings.title = item.settings.series }
        item.settings.kind = kind
        item.outputFolder = Preferences.outputFolder(for: kind) ?? item.outputFolder
        item.dropFound()
        item.tmdbID = nil
        edited(item)
        lookUp(item)
    }

    func folder(for item: QueueItem) -> URL {
        saveNextToOriginal ? item.url.deletingLastPathComponent() : item.outputFolder
    }

    /// Such as "Show (2015)/Season 01", empty when no folder is added
    func seasonFolder(for item: QueueItem) -> String {
        guard useSeasonFolders else { return "" }
        return SeasonFolder.path(for: item.settings, in: folder(for: item)).filter { $0 != ".." }.joined(separator: "/")
    }

    func chooseFolder(for item: QueueItem) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = item.outputFolder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        item.outputFolder = url
        Preferences.setOutputFolder(url, for: item.settings.kind)
        edited(item)
    }

    /// A finished or failed file can be converted again after a change
    func edited(_ item: QueueItem) {
        switch item.state {
        case .done where item.isOriginalRemoved: break
        case .done, .failed: item.state = .ready
        case .updated: item.state = .ready
        default: break
        }
    }

    func readDolbyLayer(of item: QueueItem) async {
        guard let info = item.info, item.dolbyLayer == nil, !item.isWorking, let layer = try? await DolbyLayer.read(info) else { return }
        item.dolbyLayer = layer
    }

    /// For the sizes next to the formats. Without them everything else still works, so errors are not shown.
    func measureAudio(of item: QueueItem) async {
        guard let info = item.info, !item.isWorking else { return }
        let missing = item.settings.audioTracks.filter { item.audioSizes[$0] == nil }
        guard !missing.isEmpty, let found = try? await AudioSize.measure(info, tracks: missing) else { return }
        item.audioSizes.merge(found) { _, new in new }
    }

    // MARK: Audio tracks of several files

    func othersForAudio(_ item: QueueItem) -> [QueueItem] {
        items.filter { $0.id != item.id && $0.canBeFilled && !$0.onlyUpdates && $0.replaces == nil && ($0.info?.audio.count ?? 0) > 1 }
    }
    private func extraAudio(of item: QueueItem, in other: QueueItem) -> Set<Int> {
        let extra = item.info?.audio.filter { item.settings.audioTracks.dropFirst().contains($0.id) } ?? []
        return other.info?.tracks(like: extra, besides: other.settings.audioTrack) ?? []
    }
    /// Files without these languages keep only their main track
    func useAudio(of item: QueueItem) {
        var count = 0
        for other in othersForAudio(item) {
            other.settings.extraAudio = extraAudio(of: item, in: other)
            if !other.settings.extraAudio.isEmpty { count += 1 }
        }
        item.audioSharedWith = count
    }

    func itemsBelow(_ item: QueueItem) -> [QueueItem] {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return [] }
        return items[(i + 1)...].filter { $0.state == .ready && !$0.onlyUpdates && $0.replaces == nil }
    }

    /// Season sets: same series, season and folder for all files below, episodes counted up
    func continueSeries(from item: QueueItem) {
        for (n, next) in itemsBelow(item).enumerated() {
            next.settings.kind = .tvShow
            next.settings.series = item.settings.series
            next.settings.season = item.settings.season
            let episode = item.settings.episode + n + 1
            next.dropFound()
            if next.settings.episode != episode { next.settings.episodeTitle = "" }
            next.settings.episode = episode
            let isTrueHD = next.info?.audio.first { $0.id == next.settings.audioTrack }?.isTrueHD == true
            next.settings.audioFormat = item.settings.audioFormat == .trueHD && !isTrueHD ? .alac : item.settings.audioFormat
            next.settings.keepsTrueHD = item.settings.keepsTrueHD
            next.settings.keepsDolbyVision = item.settings.keepsDolbyVision
            next.settings.extraAudio = extraAudio(of: item, in: next)
            next.outputFolder = item.outputFolder
            next.tmdbID = item.tmdbID
            lookUp(next)
        }
    }

    // MARK: Descriptions and episode titles from TMDB

    /// Series chosen by hand, also for files that are added later
    private var chosenSeries: [String: TMDB.Match] = [:]

    /// Uses the series for this file and all other episodes of it, except where another name was typed
    func chooseSeries(_ match: TMDB.Match, for item: QueueItem) {
        use(match, for: item)
        lookUp(item)
        chosenSeries[item.seriesKey] = match
        let others = items.filter {
            $0.id != item.id && $0.seriesKey == item.seriesKey && $0.settings.kind == .tvShow && $0.canBeFilled && $0.settings.series == $0.automaticSeries
        }
        for other in others {
            use(match, for: other)
            edited(other)
            lookUp(other)
        }
        item.sharedWith = others.count
    }

    private func use(_ match: TMDB.Match, for item: QueueItem) {
        item.dropFound()
        item.settings.series = match.title + (match.year.isEmpty ? "" : " (\(match.year))")
        item.automaticSeries = item.settings.series
        item.tmdbID = match.id
    }

    /// Files of the same series ask only once
    private var matches: [String: Task<TMDB.Match?, Error>] = [:]
    private var series: [Int: Task<TMDB.Details, Error>] = [:]

    private func seriesDetails(_ id: Int, key: String) async throws -> TMDB.Details {
        let search = series[id] ?? Task { try await TMDB(key: key).series(id) }
        series[id] = search
        do { return try await search.value } catch { series[id] = nil; throw error }
    }

    /// Seasons that were requested as a whole, kept until the queue is cleared or the app quits
    private var seasons: [String: Task<[Int: TMDB.Details], Error>] = [:]

    func seasonDetails(_ id: Int, _ season: Int, key: String) async throws -> [Int: TMDB.Details] {
        let name = "\(id)|\(season)"
        let search = seasons[name] ?? Task { try await TMDB(key: key).season(series: id, season: season) }
        seasons[name] = search
        do {
            let found = try await search.value
            if minutes[name] == nil { minutes[name] = found.mapValues(\.minutes) }
            return found
        } catch { seasons[name] = nil; throw error }
    }

    /// The whole season, because the lengths of the other episodes show whether the number is right
    private func episodeDetails(_ id: Int, _ s: JobSettings, key: String) async throws -> TMDB.Details {
        guard let details = try await seasonDetails(id, s.season, key: key)[s.episode] else {
            throw RemuxError("TMDB has no episode \(s.episode) in season \(s.season).")
        }
        return details
    }

    // MARK: Names of finished files

    /// The file has another name now, for example after the library list renamed it
    func renamed(_ file: Renaming.Move) {
        guard let i = items.firstIndex(where: { $0.url.path == file.from.path }), !items[i].isWorking else { return }
        let old = items[i], new = QueueItem(url: file.to.standardizedFileURL)
        old.checkTask?.cancel()
        old.lookUp?.cancel()
        toRead.removeAll { $0.id == old.id }
        items[i] = new
        if selection == old.id { selection = new.id }
        toRead.append(new)
        Task { await startReaders() }
    }

    /// Another name that fits the details of an updated MP4
    func findName(for item: QueueItem) async {
        let (url, settings) = (item.url, item.settings)
        item.renaming = await Task.detached { Renaming.suggestion(for: url, settings) }.value
    }

    func rename(_ item: QueueItem) {
        guard let renaming = item.renaming, !item.isWorking else { return }
        item.renaming = nil
        Task {
            let result = await Task.detached { Renaming.run([renaming]) }.value
            guard let done = result.done.first else { item.state = .failed(result.errors.joined(separator: " ")); return }
            await DamageCheck.shared.move([done.file] + done.others)
            renamed(done.file)
        }
    }

    // MARK: Files with the number of another episode

    /// Lengths of the episodes, by series and season
    private var minutes: [String: [Int: Int]] = [:]
    private struct Length: Equatable { let id: QueueItem.ID, season: String, number: Int, seconds: Double }

    /// Called again whenever a number or a length changes
    private func watchLengths() {
        let (files, minutes) = withObservationTracking {
            let files = items.compactMap { item -> Length? in
                guard item.settings.kind == .tvShow, item.settings.testSeconds == 0, let id = item.tmdbID, let info = item.info else { return nil }
                return Length(id: item.id, season: "\(id)|\(item.settings.season)", number: item.settings.episode, seconds: info.duration)
            }
            return (files, self.minutes)
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchLengths() }
        }
        guard files != lengths || minutes != comparedWith else { return }
        (lengths, comparedWith) = (files, minutes)
        var found: [QueueItem.ID: [Int]] = [:]
        for (season, all) in Dictionary(grouping: files, by: \.season) {
            for (file, numbers) in zip(all, EpisodeLengths.others(all.map { ($0.number, $0.seconds) }, minutes: minutes[season] ?? [:])) { found[file.id] = numbers }
        }
        for item in items where item.fittingEpisodes != found[item.id] ?? [] { item.fittingEpisodes = found[item.id] ?? [] }
    }
    @ObservationIgnored private var lengths: [Length] = []
    @ObservationIgnored private var comparedWith: [String: [Int: Int]] = [:]

    /// Title, description and date belong to the old number, even when they were in the file
    func useEpisode(_ number: Int, for item: QueueItem) {
        item.dropFound()
        var new = item.settings
        (new.episode, new.episodeTitle, new.description, new.date) = (number, "", "", "")
        item.settings = new
        edited(item)
        lookUp(item)
    }

    func match(_ name: String, _ kind: MediaKind, key: String) async throws -> TMDB.Match? {
        let id = "\(kind.rawValue)|\(name)|\(key)"
        let search = matches[id] ?? Task { try await TMDB(key: key).match(name, kind: kind) }
        matches[id] = search
        do { return try await search.value } catch { matches[id] = nil; throw error }
    }

    @discardableResult func lookUp(_ item: QueueItem) -> Task<Void, Never> {
        item.lookUp?.cancel()
        item.isLookingUp = true
        let task = Task {
            await findDetails(item)
            // A cancelled search was replaced by a new one
            if !Task.isCancelled { item.isLookingUp = false }
        }
        item.lookUp = task
        return task
    }

    func details(_ id: Int, _ s: JobSettings, key: String) async throws -> TMDB.Details {
        if s.kind == .movie { return try await TMDB(key: key).movie(id) }
        var details = try await seriesDetails(id, key: key)
        let episode = try await episodeDetails(id, s, key: key)
        (details.episodeTitle, details.description, details.date) = (episode.episodeTitle, episode.description, episode.date)
        return details
    }

    /// What TMDB says about a finished file, next to what is in it
    func reload(_ info: MediaInfo, _ settings: JobSettings) async -> (rows: [DetailsReload.Row], poster: String, tmdbID: Int?, problem: String?) {
        var s = settings, found = TMDB.Details(), id = s.tmdbID, problem: String?
        // Only what TMDB says
        (s.description, s.date, s.genre, s.network, s.tmdbID) = ("", "", "", "", nil)
        do {
            if let key = Preferences.tmdbKey, s.problem == nil {
                if id == nil { id = try await match(s.kind == .tvShow ? s.series : s.year.isEmpty ? s.title : "\(s.title) (\(s.year))", s.kind, key: key)?.id }
                if let id {
                    found = try await details(id, s, key: key)
                    s.tmdbID = id
                } else { problem = "Not found on TMDB. Choose it with the search next to the title." }
            } else { problem = s.problem.map { "\($0)." } ?? "TMDB needs a free API key, which can be entered in Settings. Without it, only what the file itself shows can be added." }
        } catch { problem = error.localizedDescription }
        if !found.episodeTitle.isEmpty { s.episodeTitle = found.episodeTitle }
        (s.description, s.date, s.genre, s.network) = (found.description, found.date, found.genre, found.network)
        return (DetailsReload.rows(for: info, s), info.hasCover ? "" : found.poster, s.tmdbID, problem)
    }

    /// Stores what TMDB knows in a ripped MKV, and the poster when it is turned on.
    /// Without TMDB, the names chosen for the disc are stored. Returns what went wrong with the rest.
    func addDetails(to file: URL, _ settings: JobSettings, tmdbID: Int?) async throws -> String? {
        var s = settings, picture: Poster?, problem: String?
        s.tmdbID = tmdbID
        if let key = Preferences.tmdbKey, let tmdbID {
            do {
                let found = try await details(tmdbID, s, key: key)
                (s.description, s.date, s.genre, s.network) = (found.description, found.date, found.genre, found.network)
                if s.episodeTitle.isEmpty { s.episodeTitle = found.episodeTitle }
                if addsPoster, !found.poster.isEmpty { picture = try await poster(found.poster) }
            } catch { problem = error.localizedDescription }
        }
        try Task.checkCancellation()
        try await MKVDetails.write(s, poster: picture, to: file)
        return problem
    }

    private func findDetails(_ item: QueueItem) async {
        // Everything comes from the damaged MP4
        guard item.replaces == nil, let key = Preferences.tmdbKey, item.settings.problem == nil else { return }
        let s = item.settings
        if item.onlyUpdates || item.inMKV != nil, item.tmdbID == nil || s.tmdb == item.storedTMDB {
            // Nothing is missing, or it could be a private video that only has the same name as a movie
            // Episodes are always looked up, because their length shows whether the number is right
            let isComplete = ![s.description, s.date, s.genre, s.tmdb].contains("") && (!addsPoster || item.info?.hasCover == true)
            if s.kind == .movie, isComplete || (item.onlyUpdates && s.year.isEmpty && s.tmdb.isEmpty) { return }
        }
        // Ignore the answer when something else was entered in the meantime
        func isCurrent() -> Bool {
            let now = item.settings
            return !Task.isCancelled && item.canBeFilled && now.kind == s.kind
                && (s.kind == .movie ? now.title == s.title && now.year == s.year : now.series == s.series && now.season == s.season && now.episode == s.episode)
        }
        do {
            var id = item.tmdbID
            if id == nil {
                let name = s.kind == .tvShow ? s.series : s.year.isEmpty ? s.title : "\(s.title) (\(s.year))"
                id = try await match(name, s.kind, key: key)?.id
            }
            guard isCurrent() else { return }
            guard let id else { item.fill(.init(), message: "Not found on TMDB. Choose it with the search next to the title."); return }
            item.tmdbID = id
            let details = try await details(id, s, key: key)
            if isCurrent(), item.tmdbID == id { item.fill(details) }
        } catch {
            if isCurrent() { item.fill(.init(), message: error.localizedDescription) }
        }
    }

    func remove(_ item: QueueItem) {
        guard !item.isWorking else { return }
        item.checkTask?.cancel()
        items.removeAll { $0.id == item.id }
        if selection == item.id { selection = items.first?.id }
    }

    /// Removes everything except the file that is being worked on. The files themselves are not touched.
    func clear() {
        toRead = []
        chosenSeries = [:]
        seasons = [:]
        minutes = [:]
        for item in items where !item.isWorking {
            item.checkTask?.cancel()
            item.lookUp?.cancel()
        }
        items.removeAll { !$0.isWorking }
        selection = items.first?.id
    }

    func removeFinished() {
        items.removeAll {
            switch $0.state {
            case .done: !$0.isWorking && $0.fullCheck != .waiting
            case .updated: true
            default: $0.existing != nil
            }
        }
        if selected == nil { selection = items.first?.id }
    }

    // MARK: Subtitles

    /// Opens the editor, reading the subtitles first where necessary
    func checkSubtitles(_ item: QueueItem, again: Bool = false) {
        guard let info = item.info, item.isEditable, item.checkProgress == nil else { return }
        let tracks = item.subtitlesToCheck.filter { again || !item.checkedTracks.contains($0.id) }
        item.checkError = nil
        if tracks.isEmpty { item.isEditingSubtitles = true; return }
        item.checkProgress = .init(step: "Starting")
        item.checkTask = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Reading subtitles")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                try await SubtitleReader.check(tracks, of: info, store: item.store) { progress in
                    Task { @MainActor in if item.checkProgress != nil { item.checkProgress = progress } }
                }
                item.checkedTracks.formUnion(tracks.map(\.id))
                // Only open the editor when the user is still looking at this file
                if selection == item.id { item.isEditingSubtitles = true }
            } catch is CancellationError {} catch { item.checkError = error.localizedDescription }
            item.checkProgress = nil
        }
    }

    func discardSubtitles(_ item: QueueItem) {
        item.store.delete()
        item.checkedTracks = []
        edited(item)
    }

    // MARK: Converting

    func start() {
        guard hasWork else { return }
        runsAll = true
        run()
    }

    private func canRun(_ item: QueueItem) -> Bool { item.isReady && (runsAll || item.convertsByItself) }

    private func run() {
        guard !isRunning, items.contains(where: { canRun($0) || $0.fullCheck == .waiting }) else { return }
        isRunning = true
        task = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Converting videos")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            await Notifications.allow()
            var done = 0, failed = 0, different = 0, existing = 0
            // While ripping, one message at the end of the disc is enough
            @MainActor func notify() {
                if !Task.isCancelled, done + failed + existing > 0, !disc.isRipping || failed + different > 0 {
                    Notifications.send(done: done, failed: failed, different: different, existing: existing)
                }
                (done, failed, different, existing) = (0, 0, 0, 0)
            }
            var checked = 0, damaged = 0, unchecked = 0
            // Looks for the next file each time, so files added meanwhile are included
            while !Task.isCancelled {
                let waiting = items.filter(canRun)
                guard let item = waiting.first(where: { !$0.isBusyWithSubtitles }) else {
                    // Answers from TMDB may show that something is missing in an MP4
                    if waiting.isEmpty, !items.contains(where: { $0.state == .ready && $0.isLookingUp && (runsAll || $0.convertsByItself) }) {
                        // Files that are added during a check come before the next one
                        guard let item = items.first(where: { $0.fullCheck == .waiting }) else { break }
                        notify()
                        await check(item)
                        switch item.fullCheck {
                        case .same: checked += 1
                        case .different: damaged += 1
                        case .failed: unchecked += 1
                        default: break
                        }
                        continue
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                    continue
                }
                await convert(item)
                if case .done(let result) = item.state { done += 1; if result.quality.isDifferent { different += 1 } } else if case .updated = item.state { done += 1 } else if case .failed = item.state { failed += 1 }
                else if item.existing != nil { existing += 1 }
            }
            (isRunning, runsAll) = (false, false)
            notify()
            if !Task.isCancelled, checked + damaged + unchecked > 0, !disc.isRipping || damaged + unchecked > 0 {
                Notifications.send(checked: checked, damaged: damaged, unchecked: unchecked)
            }
        }
    }

    func stop() {
        for item in items { item.convertsByItself = false }
        task?.cancel()
    }

    /// Stops and waits until temporary files are removed
    func stopAndWait() async {
        task?.cancel()
        await task?.value
    }

    private func convert(_ item: QueueItem) async {
        guard let info = item.info else { return }
        if item.onlyUpdates {
            await item.lookUp?.value
            guard !Task.isCancelled, item.isReady, items.contains(where: { $0.id == item.id }) else { return }
            item.state = .running
            item.progress = .init(step: "Updating")
            do {
                let settings = item.settings, start = Date()
                item.info = try await Metadata.update(item.url, item.tagChanges, poster: try await poster(for: item), addsChecksums: item.needsChecksums) { done in
                    Task { @MainActor in if item.state == .running { item.progress = .timed("Reading for checksums", "", done, since: start) } }
                }
                (item.stored, item.nameChanges, item.chapters, item.needsTrackNames) = (settings, [], nil, false)
                item.state = .updated(item.url)
                await findName(for: item)
            } catch { item.state = Task.isCancelled ? .ready : .failed(error.localizedDescription) }
            return
        }
        // Also covers titles typed without choosing a suggestion
        if item.found == nil { lookUp(item) }
        await item.lookUp?.value
        // The name of the MP4 is only known now
        if case let target = target(of: item), item.target != target { find(target, for: item) }
        await item.search?.value
        guard !Task.isCancelled, item.state == .ready, item.existing == nil, !item.isBusyWithSubtitles, items.contains(where: { $0.id == item.id }) else { return }
        item.state = .running
        item.progress = .init(step: "Starting")
        item.fullCheck = nil
        var checked: [Int: [SubtitleCue]] = [:]
        // Not worth stopping a whole conversion. It can be added to the MP4 later.
        var poster: Poster?
        item.posterError = nil
        do { poster = try await self.poster(for: item) } catch { item.posterError = error.localizedDescription }
        for track in item.checkedTracks { checked[track] = item.store.load(track: track) }
        var converter = Converter(
            info: info, settings: item.settings, outputFolder: folder(for: item), replaceExisting: replaceExisting,
            removesOriginal: Preferences.removeOriginal, checksCopy: Preferences.checkCopies,
            useSeasonFolders: useSeasonFolders, checkedSubtitles: checked, poster: poster
        ) { progress in Task { @MainActor in if item.state == .running { item.progress = progress } } }
        converter.replaces = item.replaces
        converter.addsChecksums = addsChecksumsToMKVs
        do {
            let result = try await converter.run()
            if item.replaces != nil {
                // Another conversion would be an ordinary one
                item.replaces = nil
                self.info.repaired(result.file)
            }
            if result.copyCheck != nil { item.fullCheck = .waiting }
            item.state = .done(result)
        }
        catch is CancellationError { item.state = .ready }
        // It was made since the last look, for example from another file with the same name
        catch let error as AlreadyConverted { (item.existing, item.state) = (error.file, .ready) }
        catch { item.state = .failed(error.localizedDescription) }
    }

    /// Reads the finished MP4 back from the other drive. When it is fine, the original can be removed.
    private func check(_ item: QueueItem) async {
        guard case .done(var result) = item.state, let copy = result.copyCheck else { item.fullCheck = nil; return }
        item.progress = .init(step: "Checking the copy")
        item.fullCheck = .running
        let answer: QueueItem.FullCheck
        do {
            let found = try await copy.run { progress in Task { @MainActor in if item.fullCheck == .running { item.progress = progress } } }
            if case .same(let original) = found {
                if result.original == .waitsForCheck { result.original = original }
                answer = .same
            } else { answer = .different }
        } catch is CancellationError {
            item.fullCheck = .waiting
            return
        } catch { answer = .failed(error.localizedDescription) }
        if answer != .same, result.original == .waitsForCheck { result.original = .keptUnchecked }
        item.fullCheck = answer
        item.state = .done(result)
    }
}

@MainActor
enum Notifications {
    static func allow() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }
    static func send(checked: Int, damaged: Int, unchecked: Int) {
        send(
            damaged + unchecked == 0 ? "Copies checked" : "Copies checked with problems",
            "\(checked) correct" + (damaged > 0 ? ", \(damaged) damaged" : "") + (unchecked > 0 ? ", \(unchecked) could not be checked" : ""))
    }
    static func send(done: Int, failed: Int, different: Int, existing: Int) {
        send(
            failed + different == 0 ? "Conversion finished" : "Conversion finished with problems",
            "\(done) finished" + (failed > 0 ? ", \(failed) failed" : "") + (different > 0 ? ", \(different) not identical to the original" : "") + (existing > 0 ? ", \(existing) already converted" : ""))
    }
    static func send(_ title: String, _ text: String) {
        guard !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        (content.title, content.body) = (title, text)
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
