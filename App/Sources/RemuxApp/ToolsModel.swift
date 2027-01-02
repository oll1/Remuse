import AppKit
import Observation
import RemuxCore
import SwiftUI

/// The programs that Remuse needs. Checked at the start and whenever the app comes to the front.
@MainActor @Observable
final class ToolsModel {
    /// Nil until the first check
    private(set) var ffmpeg: ToolStatus?
    private(set) var makeMKV = ToolStatus.makeMKV()
    /// Optional, for checksums and details in MKVs
    private(set) var mkvToolNix: ToolStatus?
    private(set) var doviTool: ToolStatus?
    /// Also when the included one is used because it is not older
    private(set) var hasDoviToolInstalled = false
    private(set) var isChecking = false
    private(set) var hasHomebrew = ToolStatus.hasHomebrew
    /// How to install what is missing
    var showsHelp = false
    @ObservationIgnored private var wasChecked = false
    @ObservationIgnored var onRepaired: (ToolsModel) -> Void = { _ in }

    /// Without those that were not checked yet
    var missing: [ToolStatus] { [ffmpeg, makeMKV, mkvToolNix].compactMap { $0 }.filter { !$0.works } }

    func check() {
        guard !isChecking else { return }
        isChecking = true
        Task {
            let before = (ffmpeg?.works, makeMKV.works)
            makeMKV = .makeMKV()
            ffmpeg = await .ffmpeg()
            mkvToolNix = await .mkvToolNix()
            doviTool = await .doviTool()
            hasHomebrew = ToolStatus.hasHomebrew
            hasDoviToolInstalled = (try? Tools.locate("dovi_tool")) != nil
            isChecking = false
            if !wasChecked, !missing.isEmpty, Preferences.showsMissingPrograms { showsHelp = true }
            wasChecked = true
            if (before.0 == false && ffmpeg?.works == true) || (!before.1 && makeMKV.works) { onRepaired(self) }
        }
    }
}

/// Shown at the bottom of the window while ffmpeg is missing
struct ToolNotice: View {
    let tools: ToolsModel

    var body: some View {
        if let status = tools.ffmpeg, !status.works {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.state == .missing ? "\(status.name) is missing" : "\(status.name) does not start").font(.headline)
                    Text("Remuse needs it to read and convert videos.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("How to Install…") { tools.showsHelp = true }
                Button("Check Again") { tools.check() }.disabled(tools.isChecking)
            }
            .font(.callout)
            .padding()
            .background(.orange.opacity(0.12))
            .background(.background)
            .overlay(alignment: .top) { Divider() }
        }
    }
}

/// How to install what is missing. Shown at the start, and from the Remuse menu.
struct InstallView: View {
    let tools: ToolsModel
    @AppStorage(Preferences.showsMissingProgramsKey) private var showsAtStart = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tools.missing.isEmpty ? "All programs are installed" : tools.missing.contains { $0.state == .missing } ? "Some programs are missing" : "Some programs don't start").font(.title2.bold())
                Text("Remuse uses these programs. Only dovi_tool is included.").foregroundStyle(.secondary)
            }
            row(tools.ffmpeg, "ffmpeg", "Needed to read and convert videos.")
            row(tools.makeMKV, "MakeMKV", "Only needed to rip discs.")
            row(tools.mkvToolNix, "MKVToolNix", "Only needed to add details and checksums to MKVs.")
            row(tools.doviTool, "dovi_tool", tools.doviTool?.isIncluded == false ? "Converts Dolby Vision." : "Converts Dolby Vision. Already included in Remuse.")
            if !tools.missing.isEmpty {
                Divider()
                let commands = ToolStatus.commands(for: tools.missing)
                if !commands.isEmpty { terminal(commands.joined(separator: "\n")) }
                if !tools.makeMKV.works { makeMKV }
            }
            if !tools.hasDoviToolInstalled {
                Divider()
                doviTool
            }
            Divider()
            HStack {
                Toggle("Show at start when something is missing", isOn: $showsAtStart)
                Spacer()
                if tools.isChecking { ProgressView().controlSize(.small) }
                Button("Check Again") { tools.check() }.disabled(tools.isChecking)
                Button("Done") { tools.showsHelp = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ status: ToolStatus?, _ name: String, _ purpose: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: status?.works == true ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(Readable(color: status?.works == true ? .green : .orange)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text(purpose).foregroundStyle(.secondary)
                if case .broken(let text) = status?.state { Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled) }
            }
            Spacer()
            switch status?.state {
            case .found(let version): Text(version).foregroundStyle(.secondary)
            case .missing: Text("Missing")
            case .broken: Text("Does not start")
            case nil: Text("Checking…").foregroundStyle(.secondary)
            }
        }
    }

    private func terminal(_ command: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Install with Homebrew").font(.headline)
            if !tools.hasHomebrew { homebrew("Homebrew is missing too. Install it first, as described on its website.") }
            Text("Copy this, paste it into Terminal and press Return:").foregroundStyle(.secondary)
            box(command)
        }
    }

    /// Not a part of the command above, because nothing is missing without it
    private var doviTool: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Optional: dovi_tool from Homebrew").font(.headline)
            Text("You get new versions without waiting for a new Remuse. It is only used when it is newer than the included one.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // Already said above when something else is missing
            if !tools.hasHomebrew, ToolStatus.commands(for: tools.missing).isEmpty { homebrew("This needs Homebrew.") }
            box("brew install dovi_tool")
        }
    }

    private func homebrew(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Link("Get Homebrew", destination: URL(string: "https://brew.sh")!)
        }
    }

    private func box(_ command: String) -> some View {
        HStack {
            Text(command).font(.body.monospaced()).textSelection(.enabled)
            Spacer()
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            Button("Open Terminal") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")) }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var makeMKV: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Install MakeMKV").font(.headline)
                Text("Download it, drag it to the Applications folder and open it once to set it up. If macOS blocks it, allow it in System Settings > Privacy & Security.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Link("Get MakeMKV", destination: URL(string: "https://www.makemkv.com/download/")!)
        }
    }
}

/// Version and location in the settings
struct ToolRow: View {
    let name: String
    let status: ToolStatus?

    var body: some View {
        LabeledContent {
            switch status?.state {
            case .found(let version): Text(version)
            case .missing: Text("Not found").foregroundStyle(.orange)
            case .broken: Text("Does not start").foregroundStyle(.orange)
            case nil: ProgressView().controlSize(.small)
            }
        } label: {
            Text(name)
            if let status, !status.path.isEmpty { Text(status.path).textSelection(.enabled) }
            if case .broken(let text) = status?.state { Text(text).lineLimit(3).textSelection(.enabled) }
        }
    }
}
