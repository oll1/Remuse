import RemuxCore
import SwiftUI

/// What is inside a file, or the differences between two
struct InfoView: View {
    @Bindable var info: InfoModel
    @State private var isDropTarget = false

    var body: some View {
        Group {
            if info.files.isEmpty {
                ContentUnavailableView {
                    Label("Drop a video here", systemImage: "info.circle")
                } description: {
                    Text("Shows the video, Dolby Vision, audio, subtitles and details of a file. Drop two files to compare them, such as an MKV and its MP4.")
                } actions: {
                    Button("Open Files…") { info.choose() }
                }
            } else {
                VStack(spacing: 0) {
                    header
                    Divider()
                    table
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                if info.files.count > 1 {
                    Toggle("Only Differences", systemImage: "line.3.horizontal.decrease.circle", isOn: $info.onlyDifferences)
                        .help("Show only what is different")
                }
                Button("Open Files", systemImage: "plus") { info.choose() }.help("Open one file, or two to compare them")
            }
        }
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
            if info.isMeasuring || !info.toMeasure.isEmpty {
                HStack {
                    if info.isMeasuring {
                        ProgressView().controlSize(.small)
                        Text("Reading the whole file…").foregroundStyle(.secondary)
                        Button("Stop") { info.stopMeasuring() }
                    } else {
                        Button("Measure Dolby Vision Layers") { info.measure() }.disabled(info.isReading)
                        Text("Shows the size of the second layer. The whole file is read, which can take minutes from a network drive.").foregroundStyle(.secondary)
                    }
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
                if sections.isEmpty, info.onlyDifferences, !info.isReading { Text("No differences").foregroundStyle(.secondary) }
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(section.title).font(.headline).padding(.bottom, 4)
                        ForEach(section.lines) { line in
                            Divider()
                            row(line)
                        }
                    }
                }
            }
            .padding()
        }
    }

    private func row(_ line: FileReport.Line) -> some View {
        // Nothing is different as long as one file is still being read
        let isMarked = line.isDifferent && !info.isReading
        return Columns {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(line.label).foregroundStyle(.secondary)
                if isMarked { Image(systemName: "notequal").font(.caption.bold()).foregroundStyle(.orange).accessibilityLabel("Different") }
            }
        } left: {
            value(line.left)
        } right: {
            if info.files.count > 1 { value(line.right) }
        }
        .padding(.vertical, 5)
        .background(isMarked ? Color.orange.opacity(0.1) : .clear)
    }

    private func value(_ text: String?) -> some View {
        Text(text ?? "–").foregroundStyle(text == nil ? .tertiary : .primary).monospacedDigit().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

/// The same widths in the header and all rows
private struct Columns<Label: View, Left: View, Right: View>: View {
    @ViewBuilder let label: Label
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            HStack { label }.frame(width: 190, alignment: .leading)
            HStack { left }.frame(maxWidth: .infinity, alignment: .leading)
            HStack { right }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
