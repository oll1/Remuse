import RemuxCore
import SwiftUI

/// Details from TMDB for several files, before anything is changed
struct ReloadListView: View {
    let library: LibraryModel
    @State private var items: [DetailsReload.Item] = []
    @State private var addsCovers = Preferences.addsPoster
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let covers = items.count { !$0.poster.isEmpty && !$0.isUnsure }
        let chosen = items.count { !$0.chosen.isEmpty || (addsCovers && !$0.poster.isEmpty && !$0.isUnsure) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Reload Details").font(.headline)
            Text("Missing details are ticked. Different ones only replace what is in the file when you tick them. Picture, sound and their checksums are not changed.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($items) { $item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.url.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(item.url.lastPathComponent)
                        if let note = item.note { Label(note, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Readable(color: .orange)) }
                        let missing = item.missing, different = item.different
                        if !missing.isEmpty {
                            Toggle("Add \(missing.map(\.label).joined(separator: ", "))", isOn: Binding { missing.allSatisfy { item.ticked.contains($0.id) } } set: { item.tick(missing, $0) })
                                .help(missing.map { "\($0.label): \($0.new)" }.joined(separator: "\n"))
                        }
                        ForEach(different) { row in
                            Toggle(isOn: Binding { item.ticked.contains(row.id) } set: { item.tick([row], $0) }) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("\(row.label):").fixedSize()
                                    Text(row.old).foregroundStyle(.secondary).lineLimit(1)
                                    Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityLabel("becomes")
                                    Text(row.new).lineLimit(1)
                                }
                            }
                            .help("\(row.label)\nIn the file: \(row.old)\nNew: \(row.new)")
                        }
                        if !item.poster.isEmpty, !item.isUnsure, addsCovers || item.rows.isEmpty { Text(addsCovers ? "Gets a cover" : "Only the cover is missing").font(.caption).foregroundStyle(.secondary) }
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, 4)
                }
            }
            if covers > 0 { Toggle("Add the poster from TMDB to \(covers) file\(covers == 1 ? "" : "s") without a cover", isOn: $addsCovers) }
            HStack {
                Button("Only Missing") { tick(.missing) }
                Button("Select All") { tick(.all) }.disabled(items.allSatisfy(\.different.isEmpty))
                Button("Select None") { tick(.none) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Write to \(chosen) File\(chosen == 1 ? "" : "s")") {
                    dismiss()
                    library.writeDetails(items, covers: addsCovers)
                }
                .keyboardShortcut(.defaultAction).disabled(chosen == 0)
            }
        }
        .padding()
        .frame(width: 760, height: 600)
        .onAppear { items = library.reloads }
    }

    private func tick(_ choice: DetailsReload.Item.Choice) { for i in items.indices { items[i].tick(choice) } }
}
