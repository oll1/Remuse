import RemuxCore
import SwiftUI

/// What the whole list consists of
struct OverviewView: View {
    let library: LibraryModel
    let open: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let all = library.overview
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .top, spacing: 36) {
                        tile("Files", "\(all.files)")
                        tile("Size", FileReport.sizeText(all.bytes))
                        tile("Length", Self.hours(all.duration))
                        tile("Average score", "\(all.score) of 100")
                    }
                    HStack(alignment: .top, spacing: 28) {
                        shares("Resolution", all.resolutions, of: all.files) { $0.resolutions = [$1] }
                        shares("HDR", all.ranges, of: all.files) { $0.ranges = [$1] }
                        shares("Best sound", all.sounds, of: all.files) { $0.sounds = [$1] }
                    }
                    section("Space") {
                        let most = Double(all.groups.map(\.bytes).max() ?? 1)
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                            GridRow {
                                Text("Series and movies")
                                Color.clear.frame(height: 1)
                                Text("Size").gridColumnAlignment(.trailing)
                                Text("Files").gridColumnAlignment(.trailing)
                                Text("Per hour").gridColumnAlignment(.trailing)
                                Text("Score").gridColumnAlignment(.trailing)
                            }
                            .font(.caption).foregroundStyle(.secondary)
                            ForEach(all.groups) { group in
                                GridRow {
                                    Button { show(group.search) } label: { Text(group.name).lineLimit(1).truncationMode(.middle) }.buttonStyle(.link).frame(width: 210, alignment: .leading).help("Show the files of \(group.name)")
                                    Bar(share: Double(group.bytes) / max(1, most))
                                    Text(FileReport.sizeText(group.bytes))
                                    Text("\(group.files)")
                                    Text(group.duration > 0 ? FileReport.sizeText(Int64(Double(group.bytes) / group.duration * 3600)) : "")
                                    Text("\(group.score)")
                                }
                                .monospacedDigit()
                            }
                        }
                    }
                    if !all.lowest.isEmpty {
                        section("Lowest scores") {
                            Text("Films and episodes for which a better version would help most. Files with a better copy in the list are left out.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                                ForEach(all.lowest) { row in
                                    GridRow {
                                        Text("\(row.points)").monospacedDigit().gridColumnAlignment(.trailing)
                                        Button { if let url = row.file?.url { dismiss(); open(url) } } label: { Text(row.name).lineLimit(1).truncationMode(.middle) }
                                            .buttonStyle(.link).help("Show Info").frame(maxWidth: .infinity, alignment: .leading)
                                        Text(row.picture).lineLimit(1)
                                        Text(row.sound).lineLimit(1)
                                    }
                                }
                            }
                            Button("What Could Be Better…") {
                                dismiss()
                                library.showsUpgrades = true
                            }
                        }
                    }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            Divider()
            HStack {
                Text("Click a bar or a name to show its files. Tests and files that can't be read are not counted.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 800, height: 640)
    }

    private func show(_ search: Library.Search) {
        dismiss()
        library.show(search)
    }

    static func hours(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "\(minutes) min" : minutes < 6000 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes / 60) h"
    }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold))
        }
        .accessibilityElement(children: .combine)
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
    }

    private func shares(_ title: String, _ shares: [Library.Overview.Share], of all: Int, _ choose: @escaping (inout Library.Search, String) -> Void) -> some View {
        section(title) {
            ForEach(shares) { share in
                let part = Double(share.count) / Double(max(1, all))
                Button {
                    var search = Library.Search()
                    choose(&search, share.name)
                    show(search)
                } label: { VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(share.name).foregroundStyle(.link)
                        Spacer()
                        Text("\(share.count)").monospacedDigit()
                        Text(part.formatted(.percent.precision(.fractionLength(0)).locale(Locale(identifier: "en_US")))).monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                    }
                    Bar(share: part)
                }
                .contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("Show these files")
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// All bars show an amount, so they have the same color, and the number is next to them
private struct Bar: View {
    let share: Double
    var body: some View {
        GeometryReader { space in
            UnevenRoundedRectangle(bottomTrailingRadius: 3, topTrailingRadius: 3).fill(Color.accentColor)
                .frame(width: max(2, space.size.width * min(1, share)))
        }
        .frame(height: 8)
        .background(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 1) }
        .accessibilityHidden(true)
    }
}
