import AppKit
import Observation
import RemuxCore
import SwiftUI

/// Replaces a damaged file from a backup, or by converting its MKV again
@MainActor @Observable
final class RepairModel {
    @ObservationIgnored weak var queue: QueueModel?
    /// Nil when the window is closed
    private(set) var damaged: URL?
    enum State: Equatable { case looking(String), ready, restoring(ConversionProgress), done(Original) }
    private(set) var state = State.ready
    private(set) var backup: URL?
    private(set) var original: (url: URL, isSure: Bool)?
    private(set) var message: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    var isMP4: Bool { damaged.map(Metadata.isSupported) ?? false }
    var isWorking: Bool { switch state { case .looking, .restoring: true; default: false } }

    func open(_ url: URL) {
        close()
        damaged = url
        let known = queue?.info.library.candidates(for: url) ?? [], open = queue?.info.files.map(\.url) ?? []
        find { [isMP4] in
            // Next to it, in the list of the folder, and what is open for comparing
            let near = await Task.detached { ((try? FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []).filter { !$0.hasDirectoryPath }.map(\.standardizedFileURL) }.value
            var seen: Set<URL> = [url]
            let files = (open + near + known).filter { seen.insert($0).inserted }
            if isMP4 { self.original = try? await Repair.original(of: url, among: files) }
            self.backup = try await Repair.backup(of: url, among: files)
        }
    }

    private func find(_ work: @escaping @MainActor () async throws -> Void) {
        (state, message) = (.looking("Looking for a backup and the original…"), nil)
        task = Task {
            do { try await work() } catch { if !Task.isCancelled { message = error.localizedDescription } }
            if !Task.isCancelled { state = .ready }
        }
    }

    func close() {
        task?.cancel()
        (damaged, state, backup, original, message) = (nil, .ready, nil, nil, nil)
    }
    func stop() {
        task?.cancel()
        state = .ready
    }

    func chooseBackup() {
        guard let damaged else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.message = "Choose the backup of this file, or a folder where Remuse should look for it. It is recognized by its ID, even with another name."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        find {
            self.state = .looking("Looking for the backup…")
            let files = await Task.detached { VideoFiles.find(url) }.value
            let found = try await Repair.backup(of: damaged, among: files) { done in
                Task { @MainActor in if case .looking = self.state { self.state = .looking("Looking for the backup in \(files.count) files, \(Int(done * 100)) %") } }
            }
            guard !Task.isCancelled else { return }
            if let found { self.backup = found } else { self.message = "No copy with the same picture and sound was found there." }
        }
    }

    func chooseOriginal() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = QueueModel.videoTypes.filter { $0.preferredFilenameExtension == "mkv" }
        panel.message = "Choose the MKV that this MP4 was made from"
        if panel.runModal() == .OK, let url = panel.url { (original, message) = ((url, false), nil) }
    }

    func restore() {
        guard let damaged, let backup, !isWorking else { return }
        guard queue?.items.contains(where: { $0.isWorking && ($0.url == damaged || $0.replaces == damaged) }) != true else { message = "The queue is working on this file."; return }
        (state, message) = (.restoring(.init(step: "Starting")), nil)
        task = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Restoring a file")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                let old = try await Repair.restore(damaged, from: backup) { progress in
                    Task { @MainActor in if case .restoring = self.state { self.state = .restoring(progress) } }
                }
                queue?.info.repaired(damaged)
                if self.damaged == damaged { state = .done(old) }
            } catch { if !Task.isCancelled { (state, message) = (.ready, error.localizedDescription) } }
        }
    }

    func convertAgain() {
        guard let damaged, let original, let queue, !isWorking else { return }
        state = .looking("Reading the tracks…")
        task = Task {
            do {
                try await queue.convertAgain(damaged, from: original.url)
                close()
            } catch { if !Task.isCancelled { (state, message) = (.ready, error.localizedDescription) } }
        }
    }
}

struct RepairView: View {
    let repair: RepairModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Repair a Damaged File").font(.headline)
            Text(repair.damaged?.lastPathComponent ?? "").foregroundStyle(.secondary).textSelection(.enabled)
            switch repair.state {
            case .looking(let text): HStack { ProgressView().controlSize(.small); Text(text).foregroundStyle(.secondary) }
            case .restoring(let progress):
                ProgressView(value: progress.fraction) { Text(progress.step) } currentValueLabel: {
                    Text([progress.detail, progress.secondsLeft.map { "\(formatDuration($0)) left" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).monospacedDigit()
                }
            case .done(let old):
                Label("Repaired. The new file was read back from its drive and is undamaged.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Text(old == .inTrash ? "The damaged file is in the Trash." : old == .deleted ? "The damaged file was deleted. Its drive has no Trash." : "The damaged file could not be removed. It is next to the new one, with “(damaged)” in its name.").foregroundStyle(.secondary)
            case .ready: choices
            }
            if let message = repair.message { Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                if case .done = repair.state { Button("Done") { repair.close() }.keyboardShortcut(.defaultAction) }
                else if case .restoring = repair.state { Button("Stop") { repair.stop() } }
                else { Button("Cancel", role: .cancel) { repair.close() }.keyboardShortcut(.cancelAction) }
            }
        }
        .padding()
        .frame(width: 620)
        .frame(minHeight: 260)
        .interactiveDismissDisabled(repair.isWorking)
    }

    @ViewBuilder private var choices: some View {
        section("Restore a backup", "externaldrive.badge.timemachine",
            repair.backup.map { "Found: \($0.path(percentEncoded: false))" } ?? "None was found next to the file. It can be on another drive.",
            "Puts back the same picture and sound. Subtitles, details and cover are those of the backup.") {
            if repair.backup != nil { Button("Restore") { repair.restore() }.buttonStyle(.borderedProminent) }
            Button(repair.backup == nil ? "Choose Backup…" : "Choose Another…") { repair.chooseBackup() }
        }
        if repair.isMP4 {
            section("Convert the MKV again", "arrow.triangle.2.circlepath",
                repair.original.map { "\($0.isSure ? "Made from" : "Probably made from"): \($0.url.path(percentEncoded: false))" } ?? "The MKV was not found next to the file. It can be on another drive.",
                "Opens it in the Convert view with the same details, tracks and cover. The MKV is checked first and never removed.") {
                if repair.original != nil { Button("Add to the Queue") { repair.convertAgain() }.buttonStyle(.borderedProminent) }
                Button(repair.original == nil ? "Choose MKV…" : "Choose Another…") { repair.chooseOriginal() }
            }
        }
        Text("The damaged file is only replaced when the new one was checked. Then it goes to the Trash, or is deleted on drives without one, such as most network drives.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func section(_ title: String, _ icon: String, _ found: String, _ text: String, @ViewBuilder _ buttons: () -> some View) -> some View {
        GroupBox {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon).font(.title2).frame(width: 30).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).fontWeight(.semibold)
                    Text(found).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
                    Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack { buttons() }.padding(.top, 4)
                }
                Spacer(minLength: 0)
            }
            .padding(6)
        }
    }
}
