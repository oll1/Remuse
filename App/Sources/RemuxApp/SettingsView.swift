import RemuxCore
import SwiftUI

struct SettingsView: View {
    @Bindable var model: QueueModel
    private var tools: ToolsModel { model.tools }
    @AppStorage(Preferences.checkCopiesKey) private var checkCopies = false
    @AppStorage(Preferences.removeOriginalKey) private var removeOriginal = false
    @AppStorage(Preferences.keepDolbyVisionKey) private var keepDolbyVision = true
    @AppStorage(Preferences.keepTrueHDKey) private var keepTrueHD = false
    @AppStorage(Preferences.readDiscsKey) private var readDiscs = true
    @State private var key = Preferences.tmdbKey ?? ""
    @State private var keyStatus = Preferences.tmdbKeyStatus
    @State private var keyLocation = Preferences.keyLocation
    @State private var message = ""

    /// Nil when the key was found or is missing
    private var keyProblem: String? {
        switch keyStatus {
        case .found, .missing: nil
        case .denied: "A key is saved, but Remuse was denied access to it. Try again and choose Always Allow, or enter the key again."
        case .unreadable(let reason): "The key could not be read from the keychain: \(reason)"
        }
    }

    var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            titles.tabItem { Label("Titles", systemImage: "text.magnifyingglass") }
            programs.tabItem { Label("Programs", systemImage: "terminal") }
        }
        .onAppear {
            tools.check()
            showKeyStatus()
        }
    }

    var general: some View {
        page {
            Section {
                Toggle("Replace existing files", isOn: $model.replaceExisting)
                Toggle(isOn: $checkCopies) {
                    Text("Check all of each copy on other drives")
                    Text("Reads MP4s back from the NAS or USB disk after the other files are finished. Otherwise only parts are compared.")
                }
                Toggle("Remove the original after converting", isOn: $removeOriginal)
            } header: {
                Text("Output")
            } footer: {
                Text("Originals are only removed when video and audio of the MP4 are bit-identical, not after a test, with Dolby Vision, or after a 7.1 mixdown or E-AC-3 without the original track. They go to the Trash. On drives without a Trash, such as most network drives, they are deleted at once. Audio and subtitle tracks that you didn't convert are lost, and subtitles are not checked. With the check of the copy turned on, originals are only removed after it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("New files in the queue") {
                Toggle("Keep Dolby Vision of discs", isOn: $keepDolbyVision)
                Toggle("Also keep the original TrueHD or Atmos track", isOn: $keepTrueHD)
            }
            Section("Discs") { Toggle("Read discs automatically in the Rip view", isOn: $readDiscs) }
            UpdateSection(updates: model.updates)
        }
    }

    var titles: some View {
        page {
            Section {
                SecureField("API key", text: $key)
                HStack {
                    // Saving an empty field removes the key, which must not happen to one that just can't be read
                    Button("Save and Test") { save() }.disabled(keyProblem != nil && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Text(message.isEmpty && keyStatus == .missing ? "No key is saved." : message).foregroundStyle(.secondary)
                }
                if let keyProblem {
                    HStack {
                        Label(keyProblem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Spacer()
                        Button("Try Again") { readAgain() }
                    }
                }
                if let keyLocation {
                    LabeledContent("Saved in", value: keyLocation.keychain)
                    LabeledContent("Name of the entry", value: keyLocation.entry).textSelection(.enabled)
                }
                Link("Get a free key at themoviedb.org", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
            } header: {
                Text("Titles and descriptions (TMDB)")
            } footer: {
                Text("With a key, titles from file names, names of discs and titles you type are sent to TMDB to find descriptions, dates, genres and episode titles. \(Preferences.syncsKey ? "The key is stored in iCloud Keychain and shared with Remuse on your other Macs. Removing it removes it there too." : "The key is stored in the keychain of this Mac.")\nThis product uses the TMDB API but is not endorsed or certified by TMDB.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    var programs: some View {
        page {
            Section {
                ToolRow(name: "ffmpeg", status: tools.ffmpeg)
                ToolRow(name: "MakeMKV", status: tools.makeMKV)
                ToolRow(name: "MKVToolNix", status: tools.mkvToolNix)
                ToolRow(name: "dovi_tool", status: tools.doviTool)
            } header: {
                Text("Programs used by Remuse")
            } footer: {
                Text("MakeMKV is only needed for discs, MKVToolNix only to add checksums and details to MKVs. Install that one in Terminal with: brew install mkvtoolnix\ndovi_tool converts Dolby Vision. A newer version from Homebrew is used instead of the included one.").textSelection(.enabled).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Each tab has its own height
    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        Form(content: content).formStyle(.grouped).frame(width: 480).fixedSize(horizontal: false, vertical: true)
    }

    private func showKeyStatus() {
        keyStatus = Preferences.tmdbKeyStatus
        keyLocation = Preferences.keyLocation
    }

    private func readAgain() {
        message = ""
        Preferences.readTMDBKey()
        showKeyStatus()
        if case .found(let found) = keyStatus { key = found }
    }

    private func save() {
        defer { showKeyStatus() }
        guard Preferences.setTMDBKey(key) else { message = "The keychain did not accept the key."; return }
        guard let key = Preferences.tmdbKey else { message = "Key removed."; return }
        message = "Testing…"
        Task {
            do {
                _ = try await TMDB(key: key).search("Suzume", kind: .movie)
                message = "The key works."
            } catch { message = error.localizedDescription }
        }
    }
}
