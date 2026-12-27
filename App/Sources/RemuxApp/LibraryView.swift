import RemuxCore
import SwiftUI

/// A folder as a table. A double-click opens a file in the Info view.
struct LibraryView: View {
    let model: QueueModel
    @Bindable var library: LibraryModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if library.rows.isEmpty {
                Spacer()
            } else {
                table
                if let row = library.selected.first, library.selected.count == 1 {
                    Divider()
                    details(row)
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(library.folders.map(\.lastPathComponent).joined(separator: ", ")).font(.headline).lineLimit(1).truncationMode(.middle)
                    .help(library.folders.map { $0.path(percentEncoded: false) }.joined(separator: "\n"))
                Button("Close", systemImage: "xmark.circle.fill") { library.close() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Close this list")
                Spacer()
                if library.step == nil, !library.rows.isEmpty {
                    Picker("Show", selection: $library.filter) { ForEach(LibraryModel.Filter.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            if let step = library.step {
                HStack {
                    switch step {
                    case .searching: ProgressView().controlSize(.small); Text("Looking for videos…")
                    case .reading:
                        ProgressView(value: Double(library.done), total: Double(max(1, library.total))).frame(width: 160)
                        Text("\(library.done) of \(library.total) files read").monospacedDigit()
                    case .asking: ProgressView().controlSize(.small); Text("Asking TMDB for the episodes…")
                    }
                    Button("Stop") { library.stop() }
                }
                .font(.callout).foregroundStyle(.secondary)
            } else if !library.rows.isEmpty {
                Text(library.summary).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let note = library.note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    private var table: some View {
        Table(library.shown, selection: $library.selection, sortOrder: $library.order) {
            TableColumn("Name", value: \.order) { row in
                HStack(spacing: 6) {
                    icon(row).frame(width: 16)
                    Text(row.name).foregroundStyle(row.file == nil ? .secondary : .primary).lineLimit(1).help(row.name)
                }
            }
            .width(min: 180, ideal: 330)
            TableColumn("Score", value: \.points) { row in Text(row.points < 0 ? "" : "\(row.points)").monospacedDigit() }.width(58)
            TableColumn("Video", value: \.picture) { row in Text(row.picture).lineLimit(1).help(row.picture) }.width(min: 70, ideal: 140)
            TableColumn("Sound", value: \.sound) { row in Text(row.sound).lineLimit(1).help(row.sound) }.width(min: 70, ideal: 150)
            TableColumn("Apple", value: \.apple) { row in Text(row.apple).help("Plays on Apple devices") }.width(52)
            TableColumn("Size", value: \.bytes) { row in Text(row.bytes > 0 ? FileReport.sizeText(row.bytes) : "").monospacedDigit() }.width(70)
            TableColumn("Worth a Look", value: \.problemCount) { row in
                Text(row.missing > 0 ? "Missing" : row.notes).foregroundStyle(.secondary).lineLimit(1).help(row.notes)
            }
            .width(min: 100, ideal: 220)
        }
        .contextMenu(forSelectionType: Library.Row.ID.self) { ids in
            let files = library.rows.filter { ids.contains($0.id) }.compactMap(\.file)
            if files.count == 1 { Button("Show Info") { model.info.show([files[0].url]) } }
            if let pair = library.toCompare(ids) { Button("Compare") { model.info.show(pair) } }
            if !files.isEmpty {
                Button("Add to the Queue") {
                    model.add(files.map(\.url))
                    model.tab = .convert
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files.map(\.url)) }
            }
        } primaryAction: { ids in
            if let url = library.rows.first(where: { ids.contains($0.id) && $0.file != nil })?.file?.url { model.info.show([url]) }
        }
    }

    /// Of the selected row, with room for everything
    @ViewBuilder private func details(_ row: Library.Row) -> some View {
        if let file = row.file {
            VStack(alignment: .leading, spacing: 6) {
                Text(row.name).font(.headline).textSelection(.enabled)
                if let error = file.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                if let text = row.copyText { Label(text, systemImage: "doc.on.doc").help(row.others.map(\.lastPathComponent).joined(separator: "\n")) }
                ForEach(row.problems) { problem in
                    Label { Text(problem.text) } icon: {
                        Image(systemName: problem.canBeFixed ? "wrench.adjustable" : "exclamationmark.circle").foregroundStyle(.orange)
                    }
                }
                HStack {
                    Button("Show Info") { model.info.show([file.url]) }
                    if let pair = library.toCompare([row.id]) { Button("Compare Copies") { model.info.show(pair) } }
                    if row.problems.contains(where: \.canBeFixed) {
                        Button("Fix in the Queue") { model.showInQueue(file.url) }.help("The points with a wrench can be repaired without converting again")
                    }
                    Button("Play") { NSWorkspace.shared.open(file.url) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                }
                .padding(.top, 2)
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
    }

    @ViewBuilder private func icon(_ row: Library.Row) -> some View {
        if row.missing > 0 { Image(systemName: "questionmark.square.dashed").foregroundStyle(Readable(color: .orange)).accessibilityLabel("Missing") }
        else if row.file?.error != nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Readable(color: .red)).accessibilityLabel("Can't be read") }
        else if row.file?.report == nil { Image(systemName: "clock").foregroundStyle(Readable(color: .secondary)).accessibilityLabel("Not read yet") }
        else if !row.others.isEmpty { Image(systemName: row.copy == .best ? "star.fill" : "doc.on.doc").foregroundStyle(Readable(color: row.copy == .best ? .green : .secondary)).accessibilityLabel(row.copyText ?? "") }
        else if !row.problems.isEmpty { Image(systemName: "exclamationmark.circle").foregroundStyle(Readable(color: .orange)).accessibilityLabel("Worth a look") }
        else { Image(systemName: "checkmark.circle").foregroundStyle(Readable(color: .green)).accessibilityLabel("Fine") }
    }
}
