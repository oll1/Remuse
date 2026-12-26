import AppKit
import Observation
import RemuxCore
import SwiftUI

@MainActor @Observable
final class EditorCue: Identifiable {
    let id: Int
    var cue: SubtitleCue
    init(id: Int, cue: SubtitleCue) { self.id = id; self.cue = cue }
}

@MainActor @Observable
final class SubtitleEditorModel {
    let store: SubtitleStore
    let tracks: [SubtitleTrack]
    private var cues: [Int: [EditorCue]] = [:]
    private(set) var visible: [EditorCue] = []
    var error: String?
    var track: Int { didSet { filter() } }
    var onlyDoubtful: Bool { didSet { filter() } }
    var search = "" { didSet { filter() } }
    private var saving: Task<Void, Never>?
    private var hasChanges = false
    let series: String
    private let corrections = Corrections()
    /// Words from other episodes and from this one
    private(set) var words: Corrections.Words = [:]
    private var learned: Corrections.Words = [:]

    init(store: SubtitleStore, tracks: [SubtitleTrack], series: String) {
        self.store = store
        self.series = series
        self.tracks = tracks
        var loaded: [Int: [EditorCue]] = [:]
        for t in tracks { loaded[t.id] = (store.load(track: t.id) ?? []).enumerated().map { EditorCue(id: $0, cue: $1) } }
        let remembered = Corrections().load(series: series)
        words = remembered
        // Start where something needs attention
        let doubtful = tracks.first { t in loaded[t.id]!.contains { Self.needsAttention($0.cue, remembered) } }
        track = doubtful?.id ?? tracks.first?.id ?? 0
        onlyDoubtful = doubtful != nil
        cues = loaded
        learned = learn()
        filter()
    }

    var doubtfulCount: Int { cues[track]?.count { Self.needsAttention($0.cue, words) } ?? 0 }

    // MARK: Remembered corrections

    private static func suggestion(_ cue: SubtitleCue, _ words: Corrections.Words) -> String? {
        cue.isChecked || words.isEmpty ? nil : Corrections.apply(words, to: cue.text)
    }
    private static func needsAttention(_ cue: SubtitleCue, _ words: Corrections.Words) -> Bool {
        cue.isDoubtful || suggestion(cue, words) != nil
    }
    func suggestion(for item: EditorCue) -> String? { Self.suggestion(item.cue, words) }
    var suggestionCount: Int { cues.values.joined().count { suggestion(for: $0) != nil } }

    func applyAllSuggestions() {
        for item in cues.values.joined() { if let text = suggestion(for: item) { item.cue.text = text } }
        changed()
    }

    func forget(_ word: String) {
        words[word] = nil
        saveWords()
    }

    private func learn() -> Corrections.Words {
        Corrections.learn(from: cues.values.joined().map(\.cue)) { word in
            let checker = NSSpellChecker.shared
            return checker.checkSpelling(of: word, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).length == 0
        }
    }

    /// Only the differences since the last time, so forgotten words do not come back
    private func updateWords() {
        let new = learn()
        for (wrong, right) in learned where new[wrong] == nil && words[wrong] == right { words[wrong] = nil }
        for (wrong, right) in new where learned[wrong] != right { words[wrong] = right }
        learned = new
    }

    private func saveWords() {
        do { try corrections.save(words, series: series) }
        catch { self.error = "The remembered corrections could not be saved: \(error.localizedDescription)" }
    }
    var total: Int { cues[track]?.count ?? 0 }

    /// The list is only filtered when the filter changes, so a line does not vanish while it is being corrected
    private func filter() {
        visible = (cues[track] ?? []).filter {
            (!onlyDoubtful || Self.needsAttention($0.cue, words)) && (search.isEmpty || $0.cue.text.localizedCaseInsensitiveContains(search))
        }
    }

    func setText(_ text: String, of item: EditorCue) {
        guard item.cue.text != text else { return }
        let old = item.cue
        item.cue.text = text
        // The same subtitle often is in the full track and in the signs track
        for (id, list) in cues where id != track {
            for other in list where other.cue.start == old.start && other.cue.original == old.original && other.cue.text == old.text {
                other.cue.text = text
            }
        }
        changed()
    }

    func markChecked(_ item: EditorCue) {
        item.cue.isChecked = true
        changed()
    }

    private func changed() {
        hasChanges = true
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { save(); updateWords() }
        }
    }

    /// Words are only stored at the end, not while a word is still being typed
    func close() -> Bool {
        guard save() else { return false }
        updateWords()
        saveWords()
        return error == nil
    }

    @discardableResult func save() -> Bool {
        saving?.cancel()
        guard hasChanges else { return true }
        do {
            for (id, list) in cues { try store.save(list.map(\.cue), track: id) }
            hasChanges = false
            error = nil
            return true
        } catch {
            self.error = "The corrections could not be saved: \(error.localizedDescription)"
            return false
        }
    }
}

/// Pictures of the subtitles next to the recognized text
struct SubtitleEditor: View {
    let item: QueueItem
    /// Empty for movies: corrections are only remembered for a series
    let series: String
    let tracks: [SubtitleTrack]
    let onClose: () -> Void
    @State private var model: SubtitleEditorModel?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            if let model { content(model) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .frame(minWidth: 820, idealWidth: 960, minHeight: 480, idealHeight: 640)
        .onAppear { if model == nil { model = SubtitleEditorModel(store: item.store, tracks: tracks, series: series) } }
        .onDisappear { _ = model?.close(); onClose() }
    }

    @ViewBuilder private func content(_ model: SubtitleEditorModel) -> some View {
        @Bindable var model = model
        HStack {
            if tracks.count > 1 {
                Picker("Track", selection: $model.track) { ForEach(tracks) { Text($0.name).tag($0.id) } }.fixedSize()
            }
            Toggle("Only doubtful (\(model.doubtfulCount))", isOn: $model.onlyDoubtful)
                .help("Subtitles that were read differently the second time or contain a word you corrected before")
            if model.suggestionCount > 0 {
                Button("Apply \(model.suggestionCount) Remembered Correction\(model.suggestionCount == 1 ? "" : "s")") { model.applyAllSuggestions() }
            }
            Spacer()
            if !model.words.isEmpty {
                Menu("Remembered") {
                    Section("Click to forget") {
                        ForEach(model.words.sorted { $0.key < $1.key }, id: \.key) { word in
                            Button("\(word.key) → \(word.value)") { model.forget(word.key) }
                        }
                    }
                }
                .fixedSize()
                .help(series.isEmpty ? "Corrected words in this movie" : "Corrected words, suggested in all episodes of \(series)")
            }
            TextField("Search", text: $model.search).textFieldStyle(.roundedBorder).frame(width: 200)
        }
        .padding()
        Divider()
        if model.visible.isEmpty {
            ContentUnavailableView(
                model.search.isEmpty ? "No doubtful subtitles" : "Nothing found", systemImage: model.search.isEmpty ? "checkmark.circle" : "magnifyingglass",
                description: Text(model.onlyDoubtful ? "Turn off “Only doubtful” to see all \(model.total) subtitles." : ""))
        } else {
            List(model.visible) { CueRow(model: model, item: $0) }.id("\(model.track)-\(model.onlyDoubtful)")
        }
        Divider()
        HStack {
            if let error = model.error { Text(error).foregroundStyle(.red) }
            else { Text("Changes are saved automatically. Empty subtitles are left out.").foregroundStyle(.secondary) }
            Spacer()
            Button("Done") { if model.close() { dismiss() } }.buttonStyle(.borderedProminent)  // no Return shortcut: it would close the editor while typing
        }
        .font(.callout)
        .padding()
    }
}

struct CueRow: View {
    let model: SubtitleEditorModel
    let item: EditorCue

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading) {
                Text(formatDuration(item.cue.start)).monospacedDigit()
                if item.cue.isDoubtful { Label("Doubtful", systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange).font(.caption) }
                else if model.suggestion(for: item) != nil { Label("Suggestion", systemImage: "lightbulb.fill").foregroundStyle(.orange).font(.caption) }
                else if item.cue.text != item.cue.original { Label("Changed", systemImage: "pencil").foregroundStyle(.secondary).font(.caption) }
            }
            .frame(width: 84, alignment: .leading)
            if let url = model.store.image(item.cue, track: model.track) { CueImage(url: url) }
            VStack(alignment: .leading, spacing: 4) {
                TextField("Empty, will be left out", text: Binding { item.cue.text } set: { model.setText($0, of: item) }, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...5)
                let suggestion = model.suggestion(for: item)
                HStack {
                    if let suggestion {
                        Button("Use “\(suggestion.replacingOccurrences(of: "\n", with: " / "))”") { model.setText(suggestion, of: item) }.lineLimit(1)
                    }
                    if item.cue.isDoubtful, let other = item.cue.alternative, !other.isEmpty {
                        Button("Use “\(other.replacingOccurrences(of: "\n", with: " / "))”") { model.setText(other, of: item) }.lineLimit(1)
                    }
                    if item.cue.isDoubtful || suggestion != nil { Button("Correct as It Is") { model.markChecked(item) } }
                    if item.cue.text != item.cue.original { Button("Undo Change") { model.setText(item.cue.original, of: item) } }
                }
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }
}

/// Dark text on white, as it was read
struct CueImage: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(.white)
            if let image { Image(nsImage: image).resizable().scaledToFit().padding(2) }
        }
        .frame(width: 330, height: 64)
        .task(id: url) { image = NSImage(contentsOf: url) }
    }
}
