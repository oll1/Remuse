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
            } else if library.isFiltered, library.shown.isEmpty {
                ContentUnavailableView {
                    Label("Nothing found", systemImage: "magnifyingglass")
                } description: { Text("No file fits the search and filters.") } actions: { Button("Show All Files") { library.clearSearch() } }
                .frame(maxHeight: .infinity)
            } else if library.layout == .covers {
                CoversView(model: model, library: library)
            } else {
                table
                if let row = library.selected.first, library.selected.count == 1 {
                    Divider()
                    details(row)
                }
            }
        }
        .sheet(isPresented: $library.isRenaming) { RenameView(library: library) }
        .sheet(isPresented: $library.isCopying) { CopyDetailsView(library: library) }
        .sheet(isPresented: $library.isReloading) { ReloadListView(library: library) }
        .sheet(isPresented: $library.showsOverview) { OverviewView(library: library) { model.info.show([$0]) } }
        .sheet(isPresented: $library.showsUpgrades) { UpgradesView(library: library) }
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
                    case .looking:
                        ProgressView(value: Double(library.done), total: Double(max(1, library.total))).frame(width: 160)
                        Text("\(library.done) of \(library.total) files compared with TMDB").monospacedDigit()
                    case .checking, .copying, .writing:
                        ProgressView(value: library.progress.fraction).frame(width: 160)
                        Text(library.progress.step + (library.progress.secondsLeft.map { " · \(formatDuration($0)) left" } ?? "")).monospacedDigit().fixedSize()
                        Text(library.progress.detail).lineLimit(1).truncationMode(.middle)
                    case .renaming: ProgressView().controlSize(.small); Text("Renaming…")
                    }
                    if step != .renaming { Button("Stop") { library.stop() } }
                }
                .font(.callout).foregroundStyle(.secondary)
            } else if !library.rows.isEmpty {
                Text(library.summary).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if !library.rows.isEmpty { LibrarySearch(library: library) }
            if let note = library.note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    @TableColumnBuilder<Library.Row, KeyPathComparator<Library.Row>>
    private var columns: some TableColumnContent<Library.Row, KeyPathComparator<Library.Row>> {
        TableColumn("Name", value: \.order) { row in
            HStack(spacing: 6) {
                icon(row).frame(width: 16)
                Text(row.name).fontWeight(row.heading == nil ? .regular : .semibold).foregroundStyle(row.missing > 0 ? .secondary : .primary).lineLimit(1).help(row.name)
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

    @ViewBuilder private var table: some View {
        if library.layout == .groups {
            let tree = library.tree
            withMenu(Table(of: Library.Row.self, selection: $library.selection, sortOrder: $library.order) { columns } rows: {
                ForEach(tree) { group in
                    DisclosureTableRow(group.row, isExpanded: isOpen(group)) {
                        ForEach(group.branches) { branch in
                            if branch.branches.isEmpty { TableRow(branch.row) } else {
                                DisclosureTableRow(branch.row, isExpanded: isOpen(branch)) { ForEach(branch.branches) { TableRow($0.row) } }
                            }
                        }
                    }
                }
            })
        } else {
            withMenu(Table(library.shown, selection: $library.selection, sortOrder: $library.order) { columns })
        }
    }
    private func isOpen(_ branch: Library.Branch) -> Binding<Bool> { Binding { library.isOpen(branch.id) } set: { library.open(branch.id, $0) } }

    private func withMenu(_ table: some View) -> some View {
        table
        .contextMenu(forSelectionType: Library.Row.ID.self) { chosen in
            let ids = library.files(chosen), files = library.rows.filter { ids.contains($0.id) }.compactMap(\.file)
            if files.count == 1 { Button("Show Info") { model.info.show([files[0].url]) } }
            if let pair = library.toCompare(ids) { Button("Compare") { model.info.show(pair) } }
            if !files.isEmpty {
                Button("Add to the Queue") {
                    model.add(files.map(\.url))
                    model.tab = .convert
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files.map(\.url)) }
                if files.count == 1, files[0].damage != nil { Button("Repair…") { model.repair.open(files[0].url) }.disabled(library.step != nil) }
                let count = library.reloadable(ids).count
                Button(count > 1 ? "Reload Details of \(count) Files…" : "Reload Details…") { library.findDetails(ids) }.disabled(library.step != nil || count == 0)
                Divider()
                Button("Quick Check for Damage") { library.checkDamage(full: false, only: ids) }.disabled(library.step != nil)
                Button("Full Check for Damage") { library.checkDamage(full: true, only: ids) }.disabled(library.step != nil)
            }
        } primaryAction: { ids in
            if ids.count == 1, let id = ids.first, id.hasPrefix("group ") { return library.open(id, !library.isOpen(id)) }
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
                        let isDamage = problem.text == file.damage
                        Image(systemName: isDamage ? "xmark.octagon.fill" : problem.canBeFixed ? "wrench.adjustable" : "exclamationmark.circle").foregroundStyle(isDamage ? .red : .orange)
                    }
                }
                HStack {
                    if file.damage != nil {
                        Button("Repair…", systemImage: "bandage") { model.repair.open(file.url) }.disabled(library.step != nil).help("From a backup, or by converting the MKV again")
                    }
                    Button("Show Info") { model.info.show([file.url]) }
                    if let pair = library.toCompare([row.id]) { Button("Compare Copies") { model.info.show(pair) } }
                    if row.problems.contains(where: \.canBeFixed) {
                        Button("Fix in the Queue") { model.showInQueue(file.url) }.help("The points with a wrench can be repaired without converting again")
                    }
                    if let new = library.renamings.first(where: { $0.id == file.url }) {
                        Button("Rename") { library.rename([new]) }.disabled(library.step != nil).help("New name: \(new.file.to.lastPathComponent)")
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
        if let heading = row.heading { Image(systemName: heading.isShow ? "tv" : "film").foregroundStyle(Readable(color: .secondary)).accessibilityHidden(true) }
        else if row.missing > 0 { Image(systemName: "questionmark.square.dashed").foregroundStyle(Readable(color: .orange)).accessibilityLabel("Missing") }
        else if row.file?.error != nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Readable(color: .red)).accessibilityLabel("Can't be read") }
        else if row.file?.damage != nil { Image(systemName: "xmark.octagon.fill").foregroundStyle(Readable(color: .red)).accessibilityLabel("Damaged") }
        else if row.file?.report == nil { Image(systemName: "clock").foregroundStyle(Readable(color: .secondary)).accessibilityLabel("Not read yet") }
        else if !row.others.isEmpty { Image(systemName: row.copy == .best ? "star.fill" : "doc.on.doc").foregroundStyle(Readable(color: row.copy == .best ? .green : .secondary)).accessibilityLabel(row.copyText ?? "") }
        else if !row.problems.isEmpty { Image(systemName: "exclamationmark.circle").foregroundStyle(Readable(color: .orange)).accessibilityLabel("Worth a look") }
        else { Image(systemName: "checkmark.circle").foregroundStyle(Readable(color: .green)).accessibilityLabel("Fine") }
    }
}

/// Everything that can be done with the whole list
struct LibraryActions: View {
    @Bindable var library: LibraryModel
    let hasMKVTools: Bool

    var body: some View {
        let scope = library.scope, renamings = library.renamings(scope).count, copies = library.copies(scope).count
        let episodes = library.withoutMP4(episodes: true, scope).count, movies = library.withoutMP4(episodes: false, scope).count, reloads = library.reloadable(scope).count
        Menu("Actions", systemImage: "ellipsis.circle") {
            Button("What Could Be Better…") { library.showsUpgrades = true }
            Divider()
            Text(library.scopeText)
            Button("Rename \(renamings) File\(renamings == 1 ? "" : "s") to Fit Their Details…") { library.isRenaming = true }.disabled(renamings == 0)
            if !library.renamed.isEmpty { Button("Undo the Last Renaming") { library.undoRenaming() } }
            Button("Reload Details of \(reloads) File\(reloads == 1 ? "" : "s")…") { library.findDetails(scope) }.disabled(reloads == 0)
            Divider()
            Button("Add \(episodes) Episode\(episodes == 1 ? "" : "s") without an MP4 to the Queue") { library.convert(episodes: true) }.disabled(episodes == 0)
            Button("Add \(movies) Movie\(movies == 1 ? "" : "s") without an MP4 to the Queue") { library.convert(episodes: false) }.disabled(movies == 0)
            Divider()
            Button("Copy Details to \(copies) MKV\(copies == 1 ? "" : "s")…") { library.isCopying = true }.disabled(copies == 0 || !hasMKVTools)
                .help(hasMKVTools ? "Title, description, cover and so on, from the MP4s to their MKVs" : "Needs MKVToolNix, which can be installed in Terminal with “brew install mkvtoolnix”")
            Divider()
            Button("Quick Check for Damage") { library.checkDamage(full: false, only: scope) }
            Button("Full Check for Damage (reads everything)") { library.checkDamage(full: true, only: scope) }
        }
        .help("Rename, convert or check the files of this list")
        .disabled(library.step != nil || library.rows.isEmpty)
    }
}

/// Old and new names, before anything is changed
struct RenameView: View {
    let library: LibraryModel
    @State private var chosen: Set<URL> = []
    @Environment(\.dismiss) private var dismiss

    private var renamings: [Renaming] { library.renamings(library.scope) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Files").font(.headline)
            Text("The new names come from the details inside the MP4s. Subtitles and pictures with the same name are renamed as well.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(renamings) { item in
                Toggle(isOn: Binding { chosen.contains(item.id) } set: { on in if on { chosen.insert(item.id) } else { chosen.remove(item.id) } }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.file.from.lastPathComponent).foregroundStyle(.secondary)
                        Text(item.file.to.lastPathComponent)
                        if !item.others.isEmpty { Text("and \(item.others.count) more file\(item.others.count == 1 ? "" : "s") with this name").font(.caption).foregroundStyle(.secondary) }
                        if item.isUnsure { Label("Check this one: the details in the file may be the wrong ones.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
                    }
                    .padding(.vertical, 3)
                }
            }
            HStack {
                Button(chosen.count == renamings.count ? "Select None" : "Select All") { chosen = chosen.count == renamings.count ? [] : Set(renamings.map(\.id)) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename \(chosen.count) File\(chosen.count == 1 ? "" : "s")") {
                    let items = renamings.filter { chosen.contains($0.id) }
                    dismiss()
                    library.rename(items)
                }
                .keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
            }
        }
        .padding()
        .frame(width: 680, height: 460)
        .onAppear { chosen = Set(renamings.filter { !$0.isUnsure }.map(\.id)) }
    }
}

/// Which MKVs get what, before anything is changed
struct CopyDetailsView: View {
    let library: LibraryModel
    @State private var chosen: Set<URL> = []
    @State private var linksOrigin = true
    @State private var addsChecksums = true
    @Environment(\.dismiss) private var dismiss

    private var copies: [DetailsCopy] { library.copies(library.scope) }

    /// Without the switch, there is nothing to do for some
    private var items: [DetailsCopy] { copies.filter { $0.isUseful(linksOrigin: linksOrigin, addsChecksums: addsChecksums) } }

    private func what(_ item: DetailsCopy) -> String {
        let all = item.changes + (addsChecksums && item.needsChecksums ? ["Checksums"] : [])
        return all.isEmpty ? "Only the origin is stored in the MP4" : all.joined(separator: ", ")
    }

    var body: some View {
        let selected = items.filter { chosen.contains($0.id) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Copy Details to MKVs").font(.headline)
            Text("The MKVs get the details of their MP4s. What they have already is replaced. Picture and sound are not changed.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(items) { item in
                Toggle(isOn: Binding { chosen.contains(item.id) } set: { on in if on { chosen.insert(item.id) } else { chosen.remove(item.id) } }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.mkv.lastPathComponent)
                        Text("from \(item.mp4.lastPathComponent)").foregroundStyle(.secondary)
                        Text(what(item)).font(.caption).foregroundStyle(.secondary)
                        if let warning = item.warning { Label(warning, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
                    }
                    .padding(.vertical, 3)
                }
            }
            if copies.contains(where: \.needsOrigin) {
                Toggle(isOn: $linksOrigin) {
                    Text("Also store in the MP4s which MKV they belong to")
                    Text("The unique ID of the MKV shows later where an MP4 comes from, and finds the right MKV for a repair.")
                }
            }
            if copies.contains(where: \.needsChecksums) {
                let bytes = selected.filter(\.needsChecksums).reduce(0) { $0 + $1.bytes }
                Toggle(isOn: $addsChecksums) {
                    Text("Add checksums to MKVs that have none")
                    Text("Later, they show whether a file was damaged on the drive. \(bytes > 0 ? "For this, \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) are read once." : "The files are read once for this.")")
                }
            }
            HStack {
                Button(selected.count == items.count ? "Select None" : "Select All") { chosen = selected.count == items.count ? [] : Set(items.map(\.id)) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Copy to \(selected.count) MKV\(selected.count == 1 ? "" : "s")") {
                    dismiss()
                    library.copyDetails(selected, linksOrigin: linksOrigin, addsChecksums: addsChecksums)
                }
                .keyboardShortcut(.defaultAction).disabled(selected.isEmpty)
            }
        }
        .padding()
        .frame(width: 680, height: 560)
        .onAppear { chosen = Set(copies.filter { $0.warning == nil }.map(\.id)) }
    }
}
