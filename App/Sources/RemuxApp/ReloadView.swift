import AppKit
import Observation
import RemuxCore
import SwiftUI

/// Compares the details in a file with TMDB and writes the chosen ones
@MainActor @Observable
final class ReloadModel {
    @ObservationIgnored weak var queue: QueueModel?
    /// Nil when the window is closed
    private(set) var url: URL?
    private var info: MediaInfo?
    var settings = JobSettings()
    enum State { case reading, looking, ready, writing }
    private(set) var state = State.reading
    private(set) var rows: [DetailsReload.Row] = []
    private(set) var ticked: Set<String> = []
    /// On TMDB, only for files without a cover
    private(set) var poster = ""
    var addsCover = false
    private(set) var message: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    var hasInfo: Bool { info != nil }
    var canWrite: Bool { state == .ready && (!ticked.isEmpty || (addsCover && !poster.isEmpty)) }
    var differs: Bool { rows.contains { !$0.isMissing } }

    func open(_ file: URL) {
        close()
        (url, state) = (file, .reading)
        task = Task {
            do {
                let info = try await MediaInfo.read(file)
                guard !Task.isCancelled else { return }
                (self.info, settings) = (info, Metadata.known(info).settings)
                lookUp()
            } catch { if !Task.isCancelled { (state, message) = (.ready, error.localizedDescription) } }
        }
    }

    func close() {
        // Writing tags is not stopped halfway
        if state != .writing { task?.cancel() }
        (url, info, settings, state, message) = (nil, nil, .init(), .reading, nil)
        clear()
    }
    private func clear() { (rows, ticked, poster, addsCover) = ([], [], "", false) }

    /// `delay`: while something is typed
    func lookUp(after delay: Duration = .zero) {
        guard let info, let queue, state != .writing else { return }
        task?.cancel()
        (state, message) = (.looking, nil)
        clear()
        task = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            var s = settings, found = TMDB.Details(), id = s.tmdbID, problem: String?
            // Only what TMDB says
            (s.description, s.date, s.genre, s.network, s.tmdbID) = ("", "", "", "", nil)
            do {
                if let key = Preferences.tmdbKey, s.problem == nil {
                    if id == nil { id = try await queue.match(s.kind == .tvShow ? s.series : s.year.isEmpty ? s.title : "\(s.title) (\(s.year))", s.kind, key: key)?.id }
                    if let id {
                        found = try await queue.details(id, s, key: key)
                        s.tmdbID = id
                    } else { problem = "Not found on TMDB. Choose it with the search next to the title." }
                } else { problem = s.problem.map { "\($0)." } ?? "TMDB needs a free API key, which can be entered in Settings. Without it, only what the file itself shows can be added." }
            } catch { problem = error.localizedDescription }
            guard !Task.isCancelled else { return }
            if !found.episodeTitle.isEmpty { s.episodeTitle = found.episodeTitle }
            (s.description, s.date, s.genre, s.network) = (found.description, found.date, found.genre, found.network)
            settings.tmdbID = s.tmdbID
            rows = DetailsReload.rows(for: info, s)
            ticked = Set(rows.filter(\.isMissing).map(\.id))
            if !info.hasCover { (poster, addsCover) = (found.poster, !found.poster.isEmpty && Preferences.addsPoster) }
            (state, message) = (.ready, problem)
        }
    }

    /// Typed by hand: no longer the one found before
    func edited() {
        settings.tmdbID = nil
        lookUp(after: .milliseconds(800))
    }
    /// The name belongs to the old number
    func changedNumber() {
        settings.episodeTitle = ""
        lookUp(after: .milliseconds(400))
    }
    func setKind(_ kind: MediaKind) {
        guard settings.kind != kind else { return }
        if kind == .tvShow, settings.series.isEmpty { settings.series = settings.title }
        if kind == .movie, settings.title.isEmpty { settings.title = settings.series }
        settings.kind = kind
        settings.episodeTitle = ""
        settings.tmdbID = nil
        lookUp()
    }
    func choose(_ match: TMDB.Match) {
        if settings.kind == .movie { (settings.title, settings.year) = (match.title, match.year) } else {
            settings.series = match.title + (match.year.isEmpty ? "" : " (\(match.year))")
            settings.episodeTitle = ""
        }
        settings.tmdbID = match.id
        lookUp()
    }

    func tick(_ row: DetailsReload.Row, _ on: Bool) { if on { ticked.insert(row.id) } else { ticked.remove(row.id) } }
    func tickAll(_ on: Bool) { ticked = Set(rows.filter { on || $0.isMissing }.map(\.id)) }

    func write() {
        guard let url, let queue, canWrite else { return }
        guard !queue.items.contains(where: { $0.url == url && $0.isWorking }) else { message = "The queue is working on this file."; return }
        let chosen = rows.filter { ticked.contains($0.id) }, path = addsCover ? poster : ""
        (state, message) = (.writing, nil)
        task = Task {
            do {
                try await DetailsReload.write(chosen, poster: path.isEmpty ? nil : try await queue.poster(path), to: url)
                queue.info.reloaded(url)
                if self.url == url { state = .ready; close() }
            } catch { if self.url == url { (state, message) = (.ready, error.localizedDescription) } }
        }
    }
}

struct ReloadView: View {
    @Bindable var reload: ReloadModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Reload Details").font(.headline)
                Text(reload.url?.lastPathComponent ?? "").foregroundStyle(.secondary).textSelection(.enabled)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if reload.hasInfo { search.disabled(reload.state == .writing) }
                    if let message = reload.message { Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    switch reload.state {
                    case .reading: waiting("Reading the file…")
                    case .looking: waiting("Asking TMDB…")
                    case .ready, .writing: changes.disabled(reload.state == .writing)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(1)
            }
            HStack {
                if reload.state == .writing { waiting("Writing the details…") } else {
                    Text("Only the details are written. Picture, sound and their checksums are not changed.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { reload.close() }.keyboardShortcut(.cancelAction).disabled(reload.state == .writing)
                Button("Write Details") { reload.write() }.keyboardShortcut(.defaultAction).disabled(!reload.canWrite)
            }
        }
        .padding()
        .frame(width: 760, height: 600)
        .interactiveDismissDisabled(reload.state == .writing)
    }

    private func waiting(_ text: String) -> some View {
        HStack { ProgressView().controlSize(.small); Text(text).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var search: some View {
        let isMovie = reload.settings.kind == .movie
        HStack {
            Picker("Type", selection: Binding { reload.settings.kind } set: { reload.setKind($0) }) {
                Text("Movie").tag(MediaKind.movie)
                Text("TV Show").tag(MediaKind.tvShow)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer()
            if isMovie {
                Text("Year")
                TextField("Year", text: Binding { reload.settings.year } set: { if $0 != reload.settings.year { reload.settings.year = $0; reload.edited() } }).frame(width: 60)
            } else {
                Text("Season")
                NumberField(label: "Season", value: number(\.season))
                Text("Episode")
                NumberField(label: "Episode", value: number(\.episode))
            }
        }
        VStack(alignment: .leading) {
            TMDBField(label: isMovie ? "Title" : "Series", text: isMovie ? $reload.settings.title : $reload.settings.series, kind: reload.settings.kind) { reload.choose($0) } onEdit: { reload.edited() }
        }
        .id(reload.settings.kind)
    }
    private func number(_ path: WritableKeyPath<JobSettings, Int>) -> Binding<Int> {
        Binding { reload.settings[keyPath: path] } set: { if $0 != reload.settings[keyPath: path] { reload.settings[keyPath: path] = $0; reload.changedNumber() } }
    }

    @ViewBuilder private var changes: some View {
        if reload.rows.isEmpty, reload.poster.isEmpty {
            if reload.message == nil { Label("Nothing is missing, and nothing is different.", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
        } else {
            if reload.differs {
                HStack {
                    Text("Missing details are ticked. Different ones only replace what is in the file when you tick them.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Only Missing") { reload.tickAll(false) }
                    Button("Select All") { reload.tickAll(true) }
                }
                .controlSize(.small)
            }
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Text("Detail")
                    Text("In the file").frame(maxWidth: .infinity, alignment: .leading)
                    Text("New").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.callout).foregroundStyle(.secondary)
                ForEach(reload.rows) { row in
                    Divider()
                    GridRow {
                        Toggle(row.label, isOn: Binding { reload.ticked.contains(row.id) } set: { reload.tick(row, $0) }).toggleStyle(.checkbox).fixedSize()
                        text(row.isMissing ? "Missing" : row.old, isFaint: row.isMissing)
                        text(row.new)
                    }
                }
                if !reload.poster.isEmpty {
                    Divider()
                    GridRow {
                        Toggle("Cover", isOn: $reload.addsCover).toggleStyle(.checkbox).fixedSize()
                        text("Missing", isFaint: true)
                        AsyncImage(url: Poster.url(reload.poster, width: 185)) { $0.resizable().scaledToFit() } placeholder: { Color.secondary.opacity(0.15) }
                            .frame(width: 80, height: 120).accessibilityLabel("Poster from TMDB")
                    }
                }
            }
        }
    }
    private func text(_ value: String, isFaint: Bool = false) -> some View {
        Text(value).foregroundStyle(isFaint ? .tertiary : .primary).lineLimit(5).textSelection(.enabled).help(value).frame(maxWidth: .infinity, alignment: .leading)
    }
}
