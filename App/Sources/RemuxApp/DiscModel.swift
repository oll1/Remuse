import AppKit
import DiskArbitration
import Observation
import RemuxCore

/// The inserted disc: its titles, the names chosen for them and the rip
@MainActor @Observable
final class DiscModel {
    enum State: Equatable { case none, waiting(String), reading, failed(String), ready, ripping }
    enum RipState: Equatable { case waiting, running, done(MakeMKV.Rip), failed(String) }

    @ObservationIgnored weak var queue: QueueModel?
    private(set) var state = State.none
    /// Such as "disk2", nil without a disc
    private(set) var drive: String?
    private(set) var disc = Disc()
    private(set) var progress: ConversionProgress?
    private(set) var rips: [Int: RipState] = [:]
    private(set) var rippingName: String?
    private(set) var error: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    // Choices
    var selection: Set<Int> = []
    var kind = MediaKind.tvShow { didSet { if kind != oldValue { kindChanged() } } }
    var series = ""
    var title = ""
    var year = ""
    var season = 1 { didSet { if season != oldValue { firstEpisode = 1; findEpisodes() } } }
    var firstEpisode = 1 { didSet { if firstEpisode != oldValue { numbers = [:] } } }
    /// Episode numbers changed by hand
    private var numbers: [Int: Int] = [:]
    private(set) var folder = Preferences.ripFolder(for: .tvShow)
    var converts = Preferences.convertsRips(of: .tvShow) { didSet { Preferences.setConvertsRips(converts, of: kind) } }

    /// Stored in the MKV after ripping, for all discs
    var addsDetails = Preferences.addsDetailsToRips { didSet { Preferences.addsDetailsToRips = addsDetails } }
    var addsChecksums = Preferences.addsChecksumsToRips { didSet { Preferences.addsChecksumsToRips = addsChecksums } }

    /// Ripped besides English, for all discs that have them
    var languages = Preferences.ripLanguages { didSet { Preferences.ripLanguages = languages } }

    // TMDB
    private var tmdbID: Int?
    /// The chosen season on TMDB
    private(set) var episodes: [Int: TMDB.Details] = [:]
    private(set) var lookUpMessage: String?
    @ObservationIgnored private var lookUp: Task<Void, Never>?

    var isRipping: Bool { state == .ripping }
    var name: String { disc.name.isEmpty ? disc.volume.isEmpty ? "Disc" : disc.volume : disc.name }
    var chosen: [Disc.Title] { disc.titles.filter { selection.contains($0.id) } }
    /// Chosen titles that are not ripped yet
    var remaining: [Disc.Title] { chosen.filter { if case .done = rips[$0.id] { false } else { true } } }
    var touchBarText: String { "\(name): " + (remaining.isEmpty ? "ripped" : "\(remaining.count) to rip") }

    // MARK: Inserting and ejecting

    @ObservationIgnored private var session: DASession?

    /// The Rip view is on screen. Before that, neither the drive nor MakeMKV is used.
    private var isOpen = false

    func open() {
        isOpen = true
        watch()
        // Inserted while the other view was open
        if state == .none, drive != nil { start() }
    }
    func close() { isOpen = false }

    /// macOS reports discs, also one that is already in the drive. This does not access the drive.
    private func watch() {
        guard session == nil, let session = DASessionCreate(nil) else { return }
        self.session = session
        let context = Unmanaged.passUnretained(self).toOpaque(), whole = [kDADiskDescriptionMediaWholeKey as String: true] as CFDictionary
        DARegisterDiskAppearedCallback(session, whole, { disk, context in
            guard let info = DADiskCopyDescription(disk) as? [String: Any], let name = DADiskGetBSDName(disk).map({ String(cString: $0) }),
                  ["IOBDMedia", "IODVDMedia"].contains(info[kDADiskDescriptionMediaKindKey as String] as? String ?? "") else { return }
            let model = Unmanaged<DiscModel>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { model.inserted(name) }
        }, context)
        DARegisterDiskDisappearedCallback(session, whole, { disk, context in
            guard let name = DADiskGetBSDName(disk).map({ String(cString: $0) }) else { return }
            let model = Unmanaged<DiscModel>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { model.ejected(name) }
        }, context)
        DASessionSetDispatchQueue(session, .main)
    }

    private func inserted(_ name: String) {
        guard drive == nil else { return }
        drive = name
        if isRipping { return }  // the old rip is just ending
        if isOpen { start() } else { state = .none }
    }

    /// After MakeMKV was installed
    func makeMKVFound() {
        if isOpen, drive != nil, state != .reading, state != .ready, !isRipping { start() }
    }

    private func start() {
        // The view shows what is missing
        guard queue?.tools.makeMKV.works != false else { state = .none; return }
        if Preferences.readDiscs { read() } else { state = .waiting("The disc has not been read yet.") }
    }

    private func ejected(_ name: String) {
        guard drive == name else { return }
        drive = nil
        if state == .reading { task?.cancel() }
        // What was ripped stays visible until the next disc
        if isRipping || (state == .ready && !rips.isEmpty) { return }
        state = .none
    }

    private var isMakeMKVOpen: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.makemkv.MakeMKV").isEmpty }

    // MARK: Reading

    func read() {
        guard let drive, state != .reading, !isRipping else { return }
        guard !isMakeMKVOpen else { state = .waiting("MakeMKV is open and may be using the drive. Quit it, then read the disc."); return }
        state = .reading
        error = nil
        progress = .init(step: "Starting MakeMKV")
        let previous = task
        task = Task {
            await previous?.value
            do {
                let new = try await MakeMKV().read(drive) { progress in
                    Task { @MainActor in if self.state == .reading { self.progress = progress } }
                }
                guard self.drive == drive, !Task.isCancelled else { return }
                use(new)
                state = .ready
            } catch {
                // Cancelled by hand, or because the disc was ejected
                if self.drive == drive { state = Task.isCancelled ? .waiting("Reading was cancelled.") : .failed(error.localizedDescription) }
            }
            progress = nil
        }
    }

    private func use(_ new: Disc) {
        let old = disc
        if new == old, !old.titles.isEmpty { return }  // the same disc again: keep everything
        let next = nextEpisode
        disc = new
        (rips, numbers, editions, error) = ([:], [:], [:], nil)
        let suggestion = new.suggestion
        let continues = suggestion.kind == .tvShow && kind == .tvShow && !series.isEmpty && !old.titles.isEmpty && new.suggestedName == old.suggestedName
        kind = suggestion.kind
        selection = Set(suggestion.titles)
        if continues {
            // The next disc of the same series
            if let season = new.suggestedSeason, season != self.season { self.season = season } else { firstEpisode = next }
            return
        }
        (series, title, year, tmdbID, episodes) = (new.suggestedName, new.suggestedName, "", nil, [:])
        season = new.suggestedSeason ?? 1
        firstEpisode = 1
        find()
    }

    /// After the last ripped episode
    private var nextEpisode: Int {
        disc.titles.compactMap { t -> Int? in if case .done = rips[t.id] { number(of: t) + 1 } else { nil } }.max() ?? firstEpisode
    }

    // MARK: Names

    func number(of title: Disc.Title) -> Int {
        numbers[title.id] ?? firstEpisode + (chosen.firstIndex { $0.id == title.id } ?? 0)
    }
    func setNumber(_ number: Int, of title: Disc.Title) { numbers[title.id] = max(0, number) }

    /// Some discs have two versions of a film
    private var editions: [Int: String] = [:]
    func edition(of title: Disc.Title) -> String { editions[title.id] ?? disc.suggestedEdition }
    func setEdition(_ edition: String, of title: Disc.Title) { editions[title.id] = edition }

    // MARK: Lengths

    private var minutes: [Int: Int] { episodes.mapValues(\.minutes) }

    /// How well the episode numbers fit the lengths. Nil when there is nothing to say.
    var lengths: EpisodeLengths.Result? {
        guard kind == .tvShow, !episodes.isEmpty, rips.isEmpty, !chosen.isEmpty else { return nil }
        return EpisodeLengths.compare(chosen.map(\.seconds), numbers: chosen.map(number), minutes: minutes)
    }
    /// Titles that are much longer or shorter than their episode
    var outliers: Set<Int> {
        guard kind == .tvShow else { return [] }
        let chosen = chosen
        return Set(EpisodeLengths.outliers(chosen.map(\.seconds), numbers: chosen.map(number), minutes: minutes).map { chosen[$0].id })
    }
    /// Length on TMDB, nil when unknown
    func minutes(for title: Disc.Title) -> Int? {
        guard kind == .tvShow, selection.contains(title.id), let m = episodes[number(of: title)]?.minutes, m > 0 else { return nil }
        return m
    }

    func use(_ new: [Int]) {
        let chosen = chosen
        guard new.count == chosen.count, let first = new.first else { return }
        firstEpisode = first
        numbers = new == Array(first..<(first + new.count)) ? [:] : Dictionary(uniqueKeysWithValues: zip(chosen.map(\.id), new))
    }

    func settings(for title: Disc.Title) -> JobSettings {
        var s = JobSettings()
        s.kind = kind
        (s.title, s.year, s.quality) = (self.title, year, title.quality)
        s.edition = edition(of: title)
        (s.series, s.season, s.episode) = (series, season, number(of: title))
        s.episodeTitle = episodes[s.episode]?.episodeTitle ?? ""
        return s
    }

    /// What is still missing before ripping
    var problem: String? {
        guard drive != nil else { return "Insert a disc." }
        let chosen = chosen
        if chosen.isEmpty { return "Choose at least one title." }
        if let problem = settings(for: chosen[0]).problem { return problem }
        if Set(chosen.map { settings(for: $0).name }).count < chosen.count {
            return kind == .movie ? "Choose only one title for a movie, or enter different versions next to them, such as “Director's Cut”." : "Two titles have the same episode number."
        }
        return remaining.isEmpty ? "Everything is ripped." : nil
    }

    private func kindChanged() {
        folder = Preferences.ripFolder(for: kind)
        converts = Preferences.convertsRips(of: kind)
        if state == .ready { nameEdited(); find() }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.canCreateDirectories) = (false, true, true)
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        Preferences.setRipFolder(url, for: kind)
    }

    func choose(_ match: TMDB.Match) {
        tmdbID = match.id
        lookUpMessage = nil
        if kind == .movie { (title, year) = (match.title, match.year) } else {
            series = match.title + (match.year.isEmpty ? "" : " (\(match.year))")
            findEpisodes()
        }
    }

    /// Typed by hand: no longer what was found before
    func nameEdited() {
        lookUp?.cancel()
        (tmdbID, episodes, lookUpMessage) = (nil, [:], nil)
    }

    /// Looks for the name on the disc
    private func find() {
        lookUp?.cancel()
        let name = kind == .movie ? title : series, kind = kind
        guard let key = Preferences.tmdbKey, !name.isEmpty else { return }
        lookUp = Task {
            do {
                let match = try await TMDB(key: key).match(name, kind: kind)
                guard !Task.isCancelled, !isRipping else { return }
                if let match { choose(match) } else { lookUpMessage = "Choose the right one with the magnifying glass." }
            } catch { if !Task.isCancelled { lookUpMessage = error.localizedDescription } }
        }
    }

    private func findEpisodes() {
        lookUp?.cancel()
        episodes = [:]
        guard kind == .tvShow, let key = Preferences.tmdbKey, let tmdbID, let queue else { return }
        let season = season
        lookUp = Task {
            do {
                // The converter uses the same answer later
                let found = try await queue.seasonDetails(tmdbID, season, key: key)
                if !Task.isCancelled { (episodes, lookUpMessage) = (found, nil) }
            } catch { if !Task.isCancelled { lookUpMessage = "Season \(season): \(error.localizedDescription)" } }
        }
    }

    // MARK: Ripping

    func rip() {
        guard state == .ready, problem == nil, let drive else { return }
        guard !isMakeMKVOpen else { error = "MakeMKV is open and may be using the drive. Quit it first."; return }
        error = nil
        state = .ripping
        progress = .init(step: "Starting MakeMKV")
        let titles = remaining, previous = task, languages = languages
        for title in titles { rips[title.id] = .waiting }
        rippingName = settings(for: titles[0]).name
        task = Task {
            await previous?.value
            // Episode titles belong into the file names
            await lookUp?.value
            await Notifications.allow()
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Ripping a disc")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            var failed = 0
            if let missing = MakeMKV.missingSpace(for: titles, in: folder) {
                error = "Not enough space in this folder: \(ByteCountFormatter.string(fromByteCount: missing, countStyle: .file)) more is needed for these titles."
            } else {
                for title in titles where self.drive == drive && !Task.isCancelled {
                    let settings = settings(for: title)
                    rippingName = settings.name
                    rips[title.id] = .running
                    progress = .init(step: "Opening disc")
                    let target = MakeMKV.target(for: settings, in: folder, useSeasonFolders: queue?.useSeasonFolders ?? true)
                    do {
                        let rip = try await MakeMKV().rip(title, of: disc, in: drive, to: target, languages: languages) { progress in
                            Task { @MainActor in if self.rips[title.id] == .running { self.progress = progress } }
                        }
                        if addsDetails, queue?.tools.mkvToolNix?.works == true, rip.isComplete { await addDetails(rip.file, settings) }
                        // Before converting, so that the MP4 can remember the ID of the MKV
                        if addsChecksums, queue?.tools.mkvToolNix?.works == true, rip.isComplete { await addChecksums(rip.file, title.id) }
                        rips[title.id] = .done(rip)
                        // An incomplete file is not worth converting
                        if converts, rip.isComplete { queue?.addRipped(rip.file, settings, tmdbID: tmdbID, languages: languages) }
                    } catch where Task.isCancelled { break } catch {
                        failed += 1
                        rips[title.id] = .failed(error.localizedDescription)
                    }
                }
            }
            for title in titles where rips[title.id] == .running || rips[title.id] == .waiting { rips[title.id] = nil }
            (state, progress, rippingName) = (.ready, nil, nil)
            if !Task.isCancelled {
                Notifications.send(failed == 0 && error == nil ? "Disc ripped" : "Ripping finished with problems", name)
            }
            // The disc was changed meanwhile
            if self.drive == nil, rips.isEmpty { state = .none } else if let now = self.drive, now != drive {
                if isOpen { start() } else { state = .none }
            }
        }
    }

    /// The file is fine without them, so a problem is only shown
    private func addDetails(_ file: URL, _ settings: JobSettings) async {
        progress = .init(step: "Adding details")
        do {
            if let problem = try await queue?.addDetails(to: file, settings, tmdbID: tmdbID), !Task.isCancelled { error = "\(file.lastPathComponent) was ripped, but some details are missing: \(problem)" }
        } catch { if !Task.isCancelled { self.error = "\(file.lastPathComponent) was ripped, but without details: \(error.localizedDescription)" } }
    }
    private func addChecksums(_ file: URL, _ id: Int) async {
        let start = Date()
        progress = .init(step: "Adding checksums")
        do {
            try await MKVTags.addChecksums(file) { done in
                Task { @MainActor in if self.rips[id] == .running { self.progress = .timed("Adding checksums", "", done, since: start) } }
            }
        } catch { if !Task.isCancelled { self.error = "\(file.lastPathComponent) was ripped, but without checksums: \(error.localizedDescription)" } }
    }

    func stop() { task?.cancel() }
    func stopAndWait() async {
        task?.cancel()
        await task?.value
    }
}
