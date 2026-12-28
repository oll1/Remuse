import AppKit
import Observation
import RemuxCore
import SwiftUI

/// The same moment of one or two files
@MainActor @Observable
final class StillModel {
    enum Layout { case sideBySide, split }
    var layout = Layout.sideBySide
    /// Seconds in the left file. Nil until a picture was shown.
    private(set) var time: Double?
    /// How much later the same scene is in the right file
    private(set) var shift = 0.0
    var zoom = 1.0 { didSet { if zoom == 1 { center = .init(x: 0.5, y: 0.5) } } }
    /// The place in the middle of the view, from 0 to 1
    var center = UnitPoint(x: 0.5, y: 0.5)
    /// The border between the pictures in the split view
    var border = 0.5
    private(set) var pictures: [Still?] = []
    private(set) var error: String?
    private(set) var isLoading = false
    private(set) var isSaving = false
    /// While looking for the same scene in the right file
    private(set) var searchStep: String?
    /// What came out of it
    private(set) var searchResult: (text: String, isFound: Bool)?
    @ObservationIgnored private var search: Task<Void, Never>?
    /// Of the split view
    @ObservationIgnored var viewSize = CGSize.zero
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Nil when the sizes are different or something is missing
    var isSameFrame: Bool? {
        guard !isLoading, pictures.count == 2, let a = pictures[0], let b = pictures[1], a.image.width == b.image.width, a.image.height == b.image.height else { return nil }
        return a.checksum == b.checksum
    }

    func clear() {
        task?.cancel()
        search?.cancel()
        (searchStep, searchResult) = (nil, nil)
        (time, shift, pictures, error, isLoading, zoom) = (nil, 0, [], nil, false, 1)
    }

    // MARK: The same scene

    /// Finds out how much later or earlier the scene is in the right file
    func findScene(_ files: [FileReport]) {
        guard files.count > 1, let time, searchStep == nil else { return }
        (searchStep, searchResult) = ("Starting…", nil)
        let expected = shift
        search = Task {
            do {
                let found = try await SceneMatch.find(files[0], at: time, in: files[1], expected: expected) { step in
                    Task { @MainActor in if self.searchStep != nil { self.searchStep = step } }
                }
                guard !Task.isCancelled else { return }
                searchStep = nil
                guard let found else {
                    searchResult = ("This scene was not found in the right file. Another one may work.", false)
                    return
                }
                // While searching, the slider may have been moved
                show(files, at: self.time ?? time, shift: found)
                searchResult = (abs(found) < 0.04 ? "Same place in both files" : "\(Self.text(abs(found))) \(found > 0 ? "later" : "earlier") in the right file", true)
            } catch {
                guard !Task.isCancelled else { return }
                (searchStep, searchResult) = (nil, (error.localizedDescription, false))
            }
        }
    }
    func stopSearch() {
        search?.cancel()
        searchStep = nil
    }
    private static func text(_ seconds: Double) -> String {
        seconds < 60 ? String(format: "%.2f s", seconds) : String(format: "%d min %.2f s", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
    }

    // MARK: Saving

    var canSave: Bool { !isLoading && !isSaving && !pictures.isEmpty && !pictures.contains { $0 == nil } }

    /// What is on the screen, in the full size of the video
    func export(_ names: [String]) -> StillExport {
        let images = pictures.compactMap { $0?.image }
        var line = border
        // The border belongs to the view, which can have black edges next to the picture
        if let image = images.first, viewSize.width > 0, viewSize.height > 0 {
            let shown = min(viewSize.width / Double(image.width), viewSize.height / Double(image.height)) * zoom * Double(image.width)
            let edge = 0.5 / zoom, place = center.x + (border - 0.5) * viewSize.width / shown
            line = 0.5 + (place - min(1 - edge, max(edge, center.x))) * zoom
        }
        return StillExport(zip(images, names).enumerated().map { (image: $1.0, name: $1.1, time: (time ?? 0) + ($0 == 1 ? shift : 0)) }, border: layout == .split ? line : nil, zoom: zoom, center: CGPoint(x: center.x, y: center.y))
    }

    func save(_ urls: [URL]) {
        guard canSave, let first = urls.first, let time else { return }
        let picture = export(urls.map(\.lastPathComponent)), panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(first.deletingPathExtension().lastPathComponent) - \(formatDuration(time).replacingOccurrences(of: ":", with: ".")).png"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        (isSaving, error) = (true, nil)
        Task {
            defer { isSaving = false }
            do { try await Task.detached { try picture.png().write(to: file, options: .atomic) }.value } catch { self.error = error.localizedDescription }
        }
    }

    private nonisolated static func read(_ file: FileReport, at time: Double) async -> Result<Still, Error> {
        do { return .success(try await Still.read(file, at: time)) } catch { return .failure(error) }
    }

    func show(_ files: [FileReport], at new: Double, shift newShift: Double? = nil) {
        guard let first = files.first else { return }
        let time = min(max(0, new), max(0, first.duration - 0.5))
        self.time = time
        if let newShift { shift = newShift }
        // Still true at another time, but not after moving the right file by hand
        if newShift != nil { searchResult = nil }
        let times = [time, time + shift]
        task?.cancel()
        isLoading = true
        task = Task {
            // Wait until the slider stands still
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            // Not with a task group: in the optimized build, the second picture got lost there without an error
            async let left = Self.read(first, at: times[0])
            async let right = files.count > 1 ? Self.read(files[1], at: times[1]) : nil
            let results = [await left, await right].compactMap { $0 }
            var found: [Still?] = [], problem: String?
            for result in results {
                switch result {
                case .success(let still): found.append(still)
                case .failure(let error):
                    found.append(nil)
                    problem = error.localizedDescription
                }
            }
            guard !Task.isCancelled else { return }
            (pictures, error, isLoading) = (found, problem, false)
        }
    }
}

struct StillView: View {
    let info: InfoModel
    @Bindable var stills: StillModel
    /// While the slider is moved
    @State private var moving: Double?
    @State private var dragStart: UnitPoint?

    private var files: [FileReport] { info.files.compactMap(\.report) }
    private var isPair: Bool { info.files.count > 1 }
    private var length: Double { max(1, files.first?.duration ?? 1) }
    private var frame: Double { 1 / max(1, files.first?.framesPerSecond ?? 24) }

    var body: some View {
        VStack(spacing: 0) {
            pictures.frame(maxWidth: .infinity, maxHeight: .infinity).background(.black).clipped()
            controls.padding()
        }
        .task(id: info.isReading) {
            if !info.isReading, stills.time == nil { stills.show(files, at: length * 0.3) }
        }
    }

    // MARK: Pictures

    @ViewBuilder private var pictures: some View {
        if stills.pictures.count > 1, stills.layout == .split {
            GeometryReader { g in
                let x = g.size.width * stills.border
                ZStack(alignment: .topLeading) {
                    picture(0)
                    picture(1).mask(alignment: .topLeading) { Rectangle().padding(.leading, x) }
                    Rectangle().fill(.white).frame(width: 2).shadow(radius: 2)
                        .overlay { Image(systemName: "arrow.left.and.right.circle.fill").font(.title).foregroundStyle(.white, .black.opacity(0.6)) }
                        .frame(width: 30).contentShape(Rectangle())
                        .offset(x: x - 15)
                        .gesture(DragGesture(coordinateSpace: .named("split")).onChanged { stills.border = min(1, max(0, $0.location.x / max(1, g.size.width))) })
                        .accessibilityElement().accessibilityLabel("Border between the pictures").accessibilityValue("\(Int(stills.border * 100)) %")
                        .accessibilityAdjustableAction { stills.border = min(1, max(0, stills.border + ($0 == .increment ? 0.1 : -0.1))) }
                }
                .coordinateSpace(.named("split"))
                .onChange(of: g.size, initial: true) { stills.viewSize = g.size }
            }
        } else {
            HStack(spacing: 2) { ForEach(stills.pictures.indices, id: \.self) { picture($0) } }
        }
    }

    private func picture(_ n: Int) -> some View {
        GeometryReader { g in
            // SwiftUI can still draw the old views after a file was closed
            if stills.pictures.indices.contains(n), let image = stills.pictures[n]?.image {
                let scale = min(g.size.width / Double(image.width), g.size.height / Double(image.height)) * stills.zoom
                let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
                Image(decorative: image, scale: 1).resizable().interpolation(stills.zoom > 1 ? .none : .high)
                    .allowedDynamicRange(.high)
                    .frame(width: size.width, height: size.height)
                    .position(x: g.size.width / 2 + (0.5 - stills.center.x) * size.width, y: g.size.height / 2 + (0.5 - stills.center.y) * size.height)
                    .gesture(
                        DragGesture().onChanged { value in
                            guard stills.zoom > 1 else { return }
                            let start = dragStart ?? stills.center
                            dragStart = start
                            func moved(_ from: Double, _ by: Double) -> Double { min(1, max(0, from - by)) }
                            stills.center = UnitPoint(x: moved(start.x, value.translation.width / size.width), y: moved(start.y, value.translation.height / size.height))
                        }
                        .onEnded { _ in dragStart = nil })
            }
        }
        .clipped()
        .accessibilityElement()
        .accessibilityLabel("Frame of \(info.files.indices.contains(n) ? info.files[n].url.lastPathComponent : "")")
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 10) {
            HStack {
                step("One frame back", "backward.frame", -frame)
                Slider(value: Binding { moving ?? stills.time ?? 0 } set: { moving = $0 }, in: 0...length) { isMoving in
                    if !isMoving, let time = moving { stills.show(files, at: time); moving = nil }
                }
                .labelsHidden().accessibilityLabel("Time")
                step("One frame forward", "forward.frame", frame)
                Text(formatDuration(moving ?? stills.time ?? 0)).monospacedDigit().frame(width: 60, alignment: .trailing)
            }
            HStack(spacing: 14) {
                if isPair {
                    Picker("Layout", selection: $stills.layout) {
                        Text("Side by Side").tag(StillModel.Layout.sideBySide)
                        Text("Split").tag(StillModel.Layout.split)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Picker("Zoom", selection: $stills.zoom) { ForEach([1.0, 2, 4, 8], id: \.self) { Text("\(Int($0))×").tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().help("Zoom. Drag the picture to move it.")
                if isPair {
                    HStack(spacing: 4) {
                        Text("Right file").foregroundStyle(.secondary).fixedSize()
                        shift("−1 s", -1)
                        shift("−1", -frame)
                        Text(String(format: "%+.2f s", stills.shift)).monospacedDigit().fixedSize().frame(minWidth: 66)
                        shift("+1", frame)
                        shift("+1 s", 1)
                    }
                    .help("When the scene starts earlier or later in the right file. −1 and +1 are single frames.")
                    .disabled(stills.searchStep != nil)
                }
                Spacer()
                if stills.isLoading || stills.isSaving { ProgressView().controlSize(.small) }
                else if let error = stills.error { Text(error).foregroundStyle(.red).lineLimit(2).help(error) }
                else if let isSame = stills.isSameFrame {
                    Label(isSame ? "Identical frame" : "Different frame", systemImage: isSame ? "checkmark.circle.fill" : "notequal.circle.fill").foregroundStyle(isSame ? .green : .orange)
                }
                if isPair {
                    if stills.searchStep != nil { Button("Stop") { stills.stopSearch() } } else {
                        Button("Find Scene", systemImage: "sparkle.magnifyingglass") { stills.findScene(files) }.disabled(stills.time == nil || files.count < 2)
                            .help("Finds this scene in the right file, for example when a version has a different intro. Looks up to an hour away.")
                    }
                }
                Button("Save Picture…") { stills.save(info.files.map(\.url)) }.disabled(!stills.canSave)
                    .help("Save this view as a PNG in full size, with the names of the files above and the times below it")
            }
            if let step = stills.searchStep {
                HStack { ProgressView().controlSize(.small); Text(step) }.foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            } else if let result = stills.searchResult {
                Label(result.text, systemImage: result.isFound ? "checkmark.circle.fill" : "questionmark.circle").foregroundStyle(result.isFound ? .green : .orange).frame(maxWidth: .infinity, alignment: .leading)
            }
            if files.contains(where: \.needsDolbyColors) {
                note("Dolby Vision profile 5 is shown with wrong colors here, because it has no normal picture.")
            } else if files.contains(where: { $0.hasFEL }) {
                note("Shows the HDR10 picture. The extra detail of the FEL layer is not visible here.")
            }
        }
        .font(.callout)
        .disabled(files.isEmpty || info.isReading)
    }
    private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
    private func step(_ name: String, _ icon: String, _ by: Double) -> some View {
        Button(name, systemImage: icon) { stills.show(files, at: (stills.time ?? 0) + by) }.labelStyle(.iconOnly).help(name)
    }
    private func shift(_ name: String, _ by: Double) -> some View {
        Button(name) { stills.show(files, at: stills.time ?? 0, shift: stills.shift + by) }.controlSize(.small)
    }
}
