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
    @ObservationIgnored private var measuring: Task<Void, Never>?
    private(set) var isMeasuring = false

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

    /// Replaces what is shown
    func show(_ urls: [URL]) {
        while !files.isEmpty { close(files[0]) }
        add(urls)
    }

    /// The first file goes left. When there are two already, a new one replaces the right one.
    func add(_ urls: [URL]) {
        let new = urls.flatMap(VideoFiles.find).prefix(2)
        if new.count == 2 { while !files.isEmpty { close(files[0]) } } else if new.count == 1, files.count == 2 { close(files[1]) }
        for url in new {
            let file = InfoFile(url: url)
            files.append(file)
            file.read()
        }
    }

    func close(_ file: InfoFile) {
        if file.progress != nil { stopMeasuring() }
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

    /// One after the other, which is faster on hard disks
    func measure() {
        guard !isMeasuring else { return }
        isMeasuring = true
        measuring = Task {
            defer { isMeasuring = false }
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
    func stopMeasuring() { measuring?.cancel() }
}
