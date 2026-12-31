import RemuxCore
import SwiftUI

/// Settings of the selected file
struct ItemView: View {
    let model: QueueModel
    @Bindable var item: QueueItem

    var body: some View {
        VStack(spacing: 0) {
            StatusBanner(model: model, item: item)
            if let info = item.info {
                form(info).disabled(!item.isEditable)
            } else {
                Spacer()
            }
        }
        .onChange(of: item.settings) { model.edited(item) }
        .sheet(isPresented: $item.isEditingSubtitles) {
            SubtitleEditor(item: item, series: item.settings.kind == .tvShow ? item.settings.series : "", tracks: item.subtitlesToCheck.filter { item.checkedTracks.contains($0.id) }) { model.edited(item) }
        }
    }

    private func form(_ info: MediaInfo) -> some View {
        Form {
            Section {
                LabeledContent("File", value: item.url.lastPathComponent)
                LabeledContent("Video", value: info.summary.replacingOccurrences(of: "Dolby Vision profile 7", with: "Dolby Vision profile 7" + (item.dolbyLayer.map { " \($0.name)" } ?? "")))
                if let problem = info.videoProblem, !item.onlyUpdates {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if info.canKeepDolbyVision, !item.onlyUpdates {
                    Toggle(isOn: $item.settings.keepsDolbyVision) {
                        Text("Keep Dolby Vision")
                        Text("Converts it to profile 8.1 for Apple devices. The HDR10 picture stays bit-identical. The second picture layer of the disc is left out, so the original is always kept.")
                    }
                    .task(id: item.id) { await model.readDolbyLayer(of: item) }
                    if let layer = item.dolbyLayer {
                        Label(layer.note, systemImage: layer == .fel ? "exclamationmark.circle" : "checkmark.circle").foregroundStyle(.secondary)
                    }
                }
                if let note = info.videoNote, !item.onlyUpdates, !item.settings.keepsDolbyVision { Label(note, systemImage: "info.circle").foregroundStyle(.secondary) }
                if item.canUpdate { updateSwitch }
                Picker("Type", selection: Binding { item.settings.kind } set: { model.setKind($0, for: item) }) {
                    Text("Movie").tag(MediaKind.movie)
                    Text("TV Show").tag(MediaKind.tvShow)
                }
                .pickerStyle(.segmented)
            }
            Section { if item.settings.kind == .movie { movieFields } else { showFields } }
            if item.onlyUpdates { updates } else { conversion(info) }
        }
        .formStyle(.grouped)
    }

    private var updateSwitch: some View {
        Toggle(isOn: Binding { item.onlyUpdates } set: { model.setOnlyUpdates($0, for: item) }) {
            Text("Only update this file")
            Text("Changes this file directly. Video, audio and subtitles stay as they are.")
        }
    }

    private var updates: some View {
        Section("Changes") {
            ForEach(item.nameChanges, id: \.track) { LabeledContent("Audio name", value: "\($0.old) → \($0.new)") }
            if item.needsTrackNames { LabeledContent("Track names", value: "will be shown in more players") }
            if item.needsPoster { LabeledContent("Poster", value: "will be added") }
            if let chapters = item.chapters { LabeledContent("Chapters", value: "all \(chapters.count) are restored") }
            ForEach(item.tagChanges.filter { $0.key != "synopsis" }) { change in
                LabeledContent(change.label) { Text(change.text).lineLimit(2) }
            }
            if !item.hasChecksums {
                Toggle(isOn: Binding { model.addsChecksums } set: { model.addsChecksums = $0 }) {
                    Text("Add checksums")
                    Text(item.info.map(ContentHash.isStored) == true ? "The checksums are already in this file, only the unique ID and the format and size of the tracks are added. This takes a moment. Applies to all files."
                        : "Later, they show whether picture or sound was damaged on the drive. The whole file is read, so the update takes longer. Applies to all files.")
                }
            }
            if !item.hasUpdates { Text(item.isLookingUp ? "Looking for missing details…" : "Nothing to update").foregroundStyle(.secondary) }
        }
    }

    private func size(_ bytes: Int64?) -> String { bytes.map { " · " + AudioSize.text($0) } ?? "" }

    @ViewBuilder private func conversion(_ info: MediaInfo) -> some View {
            Section("Audio") {
                Picker(info.audio.count > 1 ? "Main track" : "Track", selection: Binding { item.settings.audioTrack } set: { id in
                    item.settings.audioTrack = id
                    if item.settings.audioFormat == .trueHD, info.audio.first(where: { $0.id == id })?.isTrueHD != true { item.settings.audioFormat = .alac }
                }) {
                    ForEach(info.audio) { Text($0.label).tag($0.id) }
                }
                ForEach(info.audio.filter { $0.id != item.settings.audioTrack }) { track in
                    Toggle(isOn: Binding { item.settings.extraAudio.contains(track.id) } set: { on in
                        if on { item.settings.extraAudio.insert(track.id) } else { item.settings.extraAudio.remove(track.id) }
                        item.audioSharedWith = nil
                    }) {
                        Text("Also include \(track.label)" + size(track.canBeCopied ? AudioSize.original(track, item.audioSizes) : item.audioSizes[track.id]?.alac))
                        if track.canBeCopied, item.settings.extraAudio.contains(track.id) { Text("Copied unchanged, because converting would only make it bigger.") }
                    }
                }
                if item.settings.audioTracks.count > 1, !model.othersForAudio(item).isEmpty {
                    HStack {
                        Button("Use for All Files") { model.useAudio(of: item) }
                        Text(item.audioSharedWith.map { "Same languages chosen in \($0) other file\($0 == 1 ? "" : "s")." } ?? "Adds the same languages to the other files in the queue.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                let main = info.audio.first { $0.id == item.settings.audioTrack }
                Picker("Format", selection: $item.settings.audioFormat) {
                    let sizes = AudioFormat.allCases.map { format in size(main.flatMap { AudioSize.main(format, $0, info, item.audioSizes) }) }
                    Text("ALAC (lossless)" + sizes[0]).tag(AudioFormat.alac)
                    Text("E-AC-3" + sizes[1]).tag(AudioFormat.eac3)
                    if let main, main.isTrueHD { Text("\(main.isAtmos ? "Dolby Atmos" : "TrueHD") \(main.layout) (original)" + sizes[2]).tag(AudioFormat.trueHD) }
                }
                if item.settings.audioFormat == .trueHD {
                    Label("Only for players that support TrueHD. Apple devices play this file without sound.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if info.audio.contains(where: { item.settings.audioTracks.contains($0.id) && $0.isMixedDown(item.settings) }) {
                    Text("7.1 is mixed down to 5.1.").font(.caption).foregroundStyle(.secondary)
                }
                if let main, main.isTrueHD, item.settings.audioFormat != .trueHD {
                    Toggle(isOn: $item.settings.keepsTrueHD) {
                        Text("Also keep the original \(main.isAtmos ? "Atmos" : "TrueHD") track" + size(AudioSize.original(main, item.audioSizes)))
                        Text("Apple's players can't play it and use the converted track.")
                    }
                }
                let all = AudioSize.all(info, item.settings, item.audioSizes)
                if all.count > 1 {
                    LabeledContent("All audio tracks", value: all.contains(nil) ? "…" : AudioSize.text(all.compactMap { $0 }.reduce(0, +)))
                }
            }
            .task(id: "\(item.id) \(item.settings.audioTracks)") { await model.measureAudio(of: item) }
            Section("Subtitles") {
                if info.subtitles.isEmpty { Text("This file has no subtitles.").foregroundStyle(.secondary) }
                ForEach(info.subtitles) { track in
                    Toggle(isOn: Binding { item.settings.subtitles.contains(track.id) } set: { on in
                        if on { item.settings.subtitles.insert(track.id) } else { item.settings.subtitles.remove(track.id) }
                    }) {
                        Text(track.label)
                        if !track.isConvertible {
                            Text(track.isImage ? "Text recognition only supports English." : "This format cannot be converted.")
                        }
                    }
                    .disabled(!track.isConvertible)
                }
                if !item.subtitlesToCheck.isEmpty { checkRow }
            }
            Section("Output") {
                Toggle(isOn: Binding { model.saveNextToOriginal } set: { model.saveNextToOriginal = $0 }) {
                    Text("Save in the same folder as the original")
                    Text("Applies to all files.")
                }
                let folder = model.folder(for: item).path(percentEncoded: false)
                LabeledContent("Folder") {
                    HStack {
                        Text(folder).lineLimit(1).truncationMode(.middle).help(folder)
                        Button("Choose…") { model.chooseFolder(for: item) }.disabled(model.saveNextToOriginal)
                    }
                }
                if item.settings.kind == .tvShow {
                    Toggle(isOn: Binding { model.useSeasonFolders } set: { model.useSeasonFolders = $0; model.edited(item) }) {
                        Text("Sort into series and season folders")
                        let added = model.seasonFolder(for: item)
                        Text(added.isEmpty ? (model.useSeasonFolders ? "The file is already going into its season folder." : "Applies to all episodes.") : "Saved in “\(added)”. Existing folders are used.")
                    }
                }
                LabeledContent("Name", value: item.settings.problem == nil ? item.settings.fileName : "–")
                if item.url.pathExtension.lowercased() == "mkv", item.info.map(ContentHash.isStored) == false, item.replaces == nil, item.settings.testSeconds == 0 {
                    let hasTool = model.tools.mkvToolNix?.works == true
                    Toggle(isOn: Binding { model.addsChecksumsToMKVs && hasTool } set: { model.addsChecksumsToMKVs = $0 }) {
                        Text("Add checksums to the MKV")
                        Text(hasTool ? "Later, they show whether it was damaged on the drive, and which MP4 was made from it. The MKV is read once more. Only its tags change, not picture and sound. Applies to all files."
                            : "Needs MKVToolNix. Install it in Terminal with: brew install mkvtoolnix")
                    }
                    .disabled(!hasTool)
                }
                Toggle("Only convert the first 60 seconds (test)", isOn: Binding { item.settings.testSeconds > 0 } set: { item.settings.testSeconds = $0 ? 60 : 0 }).disabled(item.replaces != nil)
            }
    }

    @ViewBuilder private var checkRow: some View {
        if let progress = item.checkProgress {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(progress.step)
                    Spacer()
                    if let left = progress.secondsLeft { Text("\(formatDuration(left)) left").foregroundStyle(.secondary) }
                    Button("Cancel") { item.checkTask?.cancel() }.controlSize(.small)
                }
                ProgressView(value: progress.fraction)
                Text(progress.detail).font(.caption).foregroundStyle(.secondary)
            }
            .monospacedDigit()
        } else {
            let isChecked = item.subtitlesToCheck.contains { item.checkedTracks.contains($0.id) }
            HStack {
                Button(isChecked ? "Edit Subtitles…" : "Check Subtitles…") { model.checkSubtitles(item) }
                if isChecked {
                    Text("Your checked subtitles are used.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Menu("More") {
                        Button("Read Again") { model.checkSubtitles(item, again: true) }
                        Button("Discard Checked Subtitles", role: .destructive) { model.discardSubtitles(item) }
                    }
                    .fixedSize()
                    .help("Both remove your corrections")
                } else {
                    Text("Optional: compare text and picture before converting.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = item.checkError { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
        }
    }

    @ViewBuilder private var movieFields: some View {
        TMDBField(label: "Title", text: $item.settings.title, kind: .movie) {
            item.settings.title = $0.title
            item.settings.year = $0.year
            item.tmdbID = $0.id
            item.dropFound()
            model.lookUp(item)
        } onEdit: {
            item.tmdbID = nil  // typed by hand: no longer the movie found before
            item.dropFound()
        }
        TextField("Year", text: $item.settings.year, prompt: Text("optional"))
        TextField("Version", text: $item.settings.edition, prompt: Text("optional, e.g. Director's Cut"))
            .help("Added to the file name and the title. Different versions of a film don't count as copies.")
        if !item.onlyUpdates {
            TextField("Quality", text: $item.settings.quality, prompt: Text("optional, e.g. 2160p"))
                .help("Added to the file name only")
        }
        details
    }

    @ViewBuilder private var showFields: some View {
        TMDBField(label: "Series", text: $item.settings.series, kind: .tvShow) {
            model.chooseSeries($0, for: item)
        } onEdit: {
            item.tmdbID = nil  // typed by hand: no longer the series found before
            item.dropFound()
            item.sharedWith = 0
        }
        if item.sharedWith > 0 {
            Text("Also used for \(item.sharedWith) other episode\(item.sharedWith == 1 ? "" : "s") of this series.").font(.caption).foregroundStyle(.secondary)
        }
        number("Season", $item.settings.season)
        number("Episode", $item.settings.episode)
        if item.hasWrongEpisode {
            HStack {
                Label {
                    Text(EpisodeLengths.text(item.fittingEpisodes) + ".")
                    Text("Compared with TMDB, which is not always right. Play the start to be sure." + (item.onlyUpdates ? " After the update, the file can be renamed as well." : "")).font(.caption).foregroundStyle(.secondary)
                } icon: { Image(systemName: "lightbulb.fill").foregroundStyle(.orange) }
                Spacer()
                Button("Play") { NSWorkspace.shared.open(item.url) }
                ForEach(item.fittingEpisodes, id: \.self) { n in Button("Use \(n)") { model.useEpisode(n, for: item) } }
            }
        }
        TextField("Episode title", text: $item.settings.episodeTitle, prompt: Text("optional"))
        details
        let below = model.itemsBelow(item).count
        if below > 0, !item.onlyUpdates {
            Button("Continue Series for \(below) File\(below == 1 ? "" : "s") Below") { model.continueSeries(from: item) }
                .disabled(item.settings.problem != nil)
                .help("Uses the same series, season and folder, and counts the episodes up")
        }
    }

    private func number(_ label: String, _ value: Binding<Int>) -> some View {
        LabeledContent(label) { NumberField(label: label, value: value) }
        .onChange(of: value.wrappedValue) {
            item.dropFound()
            model.lookUp(item)
        }
    }

    private var poster: some View {
        Toggle(isOn: Binding { model.addsPoster } set: { model.addsPoster = $0 }) {
            HStack(alignment: .top, spacing: 10) {
                if model.addsPoster, !posterIsKept, !item.usesCover, let url = Poster.url(item.found?.poster ?? "", width: 185) {
                    AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { Color.secondary.opacity(0.15) }
                        .frame(width: 60, height: 90).clipShape(RoundedRectangle(cornerRadius: 4)).accessibilityLabel("Poster")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add the poster")
                    Text(posterNote).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
    private var posterIsKept: Bool { item.onlyUpdates && item.info?.hasCover == true }
    private var posterNote: String {
        let normal = "The picture of the \(item.settings.kind == .movie ? "movie" : "series") from TMDB. Applies to all files."
        guard model.addsPoster else { return normal }
        if posterIsKept { return "This file already has a picture, which is kept. Applies to all files." }
        if item.usesCover { return "The cover in the MKV is used. Applies to all files." }
        if Preferences.tmdbKey == nil { return "Needs a TMDB key, which can be entered in the settings." }
        if item.isLookingUp { return "Looking for the poster…" }
        return item.found?.poster.isEmpty == false ? normal : "No poster was found on TMDB for this file."
    }

    @ViewBuilder private var details: some View {
        TextField("Description", text: $item.settings.description, prompt: Text("optional"), axis: .vertical).lineLimit(1...4)
        if item.settings.description.isEmpty, let message = item.lookUpMessage {
            Text(message).font(.caption).foregroundStyle(.secondary)
        }
        TextField(item.settings.kind == .movie ? "Release date" : "First broadcast", text: $item.settings.date, prompt: Text("optional, e.g. 2015-01-31"))
        TextField("Genre", text: $item.settings.genre, prompt: Text("optional"))
        if item.settings.kind == .tvShow { TextField("Network", text: $item.settings.network, prompt: Text("optional")) }
        poster
    }
}

struct NumberField: View {
    let label: String
    @Binding var value: Int

    var body: some View {
        HStack(spacing: 4) {
            TextField(label, value: $value, format: .number.grouping(.never)).labelsHidden().frame(width: 60).multilineTextAlignment(.trailing)
            Stepper(label, value: $value, in: 0...999).labelsHidden()
        }
        .onChange(of: value) { if value < 0 { value = 0 } }
    }
}

private struct ConversionBar: View {
    let progress: ConversionProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(progress.step).font(.headline)
                Spacer()
                if let left = progress.secondsLeft { Text("\(formatDuration(left)) left").foregroundStyle(.secondary) }
            }
            ProgressView(value: progress.fraction)
            Text(progress.detail).font(.callout).foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .padding()
    }
}

struct StatusBanner: View {
    let model: QueueModel
    let item: QueueItem

    var body: some View {
        switch item.state {
        case .running: ConversionBar(progress: item.progress)
        case .done where item.fullCheck == .running: ConversionBar(progress: item.progress)
        case .done(let result):
            let quality = result.quality, url = result.file
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Finished", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Label(quality.text, systemImage: quality.isDifferent ? "exclamationmark.triangle.fill" : quality.isIdentical ? "checkmark.seal.fill" : "info.circle")
                        .foregroundStyle(quality.isDifferent ? .orange : quality.isIdentical ? .green : .secondary)
                        .font(.callout)
                    check
                    if let error = item.posterError { Text("Without the poster: \(error)").font(.callout).foregroundStyle(.orange) }
                    if let problem = result.checksumsProblem { Text("The MKV has no checksums: \(problem)").font(.callout).foregroundStyle(.secondary) }
                    if let old = result.replaced { Text(old == .inTrash ? "It took the place of the damaged file, which is in the Trash" : old == .deleted ? "It took the place of the damaged file, which was deleted. Its drive has no Trash" : "It took the place of the damaged file, which could not be removed and is next to it").font(.callout).foregroundStyle(.secondary) }
                    if let text = result.original.text { Text(text).font(.callout).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Play") { NSWorkspace.shared.open(url) }
                if !item.isOriginalRemoved { Button("Compare") { model.showInfo([item.url, url]) }.help("Open the original and the MP4 side by side in the Info view") }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .padding()
        case .updated(let url):
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("File updated", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    if let new = item.renaming { Text("Matching name: \(new.file.to.lastPathComponent)").font(.callout).foregroundStyle(.secondary).lineLimit(2).help(new.file.to.lastPathComponent) }
                }
                Spacer()
                if item.renaming != nil { Button("Rename") { model.rename(item) } }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .padding()
        case .failed(let text), .unreadable(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
        case .reading: ProgressView("Reading file…").padding()
        case .ready:
            if let file = item.replaces {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Repairs \(file.lastPathComponent)", systemImage: "bandage")
                        Text("The details and tracks are those of the damaged MP4. Press Start to convert it again. The new file takes its place, and only then the damaged one goes to the Trash.")
                            .font(.callout).foregroundStyle(.secondary)
                        if item.isMissingTracks {
                            Label("Not every audio or subtitle track of the MP4 was found in this file. Please check the choice below.", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                        }
                        if item.info?.hasIntactChecksums == false {
                            Text("This MKV has no checksums, so Remuse compares the new picture with the checksums of the MP4 where possible.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
                .padding()
            } else if let file = item.existing {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Already converted", systemImage: "checkmark.circle")
                        Text("This file is left out, because \(file.lastPathComponent) exists. To convert it again, turn on \"Replace existing files\" in the settings.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Compare") { model.showInfo([item.url, file]) }.help("Open the original and the MP4 side by side in the Info view")
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
                .padding()
            }
        }
    }

    @ViewBuilder private var check: some View {
        Group {
            switch item.fullCheck {
            case .waiting: Label("All of the copy will be checked after the other files", systemImage: "clock").foregroundStyle(.secondary)
            case .same: Label("All of the copy was read back and is correct", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            case .different: Label("The copy is not the file that was written: it is damaged or was changed since. Keep the original, delete this MP4 and convert again.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            case .failed(let text): Label("The copy could not be checked: \(text)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .running, nil: EmptyView()
            }
        }
        .font(.callout)
    }
}

/// Text field with suggestions from TMDB while typing
struct TMDBField: View {
    let label: String
    @Binding var text: String
    let kind: MediaKind
    let choose: (TMDB.Match) -> Void
    var onEdit: () -> Void = {}

    @State private var matches: [TMDB.Match] = []
    @State private var message: String?
    @State private var search: Task<Void, Never>?

    var body: some View {
        HStack {
            // Only changes made by typing start a search, not a chosen suggestion
            TextField(label, text: Binding { text } set: { new in
                guard new != text else { return }
                text = new
                onEdit()
                startSearch(after: .milliseconds(400))
            })
            Button("Search TMDB", systemImage: "magnifyingglass") { startSearch(after: .zero) }
                .labelStyle(.iconOnly)
                .help("Search TMDB for this title")
        }
        .onDisappear { search?.cancel() }
        if let message {
            HStack {
                Text(message).font(.caption).foregroundStyle(.secondary)
                if Preferences.tmdbKey == nil { SettingsLink { Text("Open Settings…") }.controlSize(.small) }
            }
        }
        ForEach(matches) { match in
            Button { pick(match) } label: {
                HStack {
                    AsyncImage(url: match.poster) { $0.resizable().scaledToFit() } placeholder: { Color.secondary.opacity(0.15) }
                        .frame(width: 28, height: 42)
                    VStack(alignment: .leading) {
                        Text(match.title) + Text(match.year.isEmpty ? "" : "  \(match.year)").foregroundStyle(.secondary)
                        Text(match.overview).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        if !matches.isEmpty { Button("Close Suggestions") { matches = [] }.controlSize(.small) }
    }

    private func pick(_ match: TMDB.Match) {
        search?.cancel()
        matches = []
        message = nil
        choose(match)
    }

    private func startSearch(after delay: Duration) {
        search?.cancel()
        let query = text.trimmingCharacters(in: .whitespaces), manual = delay == .zero
        guard query.count >= 2 else { matches = []; message = nil; return }
        guard let key = Preferences.tmdbKey else {
            message = manual ? "Suggestions need a free TMDB API key." : nil
            return
        }
        search = Task {
            do {
                try await Task.sleep(for: delay)
                let found = try await TMDB(key: key).search(query, kind: kind)
                try Task.checkCancellation()
                matches = found
                message = found.isEmpty ? "Nothing found on TMDB." : nil
            } catch {
                if Task.isCancelled { return }
                matches = []
                message = error.localizedDescription
            }
        }
    }
}
