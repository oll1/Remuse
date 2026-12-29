import RemuxCore
import SwiftUI

/// Converting, ripping and looking into files, each with its own view
/// The view icons are at the left since December 29, 2026. How to put them back in the middle: "Decisions" in RUNBOOK.md
struct ContentView: View {
    @Bindable var model: QueueModel

    var body: some View {
        Group {
            switch model.tab {
            case .convert: QueueView(model: model)
            case .rip: DiscView(model: model, disc: model.disc)
            case .info: InfoView(model: model, info: model.info)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                ToolNotice(tools: model.tools)
                UpdateNotice(updates: model.updates)
                OtherWork(model: model)
            }
        }
        .toolbar {
            // Next to the sidebar button in the Convert view, see QueueView
            if model.tab != .convert { ToolbarItem(placement: .navigation) { TabPicker(model: model) } }
        }
        .modifier(HiddenTitle())
        .frame(minWidth: 760, minHeight: 480)
    }
}

struct TabPicker: View {
    @Bindable var model: QueueModel

    var body: some View {
        Picker("View", selection: $model.tab) {
            Image(systemName: "film.stack").accessibilityLabel("Convert").tag(QueueModel.Tab.convert)
            Image(systemName: "opticaldisc").accessibilityLabel("Rip").tag(QueueModel.Tab.rip)
            Image(systemName: "info.circle").accessibilityLabel("Info").tag(QueueModel.Tab.info)
        }
        .pickerStyle(.segmented)
        .help("Convert files (⌘1), rip a disc (⌘2) or look into files and compare them (⌘3)")
    }
}

/// The name stays in the Window menu
private struct HiddenTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) { content.toolbar(removing: .title) } else { content.navigationTitle("") }
    }
}

/// What is going on in the other views. A click opens them.
struct OtherWork: View {
    let model: QueueModel

    var body: some View {
        if model.tab != .convert, let item = model.items.first(where: \.isWorking) {
            row(item.state == .running ? "Converting" : "Checking", item.name, item.progress) { model.selection = item.id; model.tab = .convert }
        }
        if model.tab != .rip, model.disc.isRipping, let progress = model.disc.progress {
            row("Ripping", model.disc.rippingName ?? "", progress) { model.tab = .rip }
        }
    }

    private func row(_ what: String, _ name: String, _ progress: ConversionProgress, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Text("\(what) \(name)").lineLimit(1).truncationMode(.middle)
                ProgressView(value: progress.fraction).frame(width: 140)
                Text("\(Int(progress.fraction * 100)) %").foregroundStyle(.secondary)
                Spacer()
                Text("Show").foregroundStyle(.tint)
            }
            .font(.callout).monospacedDigit()
            .padding(.horizontal).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct QueueView: View {
    @Bindable var model: QueueModel
    @State private var isDropTarget = false
    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $model.selection) {
                ForEach(model.items) { item in
                    QueueRow(item: item)
                        .contextMenu {
                            if case .done(let result) = item.state {
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result.file]) }
                                if !item.isOriginalRemoved { Button("Compare with the Original") { model.showInfo([item.url, result.file]) } }
                            }
                            if let file = item.existing {
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                                Button("Compare with the Original") { model.showInfo([item.url, file]) }
                            }
                            if !item.isOriginalRemoved { Button("Show Info") { model.showInfo([item.url]) } }
                            Button("Remove from Queue") { model.remove(item) }.disabled(item.isWorking)
                        }
                }
            }
            .onDeleteCommand { if let item = model.selected { model.remove(item) } }
            // With less, the view picker doesn't fit above the list
            .navigationSplitViewColumnWidth(min: 270, ideal: 300)
            .toolbar {
                // Extra space to move it further left pushes it out of the toolbar
                if columns != .detailOnly { ToolbarItem { TabPicker(model: model) } }
            }
        } detail: {
            if let item = model.selected {
                ItemView(model: model, item: item).id(item.id)
            } else {
                ContentUnavailableView {
                    Label("Drop MKV files here", systemImage: "film.stack")
                } description: {
                    Text("You can add several files or a whole folder. Finished MP4s can be added to update their details. For discs, switch to the disc view at the top.")
                } actions: {
                    Button("Add Files…") { model.chooseFiles() }
                }
            }
        }
        .overlay {
            if isDropTarget { RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 3).padding(4).allowsHitTesting(false) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls)
            return true
        } isTargeted: { isDropTarget = $0 }
        .toolbar {
            // Without the sidebar, its place is in the window
            if columns == .detailOnly { ToolbarItem(placement: .navigation) { TabPicker(model: model) } }
            // The window design before macOS 26 puts the buttons right next to the view picker. ToolbarSpacer ends up on the wrong side of it.
            ToolbarItem { Spacer() }
            ToolbarItemGroup {
                Button("Add Files", systemImage: "plus") { model.chooseFiles() }
                Button("Remove Finished", systemImage: "checkmark.circle.badge.xmark") { model.removeFinished() }
                    .help("Remove finished and already converted files from the queue")
                Button("Clear Queue", systemImage: "trash") { model.clear() }
                    .help("Remove all files from the queue. The files themselves are kept.")
                    .disabled(!model.items.contains { !$0.isWorking })
                if model.isRunning {
                    Button("Stop", systemImage: "stop.fill") { model.stop() }.help("Stop converting")
                }
                if !model.isRunning || model.canStart {
                    Button("Start", systemImage: "play.fill") { model.start() }
                        .help("Convert all files in the queue")
                        .disabled(!model.canStart)
                }
            }
        }
    }
}

/// White on the blue background of a selected row, where colors are hard to read.
/// Only known while drawing: the row itself is not told.
struct Readable: ShapeStyle {
    let color: Color
    func resolve(in environment: EnvironmentValues) -> Color { environment.backgroundProminence == .increased ? .white : color }
}

/// Drawn by hand: the normal bar is blue on the blue background of a selected row
struct RowProgress: View {
    let fraction: Double

    var body: some View {
        GeometryReader { g in
            Capsule().fill(Readable(color: .secondary)).opacity(0.3)
            Capsule().fill(Readable(color: .accentColor)).frame(width: max(5, g.size.width * fraction))
        }
        .frame(height: 5)
        .padding(.vertical, 3)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(fraction * 100)) %")
    }
}

struct QueueRow: View {
    let item: QueueItem

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            icon.frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).lineLimit(2)
                switch item.state {
                case .reading: status("Reading file…")
                case .ready where item.hasWrongEpisode && item.existing == nil: status(EpisodeLengths.text(item.fittingEpisodes), .orange)
                case .ready where item.onlyUpdates: status(item.hasUpdates ? "Will be updated" : item.isLookingUp ? "Looking for missing details…" : "Nothing to update")
                case .updated: status("Updated", .green)
                case .ready where item.existing != nil: status("Already converted")
                case .ready: status(item.problem ?? "Ready", item.problem == nil ? .secondary : .orange)
                case .running:
                    RowProgress(fraction: item.progress.fraction)
                    status("\(item.progress.step) · \(Int(item.progress.fraction * 100)) %")
                case .done where item.fullCheck == .running:
                    RowProgress(fraction: item.progress.fraction)
                    status("Checking the copy · \(Int(item.progress.fraction * 100)) %")
                case .done where item.fullCheck?.isProblem == true:
                    status(item.fullCheck == .different ? "The copy is damaged" : "The copy could not be checked", item.fullCheck == .different ? .red : .orange)
                case .done(let result) where item.fullCheck == .waiting && !result.quality.isDifferent: status("Finished · copy will be checked")
                case .done(let result):
                    if result.quality.isDifferent { status("Not identical to the original", .orange) }
                    else { status(result.quality.isIdentical ? "Finished · bit-identical" : "Finished", result.quality.isIdentical ? .green : .secondary) }
                case .failed(let text), .unreadable(let text): status(text, .red)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func status(_ text: String, _ color: Color = .secondary) -> some View {
        Text(text).font(.caption).foregroundStyle(Readable(color: color)).lineLimit(2).help(text)
    }

    @ViewBuilder private var icon: some View {
        switch item.state {
        case .reading, .running: ProgressView().controlSize(.small)
        case .done where item.fullCheck == .running: ProgressView().controlSize(.small)
        case .done where item.fullCheck?.isProblem == true:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Readable(color: item.fullCheck == .different ? .red : .orange))
        case .ready where item.existing != nil: Image(systemName: "checkmark.circle").foregroundStyle(Readable(color: .secondary))
        case .ready where item.isSkipped: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Readable(color: .orange))
        case .ready: Image(systemName: item.settings.kind == .movie ? "film" : "tv").foregroundStyle(Readable(color: .secondary))
        case .updated: Image(systemName: "checkmark.circle.fill").foregroundStyle(Readable(color: .green))
        case .ready where item.onlyUpdates: Image(systemName: item.hasUpdates ? "square.and.pencil" : "checkmark.circle").foregroundStyle(Readable(color: .secondary))
        case .done(let result):
            Image(systemName: result.quality.isDifferent ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(Readable(color: result.quality.isDifferent ? .orange : .green))
        case .failed, .unreadable: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Readable(color: .red))
        }
    }
}
