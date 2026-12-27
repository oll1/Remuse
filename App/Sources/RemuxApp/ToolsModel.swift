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
    private(set) var isChecking = false
    @ObservationIgnored var onRepaired: (ToolsModel) -> Void = { _ in }

    func check() {
        guard !isChecking else { return }
        isChecking = true
        Task {
            let before = (ffmpeg?.works, makeMKV.works)
            makeMKV = .makeMKV()
            ffmpeg = await .ffmpeg()
            mkvToolNix = await .mkvToolNix()
            doviTool = await .doviTool()
            isChecking = false
            if (before.0 == false && ffmpeg?.works == true) || (!before.1 && makeMKV.works) { onRepaired(self) }
        }
    }
}

/// Shown at the bottom of the window while ffmpeg is missing
struct ToolNotice: View {
    let tools: ToolsModel

    var body: some View {
        if let status = tools.ffmpeg, !status.works {
            let command = status.state == .missing ? "brew install ffmpeg" : "brew reinstall ffmpeg"
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(status.state == .missing ? "\(status.name) is missing" : "\(status.name) does not start").font(.headline)
                    Text("Remuse needs it to read and convert videos. Install it in Terminal with this command, then come back:")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text(command).font(.body.monospaced()).textSelection(.enabled)
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command, forType: .string)
                        }
                        Link("Get Homebrew", destination: URL(string: "https://brew.sh")!).help("The command needs Homebrew")
                    }
                    if case .broken(let text) = status.state { Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled) }
                }
                Spacer()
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
