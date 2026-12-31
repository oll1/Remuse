import RemuxCore
import SwiftUI

/// Titles of the inserted disc
struct DiscView: View {
    let model: QueueModel
    @Bindable var disc: DiscModel

    var body: some View {
        switch disc.state {
        case .none where !model.tools.makeMKV.works:
            ContentUnavailableView {
                Label("MakeMKV is missing", systemImage: "opticaldisc")
            } description: {
                Text("Remuse uses MakeMKV to read and rip discs. Install it in the Applications folder and open it once to set it up. Converting files works without it.")
            } actions: {
                Link("Get MakeMKV", destination: URL(string: "https://www.makemkv.com/download/")!)
                Button("Check Again") { model.tools.check() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .none:
            ContentUnavailableView("Insert a Blu-ray or DVD", systemImage: "opticaldisc", description: Text("Its titles are read with MakeMKV. Nothing is ripped before you press Rip."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .waiting(let text): message("Disc inserted", text, retry: "Read Disc")
        case .failed(let text): message("The disc could not be read", text, retry: "Try Again")
        case .reading:
            VStack(spacing: 10) {
                Text("Reading the disc").font(.headline)
                ProgressView(value: disc.progress?.fraction ?? 0).frame(width: 260)
                Text(disc.progress?.step ?? "").font(.callout).foregroundStyle(.secondary)
                Button("Cancel") { disc.stop() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready, .ripping:
            VStack(spacing: 0) {
                banner
                form
            }
        }
    }

    private func message(_ title: String, _ text: String, retry: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "opticaldisc")
        } description: {
            Text(text).textSelection(.enabled)
        } actions: {
            Button(retry) { disc.read() }
        }
    }

    @ViewBuilder private var banner: some View {
        VStack(alignment: .leading, spacing: 6) {
            if disc.isRipping, let progress = disc.progress {
                HStack {
                    Text(disc.rippingName ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let left = progress.secondsLeft { Text("\(formatDuration(left)) left").foregroundStyle(.secondary) }
                    Button("Stop Ripping") { disc.stop() }
                }
                ProgressView(value: progress.fraction)
                Text("\(progress.step) · \(Int(progress.fraction * 100)) %").font(.callout).foregroundStyle(.secondary)
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(disc.name).font(.headline)
                        Text(disc.problem ?? total).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    let count = disc.remaining.count
                    Button(disc.converts ? "Rip and Convert \(count) Title\(count == 1 ? "" : "s")" : "Rip \(count) Title\(count == 1 ? "" : "s")") { disc.rip() }
                        .buttonStyle(.borderedProminent)
                        .disabled(disc.problem != nil)
                }
                if let error = disc.error { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
        .monospacedDigit()
        .padding()
    }

    private var total: String {
        let titles = disc.remaining
        return "\(formatDuration(titles.reduce(0) { $0 + $1.seconds })), \(size(titles.reduce(0) { $0 + $1.bytes }))"
    }
    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    private var form: some View {
        Form {
            Section {
                Picker("Type", selection: $disc.kind) {
                    Text("Movie").tag(MediaKind.movie)
                    Text("TV Show").tag(MediaKind.tvShow)
                }
                .pickerStyle(.segmented)
                if disc.kind == .movie {
                    TMDBField(label: "Title", text: $disc.title, kind: .movie) { disc.choose($0) } onEdit: { disc.nameEdited() }
                    TextField("Year", text: $disc.year, prompt: Text("optional"))
                } else {
                    TMDBField(label: "Series", text: $disc.series, kind: .tvShow) { disc.choose($0) } onEdit: { disc.nameEdited() }
                    LabeledContent("Season") { NumberField(label: "Season", value: $disc.season) }
                    LabeledContent("First episode on this disc") { NumberField(label: "First episode", value: $disc.firstEpisode) }
                }
                if let message = disc.lookUpMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            .id(disc.kind)
            Section {
                lengths
                ForEach(disc.disc.titles) { row($0) }
            } header: {
                Text("Titles")
            } footer: {
                if disc.kind == .tvShow { Text("Discs do not say which episode is which. The lengths from TMDB help to check it, but they are not always right.").font(.caption).foregroundStyle(.secondary) }
            }
            if !disc.disc.otherLanguages.isEmpty {
                Section {
                    ForEach(disc.disc.otherLanguages, id: \.self) { code in
                        Toggle("Also rip \(Disc.name(ofLanguage: code))", isOn: Binding { disc.languages.contains(code) } set: { on in
                            if on { disc.languages.insert(code) } else { disc.languages.remove(code) }
                        })
                    }
                } header: {
                    Text("Audio")
                } footer: {
                    Text("The best English track is always ripped. Other languages add their best track, also to the MP4. The choice is kept for the next discs.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Output") {
                Toggle(isOn: $disc.converts) {
                    Text("Convert to MP4 after ripping")
                    Text(disc.converts ? "The MKVs are kept too." : "Only the MKVs are saved, with the original audio.")
                }
                let hasTool = model.tools.mkvToolNix?.works == true
                Toggle(isOn: Binding { disc.addsDetails && hasTool } set: { disc.addsDetails = $0 }) {
                    Text("Add details to the MKVs")
                    Text(!hasTool ? "Needs MKVToolNix. Install it in Terminal with: brew install mkvtoolnix"
                        : "Title, description, date and genre from TMDB" + (model.addsPoster ? ", and the poster." : ". Also the poster, if “Add the poster” is turned on in the Convert view."))
                }
                .disabled(!hasTool)
                Toggle(isOn: Binding { disc.addsChecksums && hasTool } set: { disc.addsChecksums = $0 }) {
                    Text("Add checksums to the MKVs")
                    Text(hasTool ? "Later, they show whether picture or sound was damaged on the drive. Each file is read once more after ripping." : "Needs MKVToolNix. Install it in Terminal with: brew install mkvtoolnix")
                }
                .disabled(!hasTool)
                let folder = disc.folder.path(percentEncoded: false)
                LabeledContent("Folder for the MKVs") {
                    HStack {
                        Text(folder).lineLimit(1).truncationMode(.middle).help(folder)
                        Button("Choose…") { disc.chooseFolder() }
                    }
                }
                if disc.kind == .tvShow {
                    Toggle("Sort into series and season folders", isOn: Binding { model.useSeasonFolders } set: { model.useSeasonFolders = $0 })
                }
            }
        }
        .formStyle(.grouped)
        .disabled(disc.isRipping)
    }

    private func row(_ title: Disc.Title) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Toggle(isOn: Binding { disc.selection.contains(title.id) } set: { if $0 { disc.selection.insert(title.id) } else { disc.selection.remove(title.id) } }) {
                let isChosen = disc.selection.contains(title.id)
                Text(isChosen && disc.settings(for: title).problem == nil ? disc.settings(for: title).name : "Title \((disc.disc.titles.firstIndex { $0.id == title.id } ?? 0) + 1)").lineLimit(2)
                let isOutlier = disc.outliers.contains(title.id)
                Text([formatDuration(title.seconds), disc.minutes(for: title).map { "TMDB \($0) min" } ?? "", size(title.bytes), title.quality, "\(title.chapters) chapters"].filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(isOutlier ? .orange : .secondary)
                    .help(isOutlier ? "The length does not fit this episode" : "")
                Text(audio(title)).lineLimit(1).help("On the disc:\n" + title.audio.map(\.label).joined(separator: "\n"))
                status(title)
            }
            .toggleStyle(.checkbox)
            Spacer()
            if case .done(let rip) = disc.rips[title.id] {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([rip.file]) }.controlSize(.small)
            } else if disc.kind == .tvShow, disc.selection.contains(title.id) {
                NumberField(label: "Episode", value: Binding { disc.number(of: title) } set: { disc.setNumber($0, of: title) }).help("Episode")
            } else if disc.kind == .movie, disc.selection.contains(title.id) {
                TextField("Version", text: Binding { disc.edition(of: title) } set: { disc.setEdition($0, of: title) }, prompt: Text("Version"))
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 150).help("Version of the film, such as “Director's Cut”. Can stay empty.")
            }
        }
    }

    /// Whether the episode numbers fit the lengths
    @ViewBuilder private var lengths: some View {
        switch disc.lengths {
        case .better(let numbers):
            HStack {
                Label(Self.suggestion(numbers), systemImage: "lightbulb.fill").foregroundStyle(.orange)
                Spacer()
                Button("Use") { disc.use(numbers) }
            }
        case .fits: Label("The lengths fit these episodes.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .unclear: Label("Some episodes are too similar in length to check the order.", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        case .different: Label("The lengths do not fit these episodes. Check the season and the numbers.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .unknown: Label("TMDB does not have the lengths of these episodes.", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        case nil: EmptyView()
        }
    }

    private static func suggestion(_ numbers: [Int]) -> String {
        guard let first = numbers.first, let last = numbers.last else { return "" }
        if numbers.count == 1 { return "The length fits episode \(first) better." }
        if numbers == Array(first..<(first + numbers.count)) { return "The lengths fit episodes \(first)–\(last) better." }
        return "The lengths fit this order better: \(numbers.map(String.init).joined(separator: ", "))."
    }

    /// What ends up in the file
    private func audio(_ title: Disc.Title) -> String {
        let ripped = title.ripped(with: disc.languages)
        if !ripped.isEmpty { return ripped.map(\.label).joined(separator: " + ") }
        return title.audio.isEmpty ? "No audio" : "No English audio: " + title.audio.map(\.label).joined(separator: ", ")
    }

    @ViewBuilder private func status(_ title: Disc.Title) -> some View {
        switch disc.rips[title.id] {
        case .done(let rip):
            if let warning = rip.warning { Text(warning).foregroundStyle(.orange) } else { Text("Ripped").foregroundStyle(.green) }
        case .failed(let text): Text(text).foregroundStyle(.red)
        case .running: Text("Ripping…").foregroundStyle(.blue)
        case .waiting: Text("Waiting")
        case nil: EmptyView()
        }
    }
}
