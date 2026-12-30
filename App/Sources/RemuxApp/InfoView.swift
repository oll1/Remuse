import RemuxCore
import SwiftUI

/// What is inside a file, or the differences between two
struct InfoView: View {
    let model: QueueModel
    @Bindable var info: InfoModel
    @State private var isDropTarget = false
    @State private var asksToCopy = false
    @State private var toClean: InfoFile?

    var body: some View {
        Group {
            if info.files.isEmpty, info.library.isOpen {
                LibraryView(model: model, library: info.library)
            } else if info.files.isEmpty {
                ContentUnavailableView {
                    Label("Drop a video here", systemImage: "info.circle")
                } description: {
                    Text("Shows the video, Dolby Vision, audio, subtitles and details of a file. Drop two files to compare them, such as an MKV and its MP4. Drop a folder to check all of its videos.")
                } actions: {
                    HStack {
                        Button("Open Files…") { info.choose() }
                        Button("Check a Folder…") { info.chooseFolder() }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    header
                    Divider()
                    if info.page == .picture { StillView(info: info, stills: info.stills) } else { table }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: Binding { model.repair.damaged != nil } set: { if !$0 { model.repair.close() } }) { RepairView(repair: model.repair) }
        .sheet(isPresented: Binding { model.reload.url != nil } set: { if !$0 { model.reload.close() } }) { ReloadView(reload: model.reload) }
        .contentShape(Rectangle())
        .overlay {
            if isDropTarget { RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 3).padding(4).allowsHitTesting(false) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            info.add(urls)
            return true
        } isTargeted: { isDropTarget = $0 }
        .toolbar {
            ToolbarItem { Spacer() }
            ToolbarItemGroup {
                if info.library.isOpen, !info.files.isEmpty {
                    Button("Back to the List", systemImage: "list.bullet") { info.closeFiles() }.help("Back to the list of the folder")
                }
                if info.library.isOpen, info.files.isEmpty {
                    LibraryActions(library: info.library, hasMKVTools: model.tools.mkvToolNix?.works == true)
                    Button("Overview", systemImage: "chart.bar.xaxis") { info.library.showsOverview = true }
                        .help("Overview: resolution, HDR and sound of all files, the space each series needs, and the lowest scores").disabled(info.library.rows.isEmpty || info.library.step != nil)
                    Button("Copy List", systemImage: "doc.on.doc") { info.library.copyText() }.help("Copy the list as text, which can be pasted into a table").disabled(info.library.rows.isEmpty)
                    Button("Check Again", systemImage: "arrow.clockwise") { info.library.read() }.help("Look for new and changed files").disabled(info.library.step != nil)
                }
                if !info.files.isEmpty {
                    // There is only one picture
                    if !info.showsEarlier { Picker("Page", selection: $info.page) {
                        Text("Details").tag(InfoModel.Page.details)
                        Text("Picture").tag(InfoModel.Page.picture)
                    }
                    .pickerStyle(.segmented)
                    .help("Show the details or a frame of the video") }
                    copyDetails
                    checksums
                }
                if info.files.count > 1, info.page == .details {
                    Toggle("Only Differences", systemImage: "line.3.horizontal.decrease.circle", isOn: $info.onlyDifferences)
                        .help("Show only what is different")
                }
                Button("Check a Folder", systemImage: "folder.badge.questionmark") { info.chooseFolder() }.help("Check all videos of a folder")
                Button("Open Files", systemImage: "plus") { info.choose() }.help("Open one file, or two to compare them")
                if !info.files.isEmpty { more }
            }
        }
    }

    private var copyDetails: some View {
        let mkv = info.toCopy?.to.url, isInUse = model.items.contains { $0.url == mkv && $0.state == .running }, hasTool = model.tools.mkvToolNix?.works == true
        return Button("Copy Details to MKV", systemImage: info.isCopied ? "text.badge.checkmark" : "text.badge.plus") {
            if info.differsInLength { asksToCopy = true } else { info.copyDetails() }
        }
        .help(!hasTool ? "Copy Details to MKV: needs MKVToolNix, which can be installed in Terminal with “brew install mkvtoolnix”"
            : isInUse ? "Copy Details to MKV: not while the file is converted"
            : info.toCopy == nil ? "Copy Details to MKV: open an MKV and its MP4 next to each other"
            : info.isCopied ? "Copied: the MKV has the details of the MP4 now. Click to copy them again."
            : "Copy Details to MKV: title, description, cover and so on, as they are in the MP4. Picture and sound are not changed.")
        .foregroundStyle(info.isCopied ? AnyShapeStyle(.green) : AnyShapeStyle(.primary))
        .disabled(!info.canCopy || !hasTool || isInUse)
        .confirmationDialog("These files have different lengths", isPresented: $asksToCopy) {
            Button("Copy Anyway") { info.copyDetails() }
        } message: { Text("They may not be the same movie or episode. The title and details in the MKV would be replaced by those of the MP4.") }
    }

    /// What is needed less often
    private var more: some View {
        Menu("More", systemImage: "ellipsis.circle") {
            ForEach(info.files.filter { !$0.isEarlier }) { file in
                Button(info.files.count > 1 && !info.showsEarlier ? "Compare \(file.url.lastPathComponent) with Its Earlier Version" : "Compare with Earlier Version") { info.compareWithEarlier(file) }
                    .disabled(file.report?.hasEarlier != true || info.showsEarlier || info.work != nil || info.isReading)
            }
            ForEach(info.files.filter { !$0.isEarlier && $0.report?.hasEarlier == true }) { file in
                Button(info.files.count > 1 && !info.showsEarlier ? "Remove Earlier Version from \(file.url.lastPathComponent)…" : "Remove Earlier Version…") { toClean = file }.disabled(!canReload(file))
            }
            Divider()
            Button("Compare Every Frame (reads everything)") { info.compare() }.disabled(!info.canCompare || info.work != nil || info.isReading)
            Button("Measure Dolby Vision Layers (reads everything)") { info.measure() }.disabled(info.toMeasure.isEmpty || info.work != nil || info.isReading)
            Divider()
            ForEach(info.files.filter { $0.report?.canReload == true }) { file in
                Button(info.files.count > 1 ? "Reload Details of \(file.url.lastPathComponent)…" : "Reload Details…") { model.reload.open(file.url) }.disabled(!canReload(file))
            }
            Divider()
            Button("Copy Report as Text") { info.copyText() }.disabled(info.isReading)
        }
        .confirmationDialog("Remove the earlier version?", isPresented: Binding { toClean != nil } set: { if !$0 { toClean = nil } }, presenting: toClean) { file in
            Button("Remove", role: .destructive) { info.removeEarlier(from: file) }
        } message: { file in
            Text("The details from before the last updates are erased from “\(file.url.lastPathComponent)”. This can't be undone. Picture, sound and the present details stay as they are. The file doesn't get smaller.")
        }
        .help("Compare a file with an earlier version of its details or remove that version, compare every frame of two files, measure the Dolby Vision layers, get missing details from TMDB, or copy the report")
    }

    @ViewBuilder private var checksums: some View {
        // The queue may be reading it
        let isInUse = info.toAdd.contains { file in model.items.contains { $0.url == file.url && $0.state == .running } }, hasTool = model.tools.mkvToolNix?.works == true
        Button("Add Checksums", systemImage: "number") { info.addChecksums() }
            .help(!hasTool ? "Add Checksums: needs MKVToolNix, which can be installed in Terminal with “brew install mkvtoolnix”"
                : isInUse ? "Add Checksums: not while the file is converted"
                : info.toAdd.isEmpty ? "Add Checksums: for MKVs that have none. MP4s get them when they are converted or updated."
                : "Add Checksums: reads the whole MKV and stores checksums of picture and sound in its tags. Takes minutes for big files.")
            .disabled(!info.canAdd || !hasTool || isInUse)
        let isFine = !info.verified.isEmpty && info.verified.allSatisfy(\.isSame), isDamaged = !info.verified.isEmpty && !isFine
        Button("Check for Damage", systemImage: isFine ? "checkmark.shield.fill" : isDamaged ? "exclamationmark.shield.fill" : "checkmark.shield") { info.verify() }
            .help(isFine ? "Checked: nothing has changed. Click to check again." : "Check for Damage: compares picture and sound with the checksums and the unique ID in the file. Takes minutes for big files.")
            .foregroundStyle(isFine ? AnyShapeStyle(.green) : isDamaged ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
            .disabled(!info.canVerify)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Columns {
                Text(info.files.count < 2 || info.isReading ? "" : info.differences == 1 ? "1 difference" : "\(info.differences) differences").font(.callout).foregroundStyle(.secondary)
            } left: {
                name(info.files[0])
            } right: {
                if info.files.count > 1 { name(info.files[1]) } else {
                    Button("Compare with…") { info.choose() }.help("Open a second file, or drop it here")
                }
            }
            if let verdict = info.verdict {
                Label(verdict, systemImage: "scalemass").textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            // What is fine is only shown next to the checksums, damage also here, where it is seen without scrolling
            ForEach(info.check + info.verified.filter { !$0.isSame }) { line in
                Label { Text(line.text).textSelection(.enabled) } icon: {
                    Image(systemName: line.isSame ? "checkmark.circle.fill" : "notequal.circle.fill").foregroundStyle(line.isSame ? .green : .orange)
                }
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(info.damaged) { file in
                Button(info.files.count > 1 ? "Repair \(file.url.lastPathComponent)…" : "Repair…", systemImage: "bandage") { model.repair.open(file.url) }
                    .help("From a backup, or by converting the MKV again").disabled(info.work != nil)
            }
            if let error = info.checkError { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            if info.work != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(info.work == .comparing ? "Comparing picture and sound…" : info.work == .copying ? "Copying the details…" : info.work == .removing ? "Removing the earlier version…" : info.work == .adding ? "Reading the whole file for its checksums…" : "Reading the whole file…").foregroundStyle(.secondary)
                    if info.work != .copying, info.work != .removing { Button("Stop") { info.stop() } }
                }
                .font(.callout)
            }
        }
        .padding()
    }

    private func name(_ file: InfoFile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(file.url.lastPathComponent).font(.headline).lineLimit(3).textSelection(.enabled).help(file.url.path(percentEncoded: false))
                if info.showsEarlier { Text(file.isEarlier ? "Earlier version" : "Now").font(.callout).foregroundStyle(.secondary).fixedSize() }
                Button("Close", systemImage: "xmark.circle.fill") { info.close(file) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Close this file")
            }
            if let progress = file.progress { ProgressView(value: progress).accessibilityLabel("Measuring") }
            else if file.isReading { ProgressView().controlSize(.small) }
            if let error = file.error { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
        }
    }

    private var table: some View {
        let sections = info.sections
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !info.isReading, info.files.contains(where: { $0.report?.problems.isEmpty == false }) { problems }
                if sections.isEmpty, info.onlyDifferences, !info.isReading { Text("No differences").foregroundStyle(.secondary) }
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 0) {
                        Columns {
                            Text(section.title).font(.headline)
                        } left: {
                            if section.title == FileReport.generalTitle { earlier }
                            if section.title == FileReport.dolbyTitle { measuring(info.files.first) }
                            if section.title == FileReport.detailsTitle { reloading(info.files.first) }
                        } right: {
                            if section.title == FileReport.dolbyTitle, info.files.count > 1 { measuring(info.files[1]) }
                            if section.title == FileReport.detailsTitle, info.files.count > 1 { reloading(info.files[1]) }
                        }
                        .padding(.bottom, 4)
                        ForEach(Array(section.lines.enumerated()), id: \.element.id) { n, line in
                            if let parent = line.parent, n == 0 || section.lines[n - 1].parent != parent {
                                Divider()
                                Text(parent).foregroundStyle(.secondary).padding(.vertical, 5)
                            }
                            Divider().padding(.leading, line.parent == nil ? 0 : 16)
                            row(line)
                        }
                    }
                }
            }
            .padding()
        }
    }

    /// A link as long as the layers of this file were not measured
    @ViewBuilder private func measuring(_ file: InfoFile?) -> some View {
        if let file, info.toMeasure.contains(where: { $0.id == file.id }) {
            if info.work == .measuring, let progress = file.progress {
                Text("Measuring… \(Int(progress * 100)) %").font(.callout).foregroundStyle(.secondary).monospacedDigit()
            } else {
                Button { info.measure(only: file) } label: { ActionLabel("Measure Layers", "ruler") }
                    .buttonStyle(.link).font(.callout).disabled(info.work != nil || info.isReading)
                    .help("Shows the size of the layers. Reads the whole file, which can take minutes.")
            }
        }
    }

    /// A link when a single file still contains what it said before an update
    @ViewBuilder private var earlier: some View {
        if info.files.count == 1, let file = info.files.first, file.report?.hasEarlier == true {
            Button { info.compareWithEarlier(file) } label: { ActionLabel("Compare with Earlier Version", "clock.arrow.circlepath") }
                .buttonStyle(.link).font(.callout).disabled(info.work != nil || info.isReading)
                .help("This MP4 still contains the details from before an update. Shows them next to the present ones.")
        }
    }

    /// Not while something else reads or changes the file
    private func canReload(_ file: InfoFile) -> Bool { info.work == nil && !info.isReading && !model.items.contains { $0.url == file.url && $0.isWorking } }
    @ViewBuilder private func reloading(_ file: InfoFile?) -> some View {
        if let file, file.report?.canReload == true {
            Button { model.reload.open(file.url) } label: { ActionLabel("Reload Details…", "arrow.clockwise") }
                .buttonStyle(.link).font(.callout).disabled(!canReload(file))
                .help("Looks the file up on TMDB and shows what is missing or different, before anything is changed.")
        }
    }

    private var problems: some View {
        VStack(alignment: .leading, spacing: 4) {
            Columns {
                Text("Worth a look").font(.headline)
            } left: {
                problems(of: info.files[0])
            } right: {
                if info.files.count > 1 { problems(of: info.files[1]) }
            }
        }
    }
    private func problems(of file: InfoFile) -> some View {
        let found = file.report?.problems ?? []
        return VStack(alignment: .leading, spacing: 4) {
            if found.isEmpty, file.report != nil { Text("Nothing").foregroundStyle(.secondary) }
            ForEach(found) { problem in
                Label { Text(problem.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) } icon: {
                    Image(systemName: problem.canBeFixed ? "wrench.adjustable" : "exclamationmark.circle").foregroundStyle(.orange)
                }
            }
            if found.contains(where: \.canBeFixed), !file.isEarlier {
                Button("Fix in the Queue") { model.showInQueue(file.url) }.help("The points with a wrench can be repaired without converting again").padding(.top, 2)
            }
        }
    }

    private func row(_ line: FileReport.Line) -> some View {
        // Nothing is different as long as one file is still being read
        let isMarked = line.isDifferent && !info.isReading
        return Columns {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(line.name).foregroundStyle(.secondary).padding(.leading, line.parent == nil ? 0 : 16)
                if isMarked { Image(systemName: "notequal").font(.caption.bold()).foregroundStyle(.orange).accessibilityLabel("Different") }
            }
        } left: {
            if let file = info.files.first, calculatesID(line, line.left, file) { calculateID(file) } else if let page = page(line, line.left) { page } else { value(line.left, line.leftNote) }
        } right: {
            if info.files.count > 1 {
                if calculatesID(line, line.right, info.files[1]) { calculateID(info.files[1]) } else if let page = page(line, line.right) { page } else { value(line.right, line.rightNote) }
            }
        }
        .environment(\.hasRightColumn, info.files.count > 1 || line.leftNote == nil)
        .padding(.vertical, 5)
        .background(isMarked ? Color.orange.opacity(0.1) : .clear)
    }

    /// The ID on TMDB opens its page
    private func page(_ line: FileReport.Line, _ value: String?) -> Link<ActionLabel>? {
        guard line.label == FileReport.tmdbLabel, let value, let url = JobSettings.tmdbPage(value) else { return nil }
        return Link(destination: url) { ActionLabel(value, "arrow.up.right.square") }
    }

    private func calculatesID(_ line: FileReport.Line, _ value: String?, _ file: InfoFile?) -> Bool {
        line.label == FileReport.idLabel && value == nil && file?.report?.canGetID == true
    }
    /// A link in place of the missing ID
    @ViewBuilder private func calculateID(_ file: InfoFile) -> some View {
        if info.work == .adding, let progress = file.progress {
            Text("Calculating… \(Int(progress * 100)) %").foregroundStyle(.secondary).monospacedDigit()
        } else {
            Button { info.addChecksums(to: file) } label: { ActionLabel("Calculate Unique ID", "number") }
                .buttonStyle(.link)
                .disabled(info.work != nil || info.isReading || model.items.contains { $0.url == file.url && $0.isWorking })
                .help("Reads the whole file, which can take minutes, and stores the ID with the checksums of picture and sound in its tags. Nothing else is changed.")
        }
    }

    /// With the result of a check next to it, or below it when there is no room
    @ViewBuilder private func value(_ text: String?, _ note: FrameCheck.Line?) -> some View {
        if let note {
            let result = HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: note.isSame ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(note.isSame ? .green : .orange).accessibilityHidden(true)
                Text(note.text).foregroundStyle(.secondary).textSelection(.enabled)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) { value(text); result }
                VStack(alignment: .leading, spacing: 3) { value(text); result }
            }
        } else { value(text) }
    }
    private func value(_ text: String?) -> some View {
        Text(text ?? "–").foregroundStyle(text == nil ? .tertiary : .primary).monospacedDigit().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

/// A link in the table, with a symbol that shows what it does
struct ActionLabel: View {
    let text: String, symbol: String
    init(_ text: String, _ symbol: String) { (self.text, self.symbol) = (text, symbol) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: symbol).imageScale(.small).fontWeight(.semibold).accessibilityHidden(true)
            Text(text)
        }
    }
}

/// The same widths in the header and all rows
struct Columns<Label: View, Left: View, Right: View>: View {
    @ViewBuilder let label: Label
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right
    /// Without it, the left side gets the room
    @Environment(\.hasRightColumn) private var hasRight

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            HStack { label }.frame(width: 190, alignment: .leading)
            HStack { left }.frame(maxWidth: .infinity, alignment: .leading)
            if hasRight { HStack { right }.frame(maxWidth: .infinity, alignment: .leading) }
        }
    }
}

private struct HasRightColumn: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var hasRightColumn: Bool {
        get { self[HasRightColumn.self] }
        set { self[HasRightColumn.self] = newValue }
    }
}
