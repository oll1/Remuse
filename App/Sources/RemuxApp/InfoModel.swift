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

    init(url: URL) { self.url = url }

    fileprivate func read() {
        task = Task {
            defer { isReading = false }
            do {
                let new = try await FileReport.read(url)
                report = new
                report?.repairs = await new.readRepairs()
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
    enum Work { case measuring, comparing, verifying, adding }
    private(set) var work: Work?
    @ObservationIgnored private var working: Task<Void, Never>?
    /// What comparing all frames found
    private(set) var check: [FrameCheck.Line] = []
    private(set) var checkError: String?
    /// Whether picture and sound still fit the checksums in the file
    private(set) var verified: [FrameCheck.Line] = []
    var canVerify: Bool { work == nil && !isReading && files.contains { $0.report?.contentHash != nil } }
    /// MKVs without checksums. MP4s get theirs when converting, or with an update in the queue.
    var toAdd: [InfoFile] { files.filter { $0.report != nil && $0.report?.hasChecksums == false && MKVTags.isSupported($0.url) } }
    var canAdd: Bool { work == nil && !isReading && !toAdd.isEmpty }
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
    var toMeasure: [InfoFile] { files.filter { $0.report?.canReadDolby == true && $0.report?.measured == nil } }

    var canCompare: Bool { files.count > 1 && files.allSatisfy { $0.report != nil } && check.isEmpty }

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
        if new.count == 2 { while !files.isEmpty { close(files[0]) } } else if new.count == 1, files.count == 2 { close(files[1]) }
        forget()
        for url in new {
            let file = InfoFile(url: url)
            files.append(file)
            file.read()
        }
    }

    func close(_ file: InfoFile) {
        if file.progress != nil || [.comparing, .verifying, .adding].contains(work) { stop() }
        forget()
        file.task?.cancel()
        files.removeAll { $0.id == file.id }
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

    /// One after the other, which is faster on hard disks
    func measure() {
        guard work == nil else { return }
        work = .measuring
        working = Task {
            defer { work = nil }
            for file in toMeasure where !Task.isCancelled && files.contains(where: { $0.id == file.id }) {
                file.progress = 0
                defer { file.progress = nil }
                do {
                    let found = try await file.report?.measure { value in Task { @MainActor in if file.progress != nil { file.progress = value } } }
                    file.report?.measured = found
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
        let files = files.filter { $0.report?.contentHash != nil }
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
                    found += self.files.count > 1 ? lines.map { .init(text: "\(file === self.files.first ? "Left" : "Right") file: \($0.text)", isSame: $0.isSame) } : lines
                } catch { if !Task.isCancelled { checkError = error.localizedDescription } }
            }
            guard !Task.isCancelled else { return }
            verified = found
            for (file, now) in current { file.report?.currentHash = now }
        }
    }

    /// Stores checksums in the MKVs, which changes only their tags
    func addChecksums() {
        guard canAdd else { return }
        let files = toAdd
        (work, checkError) = (.adding, nil)
        working = Task {
            defer { work = nil }
            for file in files where !Task.isCancelled {
                file.progress = 0
                defer { file.progress = nil }
                do {
                    try await MKVTags.addChecksums(file.url) { value in Task { @MainActor in if file.progress != nil { file.progress = value } } }
                    guard self.files.contains(where: { $0.id == file.id }) else { continue }
                    forget()
                    file.isReading = true
                    file.read()
                } catch { if !Task.isCancelled { checkError = error.localizedDescription } }
            }
        }
    }

    private func forget() {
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
