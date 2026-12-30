import AppKit
import Observation
import RemuxCore
import SwiftUI

/// Looks for a newer version on GitHub when the app starts, and once a day while it stays open
@MainActor @Observable
final class UpdateModel {
    /// Nil until the first answer
    private(set) var answer: Release.Answer?
    private(set) var isChecking = false
    /// The notice was closed, until the app starts again
    var isHidden = false
    @ObservationIgnored private var lastCheck: Date?

    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    /// Written by build.sh, missing when it was built without Git
    let commitDate = (Bundle.main.infoDictionary?["RemuseCommitDate"] as? String).flatMap { try? Date($0, strategy: .iso8601) }

    enum Download: Equatable { case none, loading(Double), opened(URL), failed(String) }
    private(set) var download = Download.none
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// Emptied when the app starts
    private static let folder = URL.cachesDirectory.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Remuse").appendingPathComponent("Updates")
    static func removeOld() { try? FileManager.default.removeItem(at: folder) }

    /// Gets the disk image and opens it in Finder
    func downloadAndOpen() {
        guard case .newer(let release) = answer else { return }
        if case .loading = download { return }
        download = .loading(0)
        loading = Task {
            do {
                let file = try await release.download(to: Self.folder) { value in
                    Task { @MainActor in if case .loading(let old) = self.download, value > old { self.download = .loading(value) } }
                }
                guard NSWorkspace.shared.open(file) else { throw RemuxError("The disk image could not be opened.") }
                download = .opened(file)
            } catch { download = Task.isCancelled || error is CancellationError ? .none : .failed(error.localizedDescription) }
        }
    }
    func cancel() { loading?.cancel() }

    func checkIfDue() {
        guard Preferences.checksForUpdates, lastCheck.map({ Date().timeIntervalSince($0) > 86_400 }) ?? true else { return }
        check()
    }

    func check() {
        guard !isChecking, let commitDate else { return }
        isChecking = true
        lastCheck = Date()
        Task {
            answer = await Release.check(version: version, commitDate: commitDate)
            isChecking = false
        }
    }
}

/// Shown at the bottom of the window when there is a newer version
struct UpdateNotice: View {
    let updates: UpdateModel

    var body: some View {
        if case .newer(let release) = updates.answer, !updates.isHidden {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
                switch updates.download {
                case .none: Text("Version \(release.version) of Remuse is available.")
                case .loading: Text("Downloading version \(release.version)…")
                case .opened: Text("Quit Remuse, then drag the new version to Applications and choose Replace.")
                case .failed(let text): Text(text).foregroundStyle(Readable(color: .red)).textSelection(.enabled)
                }
                Spacer()
                UpdateButtons(updates: updates, release: release)
                if case .loading = updates.download {} else {
                    Button("Later") { updates.isHidden = true }.help("Remuse tells you again when it starts the next time")
                }
            }
            .font(.callout)
            .padding(.horizontal).padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }
}

/// Downloading, and what comes after it
struct UpdateButtons: View {
    let updates: UpdateModel
    let release: Release

    var body: some View {
        switch updates.download {
        case .loading(let value):
            ProgressView(value: value).frame(width: 120)
            Button("Cancel") { updates.cancel() }
        case .opened(let file):
            Button("Open Again") { if !NSWorkspace.shared.open(file) { updates.downloadAndOpen() } }
            Button("Quit Remuse") { NSApp.terminate(nil) }
        case .none, .failed:
            Link("What's New", destination: release.page).help("Opens the page of this version on GitHub")
            if release.hasInstaller {
                Button(updates.download == .none ? "Download and Open" : "Try Again") { updates.downloadAndOpen() }
                    .help("Downloads the disk image, checks it and opens it in Finder")
            }
        }
    }
}

/// In the settings
struct UpdateSection: View {
    let updates: UpdateModel
    @AppStorage(Preferences.checksForUpdatesKey) private var checksForUpdates = true

    var body: some View {
        Section {
            Toggle("Look for new versions on GitHub", isOn: $checksForUpdates)
            LabeledContent {
                Button("Check Now") { updates.isHidden = false; updates.check() }.disabled(updates.isChecking || updates.commitDate == nil)
            } label: {
                Text("Version \(updates.version)")
                Text(status)
            }
            if case .newer(let release) = updates.answer {
                LabeledContent {
                    HStack { UpdateButtons(updates: updates, release: release) }
                } label: {
                    Text("Version \(release.version)")
                    if case .failed(let text) = updates.download { Text(text) }
                    if case .opened = updates.download { Text("Quit Remuse, then drag the new version to Applications and choose Replace.") }
                }
            }
        } header: {
            Text("Updates")
        }
    }

    private var status: String {
        if updates.commitDate == nil { return "This copy doesn't know its date, so it can't be compared." }
        if updates.isChecking { return "Checking…" }
        return switch updates.answer {
        case .current: "This is the latest version."
        case .newer: "A newer version is available."
        case .needsLogin: "GitHub doesn't show the versions without a login, because the project is private. Run these in Terminal: brew install gh, then gh auth login"
        case .failed(let text): text
        case nil: "Not checked yet."
        }
    }
}
