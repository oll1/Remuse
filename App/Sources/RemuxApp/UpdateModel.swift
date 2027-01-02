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
        Task { await check() }
    }

    func check() async {
        guard !isChecking, let commitDate else { return }
        isChecking = true
        lastCheck = Date()
        let new = await Release.check(version: version, commitDate: commitDate)
        // A download belongs to the version it was started for
        if new != answer, download != .none { loading?.cancel(); download = .none }
        answer = new
        isChecking = false
    }

    /// From the menu, so it always says something: a newer version in the window, everything else as a message
    func checkNow(showWindow: @escaping () -> NSWindow?) {
        Task {
            await check()
            isHidden = false
            let window = showWindow()
            if case .newer = answer { return }
            let alert = NSAlert()
            alert.messageText = commitDate == nil ? "This copy can't be compared" : answer == .current ? "Remuse is up to date" : "The check did not work"
            alert.informativeText = answer == .current ? "Version \(version) is the latest one." : status
            // Attached to the window: with runModal, conversions would wait until it is closed
            if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
    }

    var status: String {
        if commitDate == nil { return "This copy doesn't know its date, because it was built without Git." }
        if isChecking { return "Checking…" }
        return switch answer {
        case .current: "This is the latest version."
        case .newer(let release): "Version \(release.version) is available."
        case .needsLogin: "GitHub doesn't show the versions without a login. Run these in Terminal: brew install gh, then gh auth login"
        case .failed(let text): text
        case nil: "Not checked yet."
        }
    }
}

/// Shown at the bottom of the window when there is a newer version
struct UpdateNotice: View {
    let updates: UpdateModel

    var body: some View {
        if case .newer(let release) = updates.answer, !updates.isHidden {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(.tint).padding(.trailing, 4).accessibilityHidden(true)
                switch updates.download {
                case .none: Text("Remuse \(release.version) is available")
                case .loading: Text("Downloading Remuse \(release.version)…")
                case .opened: Text("Quit Remuse, then drag the new version to Applications and choose Replace.")
                case .failed(let text): Text(text).foregroundStyle(Readable(color: .red)).textSelection(.enabled)
                }
                Spacer()
                UpdateButtons(updates: updates, release: release)
                if case .loading = updates.download {} else {
                    IconButton("Later. Remuse tells you again when it starts the next time.", "xmark") { updates.isHidden = true }
                }
            }
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
            .transition(.move(edge: .bottom).combined(with: .opacity))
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
            ProgressView(value: value).frame(width: 140)
            IconButton("Cancel the download", "stop.fill") { updates.cancel() }
        case .opened(let file):
            IconButton("Open the disk image again", "externaldrive") { if !NSWorkspace.shared.open(file) { updates.downloadAndOpen() } }
            IconButton("Quit Remuse", "power") { NSApp.terminate(nil) }
        case .none, .failed:
            IconButton("What's new, on GitHub", "list.bullet") { NSWorkspace.shared.open(release.page) }
            if release.hasInstaller {
                IconButton(updates.download == .none ? "Download and open" : "Try again", updates.download == .none ? "arrow.down.circle" : "arrow.clockwise") { updates.downloadAndOpen() }
            }
        }
    }
}

/// A small button without a frame, that shows its background when the pointer is on it
struct IconButton: View {
    let title: String, symbol: String
    let action: () -> Void
    @State private var isHovered = false

    init(_ title: String, _ symbol: String, action: @escaping () -> Void) { (self.title, self.symbol, self.action) = (title, symbol, action) }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 26, height: 24)
                .background(.quaternary.opacity(isHovered ? 1 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// In the Remuse menu
struct UpdateCommands: View {
    let updates: UpdateModel
    let showWindow: () -> NSWindow?
    @AppStorage(Preferences.checksForUpdatesKey) private var isAutomatic = true

    var body: some View {
        Button("Check for Updates…") { updates.checkNow(showWindow: showWindow) }.disabled(updates.isChecking)
        Toggle("Check for Updates Automatically", isOn: $isAutomatic)
    }
}

/// In the settings
struct UpdateSection: View {
    let updates: UpdateModel
    @AppStorage(Preferences.checksForUpdatesKey) private var checksForUpdates = true

    var body: some View {
        Section {
            Toggle("Check for updates automatically", isOn: $checksForUpdates)
            LabeledContent {
                Button("Check Now") { updates.isHidden = false; Task { await updates.check() } }.disabled(updates.isChecking || updates.commitDate == nil)
            } label: {
                Text("Version \(updates.version)")
                Text(updates.status)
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
}
