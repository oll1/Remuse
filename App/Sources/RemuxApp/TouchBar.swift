import AppKit
import Observation
import RemuxCore
import SwiftUI

/// Queue and progress in the Touch Bar. macOS shows it while the app is in front.
@MainActor
final class QueueTouchBar: NSObject, NSTouchBarDelegate {
    private let model: QueueModel
    private let button = NSButton(title: "", target: nil, action: nil)
    private static let start = NSTouchBarItem.Identifier("io.github.oll1.remuse.start")
    private static let status = NSTouchBarItem.Identifier("io.github.oll1.remuse.status")

    init(model: QueueModel) {
        self.model = model
        super.init()
        button.target = self
        button.action = #selector(startOrStop)
        updateButton()
    }

    func makeTouchBar() -> NSTouchBar {
        let bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = [Self.start, Self.status, .otherItemsProxy]
        return bar
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: identifier)
        switch identifier {
        case Self.start: item.view = button
        case Self.status:
            let view = NSHostingView(rootView: TouchBarStatus(model: model))
            view.setContentHuggingPriority(.defaultLow, for: .horizontal)
            item.view = view
        default: return nil
        }
        return item
    }

    @objc private func startOrStop() {
        if model.isRunning { model.stop() } else { model.start() }
    }

    /// Called again whenever something it reads from the model changes
    private func updateButton() {
        withObservationTracking {
            let running = model.isRunning
            button.image = NSImage(systemSymbolName: running ? "stop.fill" : "play.fill", accessibilityDescription: running ? "Stop" : "Start")
            button.bezelColor = running ? .systemRed : model.hasWork ? .systemGreen : nil
            button.isEnabled = running || model.hasWork
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateButton() }
        }
    }
}

struct TouchBarStatus: View {
    let model: QueueModel

    var body: some View {
        HStack(spacing: 12) {
            let item = model.items.first(where: \.isWorking)
            if let name = item?.name ?? model.disc.rippingName, let progress = item?.progress ?? model.disc.progress {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(detail(progress)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                    .font(.system(size: 12)).monospacedDigit()
                    // Drawn by hand: the normal bar turns gray in the Touch Bar
                    GeometryReader { g in
                        Capsule().fill(.white.opacity(0.2))
                        Capsule().fill(.blue).frame(width: max(4, g.size.width * progress.fraction))
                    }
                    .frame(height: 4)
                }
            } else {
                Text(idleText).font(.system(size: 14)).lineLimit(1)
                Spacer(minLength: 0)
            }
            if item != nil, let rip = model.disc.progress, model.disc.isRipping {
                Text("Rip \(Int(rip.fraction * 100)) %").font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            if !model.items.isEmpty { queue }
        }
        .foregroundStyle(.white)
        .frame(minWidth: 200, idealWidth: 560, maxWidth: .infinity, minHeight: 30, maxHeight: 30)
        .environment(\.colorScheme, .dark)
    }

    private func detail(_ p: ConversionProgress) -> String {
        "\(p.step) · \(Int(p.fraction * 100)) %" + (p.secondsLeft.map { " · \(formatDuration($0)) left" } ?? "")
    }

    /// One mark per file, or only numbers for a long queue
    @ViewBuilder private var queue: some View {
        let finished = model.items.count { $0.mark == .finished || $0.mark == .problem }
        if model.items.count <= 16 {
            HStack(spacing: 3) {
                ForEach(model.items) { RoundedRectangle(cornerRadius: 2).fill($0.mark.color).frame(width: 6, height: 16) }
            }
        }
        // Without a running file, the text on the left says it already
        if finished > 0, model.items.contains(where: \.isWorking) {
            Text("\(finished) of \(model.items.count)").font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
        }
    }

    private var idleText: String {
        func files(_ n: Int) -> String { "\(n) file\(n == 1 ? "" : "s")" }
        let ready = model.items.count(where: \.isReady), problems = model.items.count { $0.mark == .problem }
        let finished = model.items.count { $0.mark == .finished }
        if model.tab == .rip, model.disc.state == .reading { return "Reading disc…" }
        if model.tab == .rip, model.items.isEmpty, model.disc.state == .ready { return model.disc.touchBarText }
        if model.items.isEmpty { return "Drop MKV files into the window" }
        if ready > 0 { return "\(files(ready)) ready" }
        if model.items.contains(where: { $0.state == .reading || $0.isLookingUp }) { return "Reading files…" }
        if problems > 0 { return "\(files(problems)) with a problem" + (finished > 0 ? ", \(finished) finished" : "") }
        return finished > 0 ? "Finished: \(files(finished))" : "Nothing to do"
    }
}

extension QueueItem {
    enum Mark {
        case waiting, running, finished, problem
        var color: Color {
            switch self {
            case .waiting: .white.opacity(0.3)
            case .running: .blue
            case .finished: .green
            case .problem: .orange
            }
        }
    }
    var mark: Mark {
        switch state {
        case .running: .running
        case .done where fullCheck == .running: .running
        case .done where fullCheck?.isProblem == true: .problem
        case .ready where existing != nil: .finished
        case .done(let result): result.quality.isDifferent ? .problem : .finished
        case .updated: .finished
        case .failed, .unreadable: .problem
        case .ready where isSkipped: .problem
        case .reading, .ready: .waiting
        }
    }
}
