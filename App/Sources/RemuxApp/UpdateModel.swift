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
                Text("Version \(release.version) of Remuse is available.")
                Spacer()
                Link("Open Download Page", destination: release.page)
                Button("Later") { updates.isHidden = true }.help("Remuse tells you again when it starts the next time")
            }
            .font(.callout)
            .padding(.horizontal).padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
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
            if case .newer(let release) = updates.answer { Link("Download version \(release.version)", destination: release.page) }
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
