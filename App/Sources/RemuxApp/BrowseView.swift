import AppKit
import ImageIO
import RemuxCore
import SwiftUI

/// Search field, filters and the way the list is shown
struct LibrarySearch: View {
    @Bindable var library: LibraryModel

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search", text: $library.search.text).textFieldStyle(.plain).onExitCommand { library.search.text = "" }
                if !library.search.text.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { library.search.text = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
            .frame(width: 200)
            .help("Names, titles, formats and notes. Several words have to fit all.")
            filters
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(library.search.parts) { part in
                        Button { library.search = part.without } label: {
                            HStack(spacing: 4) {
                                Text(part.name).lineLimit(1)
                                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.18), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain).help("Remove this filter").accessibilityLabel("Remove the filter \(part.name)")
                    }
                }
            }
            Picker("View", selection: $library.layout) {
                Image(systemName: "list.bullet").accessibilityLabel("List").help("List").tag(LibraryModel.Layout.list)
                Image(systemName: "list.bullet.indent").accessibilityLabel("Series and seasons").help("Series and seasons").tag(LibraryModel.Layout.groups)
                Image(systemName: "square.grid.2x2").accessibilityLabel("Covers").help("Covers").tag(LibraryModel.Layout.covers)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        .font(.callout)
    }

    private var filters: some View {
        let all = library.overview
        return Menu {
            section("Resolution", all.resolutions, \.resolutions)
            section("HDR", all.ranges, \.ranges)
            section("Best Sound", all.sounds, \.sounds)
            Section("File") {
                toggle("MKV", \.types)
                toggle("MP4", \.types)
            }
            Section {
                Picker("Movies or Episodes", selection: $library.search.isShow) {
                    Text("Both").tag(Bool?.none)
                    Text("Only Movies").tag(Bool?.some(false))
                    Text("Only Episodes").tag(Bool?.some(true))
                }
                Picker("Score", selection: $library.search.below) {
                    Text("All").tag(Int?.none)
                    ForEach([50, 60, 70, 80, 90], id: \.self) { Text("Below \($0)").tag(Int?.some($0)) }
                }
                Toggle("Differs from Its Season", isOn: $library.search.isOdd)
            }
            Divider()
            Button("Remove All Filters") { library.clearSearch() }.disabled(!library.isFiltered)
        } label: { Label("Filter", systemImage: "line.3.horizontal.decrease") }
            .fixedSize()
            .help("Show only some of the files. Several choices of one kind are added up.")
    }
    private func section(_ title: String, _ shares: [Library.Overview.Share], _ path: WritableKeyPath<Library.Search, Set<String>>) -> some View {
        Section(title) { ForEach(shares) { toggle($0.name, path, "\($0.name) (\($0.count))") } }
    }
    private func toggle(_ name: String, _ path: WritableKeyPath<Library.Search, Set<String>>, _ label: String? = nil) -> some View {
        Toggle(label ?? name, isOn: Binding { library.search[keyPath: path].contains(name) } set: { on in
            if on { library.search[keyPath: path].insert(name) } else { library.search[keyPath: path].remove(name) }
        })
    }
}

/// Series and movies with their covers
struct CoversView: View {
    let model: QueueModel
    let library: LibraryModel

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 180), spacing: 18, alignment: .top)], spacing: 22) {
                ForEach(library.tiles) { tile in
                    Button { if !tile.isShow, tile.files.count == 1 { model.info.show(tile.files) } else { library.show(tile) } } label: { CoverTile(tile: tile, covers: library.covers) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !tile.isShow { Button("Show Info") { model.info.show([tile.files[0]]) } }
                            Button("Show the Files") { library.show(tile) }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(tile.files) }
                        }
                        // Only for those on the screen
                        .task(id: tile.id) { await library.covers.load(tile, model) }
                }
            }
            .padding(20)
        }
    }
}

private struct CoverTile: View {
    let tile: Library.Tile
    let covers: CoverStore
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                Rectangle().fill(.quaternary)
                if let image = covers.images[tile.id] {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: tile.isShow ? "tv" : "film").font(.largeTitle).foregroundStyle(.tertiary)
                }
            }
            .aspectRatio(2 / 3, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                if tile.problems > 0 || tile.missing > 0 {
                    Label("\(tile.problems + tile.missing)", systemImage: "exclamationmark.circle.fill")
                        .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3).background(Color(red: 0.75, green: 0.35, blue: 0), in: Capsule()).padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    ForEach(tile.badges, id: \.self) { badge in
                        Text(badge == "Dolby Vision" ? "DV" : badge).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .padding(6)
            }
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(isHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: isHovered ? 3 : 1) }
            Text(tile.name).font(.callout.weight(.medium)).lineLimit(1)
            Text(tile.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
    }

    private var help: String {
        let parts = [tile.detail, tile.badges.joined(separator: ", "), tile.problems > 0 ? "\(tile.problems) file\(tile.problems == 1 ? "" : "s") worth a look" : "", tile.missing > 0 ? "\(tile.missing) missing" : ""]
        return ([tile.name] + parts.filter { !$0.isEmpty }).joined(separator: "\n")
    }
}

/// Covers from the files, otherwise from TMDB. Kept until the list is closed.
@MainActor @Observable
final class CoverStore {
    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var tried: Set<String> = []
    @ObservationIgnored private var running = 0
    /// Changes when another folder is opened
    @ObservationIgnored private var round = 0

    func clear() {
        (images, tried) = ([:], [])
        round += 1
    }

    func load(_ tile: Library.Tile, _ queue: QueueModel) async {
        guard images[tile.id] == nil, !tried.contains(tile.id) else { return }
        // More at once would slow down a network drive. When the cover leaves the screen, it doesn't wait any longer.
        while running >= 3 { do { try await Task.sleep(for: .milliseconds(60)) } catch { return } }
        guard !tried.contains(tile.id) else { return }
        let now = round
        running += 1
        tried.insert(tile.id)
        defer { running -= 1 }
        var poster: Poster?
        if let file = tile.cover { poster = try? await Poster.inside(file) }
        if poster == nil, !Task.isCancelled { poster = try? await queue.smallPoster(tile) }
        let data = poster?.data
        let image = await Task.detached { data.flatMap(Self.small) }.value
        guard now == round else { return }
        if let image { images[tile.id] = NSImage(cgImage: image, size: .zero) } else if Task.isCancelled { tried.remove(tile.id) }
    }

    /// Covers in files can be very large
    nonisolated private static func small(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 540] as CFDictionary)
    }
}

/// Films and seasons for which a better version would help, to take along when looking for discs
struct UpgradesView: View {
    let library: LibraryModel
    @AppStorage("upgradesBelow") private var below = 60
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let all = Library.upgrades(library.rows, below: below)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("What Could Be Better").font(.headline)
                Spacer()
                Picker("Score below", selection: $below) { ForEach([50, 60, 70, 80, 90], id: \.self) { Text("\($0)").tag($0) } }.fixedSize()
            }
            Text("Films and seasons with a low score, the weakest first. Of several copies, the best one counts. Remuse can't tell whether a better version was ever released.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if all.isEmpty {
                ContentUnavailableView("Nothing below \(below)", systemImage: "checkmark.circle", description: Text("Choose a higher score to see more.")).frame(maxHeight: .infinity)
            } else {
                List(all) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(item.score)").monospacedDigit().fontWeight(.semibold).frame(width: 28, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 2) {
                            Button(item.name) {
                                var search = Library.Search()
                                search.group = item.search
                                dismiss()
                                library.show(search)
                            }
                            .buttonStyle(.link).help("Show the files")
                            Text(item.reasons.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            HStack {
                Text("\(all.count) film\(all.count == 1 ? " or season" : "s and seasons")").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Copy List") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Library.text(all), forType: .string)
                }
                .disabled(all.isEmpty).help("As text, which can be pasted into a note or a table")
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 640, height: 520)
    }
}
