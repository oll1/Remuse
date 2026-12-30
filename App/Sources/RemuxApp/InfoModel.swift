import AppKit
import Observation
import RemuxCore

/// A file in the Info view
@MainActor @Observable
final class InfoFile: Identifiable {
    let id = UUID()
    let url: URL
    fileprivate(set) var report: FileReport?
    fileprivate(set) var error: String?
    /// Reading the Dolby data takes a moment longer
    fileprivate(set) var isReading = true
    fileprivate(set) var progress: Double?
    @ObservationIgnored fileprivate var task: Task<Void, Never>?

    /// What the file said before an update, next to what it says now
    let isEarlier: Bool

    init(url: URL, isEarlier: Bool = false) { (self.url, self.isEarlier) = (url, isEarlier) }

    fileprivate func read(measured known: FileReport.Measured? = nil) {
        task = Task {
            defer { isReading = false }
            do {
                // Stays right when only the tags were changed
                let measured = report?.measured ?? known, new = isEarlier ? try await FileReport.readEarlier(url) : try await FileReport.read(url)
                report = new
                report?.measured = measured
                if !isEarlier { report?.repairs = await new.readRepairs() }
                if new.canReadDolby { report?.details = try await new.readDetails() }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

/// One file, or two that are compared
@MainActor @Observable
final class InfoModel {
    private(set) var files: [InfoFile] = []
    var onlyDifferences = false
    /// Reading whole files, one thing at a time
    enum Work { case measuring, comparing, verifying, adding, copying, removing }
    private(set) var work: Work?
    @ObservationIgnored private var working: Task<Void, Never>?
    /// What comparing all frames found
    private(set) var check: [FrameCheck.Line] = []
    private(set) var checkError: String?
    /// Whether picture and sound still fit the checksums in the file
    private(set) var verified: [FrameCheck.Line] = []
    var canVerify: Bool { work == nil && !isReading && files.contains { !$0.isEarlier && $0.report?.contentHash != nil } }
    /// MKVs without checksums. MP4s get theirs when converting, or with an update in the queue.
    var toAdd: [InfoFile] { files.filter { $0.report != nil && $0.report?.hasChecksums == false && MKVTags.isSupported($0.url) } }
    var canAdd: Bool { work == nil && !isReading && !toAdd.isEmpty }
    /// An MP4 with details, and the MKV that can get them
    var toCopy: (from: InfoFile, to: InfoFile)? {
        guard files.count == 2, let mp4 = files.first(where: { Metadata.isSupported($0.url) }), let mkv = files.first(where: { MKVTags.isSupported($0.url) }),
            mp4.report?.hasDetails == true, mkv.report != nil else { return nil }
        return (mp4, mkv)
    }
    var canCopy: Bool { work == nil && !isReading && toCopy != nil }
    /// Probably not the same film or episode
    var differsInLength: Bool {
        guard let toCopy, let a = toCopy.from.report?.duration, let b = toCopy.to.report?.duration else { return false }
        return abs(a - b) > max(5, b * 0.01)
    }
    /// The details were just copied
    private(set) var isCopied = false
    enum Page { case details, picture }
    var page = Page.details
    let stills = StillModel()
    /// A whole folder, shown while no single file is open
    let library = LibraryModel()

    var sections: [FileReport.Section] {
        // While one file is read, nothing is marked as different
        let all = FileReport.sections(files.first?.report, files.count > 1 ? files[1].report : nil, withScore: !isReading)
        guard onlyDifferences, files.count > 1 else { return all }
        return all.compactMap(\.onlyDifferences)
    }
    var differences: Int { files.count > 1 ? FileReport.sections(files[0].report, files[1].report, withScore: false).reduce(0) { $0 + $1.lines.count(where: \.isDifferent) } : 0 }
    var verdict: String? {
        guard files.count > 1, !isReading, let left = files[0].report, let right = files[1].report else { return nil }
        return FileReport.verdict(left, right)
    }
    var isReading: Bool { files.contains(where: \.isReading) }
    /// Files with layers that were not measured yet
    var toMeasure: [InfoFile] { files.filter { !$0.isEarlier && $0.report?.canReadDolby == true && $0.report?.measured == nil } }

    var canCompare: Bool { files.count > 1 && !showsEarlier && files.allSatisfy { $0.report != nil } && check.isEmpty }

    var showsEarlier: Bool { files.contains(where: \.isEarlier) }
    /// Opens the earlier version in the file to the left of what it says now
    func compareWithEarlier(_ file: InfoFile) {
        guard work == nil, !isReading, file.report?.hasEarlier == true else { return }
        for other in files where other.id != file.id { close(other) }
        forget()
        page = .details
        let old = InfoFile(url: file.url, isEarlier: true)
        files.insert(old, at: 0)
        old.read(measured: file.report?.measured)
    }
    /// It may be gone, or be another one, after the file was changed
    private func closeEarlier() { for file in files where file.isEarlier { close(file) } }

    /// Keeps only what the file says now
    func removeEarlier(from file: InfoFile) {
        guard work == nil, !isReading, !file.isEarlier, file.report?.hasEarlier == true else { return }
        (work, checkError) = (.removing, nil)
        Task {
            do {
                try await FileReport.removeEarlier(file.url)
                work = nil
                reloaded(file.url)
            } catch { (work, checkError) = (nil, error.localizedDescription) }
        }
    }

    /// Replaces what is shown
    func show(_ urls: [URL]) {
        closeFiles()
        add(urls)
    }
    /// Back to the list of the folder, if there is one
    func closeFiles() { while !files.isEmpty { close(files[0]) } }

    /// The first file goes left. When there are two already, a new one replaces the right one.
    func add(_ urls: [URL]) {
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        if !folders.isEmpty {
            closeFiles()
            return library.open(folders)
        }
        let new = urls.flatMap(VideoFiles.find).prefix(2)
        if !new.isEmpty { closeEarlier() }
        if new.count == 2 { while !files.isEmpty { close(files[0]) } } else if new.count == 1, files.count == 2 { close(files[1]) }
        forget()
        for url in new {
            let file = InfoFile(url: url)
            files.append(file)
            file.read()
        }
    }

    /// Other details were written into the file
    func reloaded(_ url: URL) {
        closeEarlier()
        if let file = files.first(where: { $0.url == url }) {
            forget()
            file.isReading = true
            file.read()
        }
        library.repaired()
    }

    /// The file was replaced by an undamaged one
    func repaired(_ url: URL) {
        closeEarlier()
        if let file = files.first(where: { Original.isSameFile($0.url, url) || $0.url.path == url.path }) {
            if work == .verifying { stop() }
            forget()
            file.task?.cancel()
            (file.report, file.error, file.isReading) = (nil, nil, true)
            file.read()
        }
        library.repaired()
    }
    /// Those that don't fit their checksums
    var damaged: [InfoFile] { files.filter { file in file.report.map { r in r.contentHash.flatMap { h in r.currentHash.map { h.isDamaged($0) } } ?? false } ?? false } }

    func close(_ file: InfoFile) {
        if file.progress != nil || [.comparing, .verifying, .adding, .copying].contains(work) { stop() }
        forget()
        file.task?.cancel()
        // The earlier version makes no sense on its own
        for old in files where old.isEarlier && !file.isEarlier { old.task?.cancel() }
        files.removeAll { $0.id == file.id || ($0.isEarlier && !file.isEarlier) }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = QueueModel.videoTypes
        panel.message = "Choose one file, or two to compare them"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose a folder with videos, such as a series. All subfolders are checked."
        panel.prompt = "Check"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    /// One after the other, which is faster on hard disks. `only`: just this file.
    func measure(only: InfoFile? = nil) {
        guard work == nil else { return }
        work = .measuring
        working = Task {
            defer { work = nil }
            for file in toMeasure where !Task.isCancelled && (only == nil || only?.id == file.id) && files.contains(where: { $0.id == file.id }) {
                file.progress = 0
                defer { file.progress = nil }
                do {
                    let found = try await file.report?.measure { value in Task { @MainActor in if file.progress != nil { file.progress = value } } }
                    // The earlier version has the same picture
                    for one in files where one.id == file.id || one.isEarlier { one.report?.measured = found }
                } catch { if !Task.isCancelled { file.error = error.localizedDescription } }
            }
        }
    }
    func stop() { working?.cancel() }

    /// Picture and sound of both files
    func compare() {
        guard work == nil, files.count > 1, let left = files[0].report, let right = files[1].report else { return }
        let files = files
        (work, check, checkError) = (.comparing, [], nil)
        working = Task {
            defer {
                work = nil
                for file in files { file.progress = nil }
            }
            for file in files { file.progress = 0 }
            do {
                let found = try await FrameCheck.run(left, right) { side, value in
                    Task { @MainActor in
                        guard self.work == .comparing else { return }
                        files[side].progress = value
                    }
                }
                // Another file may have been opened in the meantime
                if !Task.isCancelled, self.files.map(\.id) == files.map(\.id) { check = found }
            } catch { if !Task.isCancelled { checkError = error.localizedDescription } }
        }
    }

    /// Compares files with the checksums inside them
    func verify() {
        guard work == nil else { return }
        let files = files.filter { !$0.isEarlier && $0.report?.contentHash != nil }
        (work, verified, checkError) = (.verifying, [], nil)
        for file in files { file.report?.currentHash = nil }
        working = Task {
            defer { work = nil }
            var found: [FrameCheck.Line] = [], current: [(InfoFile, ContentHash)] = []
            for file in files where !Task.isCancelled {
                file.progress = 0
                defer { file.progress = nil }
                guard let stored = file.report?.contentHash else { continue }
                do {
                    let now = try await stored.current(file.url) { value in Task { @MainActor in if file.progress != nil { file.progress = value } } }
                    let lines = stored.lines(now)
                    current.append((file, now))
                    found += self.files.count > 1 && !showsEarlier ? lines.map { .init(text: "\(file === self.files.first ? "Left" : "Right") file: \($0.text)", isSame: $0.isSame) } : lines
                } catch { if !Task.isCancelled { checkError = error.localizedDescription } }
            }
            guard !Task.isCancelled else { return }
            verified = found
            for (file, now) in current { file.report?.currentHash = now }
        }
    }

    /// Stores checksums in the MKVs, or in this file, which changes only the tags
    func addChecksums(to file: InfoFile? = nil) {
        guard file == nil ? canAdd : work == nil && !isReading else { return }
        let files = file.map { [$0] } ?? toAdd
        (work, checkError) = (.adding, nil)
        working = Task {
            defer { work = nil }
            for file in files where !Task.isCancelled {
                file.progress = 0
                defer { file.progress = nil }
                do {
                    try await ContentHash.add(to: file.url) { value in Task { @MainActor in if file.progress != nil { file.progress = value } } }
                    guard self.files.contains(where: { $0.id == file.id }) else { continue }
                    file.progress = nil
                    work = nil  // closing the earlier version would stop it
                    closeEarlier()
                    work = .adding
                    forget()
                    file.isReading = true
                    file.read()
                } catch { if !Task.isCancelled { checkError = error.localizedDescription } }
            }
        }
    }

    /// Title, description, cover and so on, as they are in the MP4
    func copyDetails() {
        guard canCopy, let (mp4, mkv) = toCopy else { return }
        (work, checkError, isCopied) = (.copying, nil, false)
        working = Task {
            defer { work = nil }
            do {
                try await MKVDetails.copy(from: mp4.url, to: mkv.url)
                guard files.contains(where: { $0.id == mkv.id }) else { return }
                forget()
                isCopied = true
                mkv.isReading = true
                mkv.read()
            } catch { if !Task.isCancelled { checkError = error.localizedDescription } }
        }
    }

    private func forget() {
        isCopied = false
        (check, checkError, verified) = ([], nil, [])
        for file in files { file.report?.currentHash = nil }
        stills.clear()
    }

    func copyText() {
        guard let left = files.first?.report else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(FileReport.text(left, files.count > 1 ? files[1].report : nil, check: check + verified), forType: .string)
    }
}
