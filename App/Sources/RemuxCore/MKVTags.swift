import Foundation

/// Stores checksums in MKVs, with the tools of MKVToolNix. Only the tags are changed, picture and sound are not moved or copied.
public enum MKVTags {
    public static func isSupported(_ url: URL) -> Bool { url.pathExtension.lowercased() == "mkv" }

    /// From Homebrew, or inside the app
    static func locate(_ name: String) -> URL? {
        if let tool = try? Tools.locate(name) { return tool }
        let folder = URL(fileURLWithPath: "/Applications"), apps = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return apps.filter { $0.hasPrefix("MKVToolNix") && $0.hasSuffix(".app") }.sorted().reversed()
            .map { folder.appendingPathComponent("\($0)/Contents/MacOS/\(name)") }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Reads all of the file, then stores its checksums and their ID. Files that have them already stay as they are.
    public static func addChecksums(_ url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard isSupported(url) else { throw RemuxError("This is not an MKV.") }
        guard locate("mkvpropedit") != nil, locate("mkvextract") != nil else { throw RemuxError("MKVToolNix is needed for this. Install it in Terminal with: brew install mkvtoolnix") }
        let before = try await MediaInfo.read(url)
        guard !ContentHash.isStored(in: before) else { return }
        guard FileManager.default.isWritableFile(atPath: url.path) else { throw RemuxError("\(url.lastPathComponent) is write-protected.") }
        let stamp = CopyCheck.Stamp(url), hash = try await ContentHash.make(url, added: .now, progress: progress)
        guard CopyCheck.Stamp(url) == stamp else { throw RemuxError("The file was changed while it was read.") }
        try Task.checkCancellation()
        // Not stopped halfway when the task is cancelled
        try await Task.detached { try await set(hash.changes, in: url, before) }.value
    }

    /// Other tags stay
    static func set(_ changes: [Metadata.Change], in url: URL, _ before: MediaInfo) async throws {
        guard let edit = locate("mkvpropedit"), let extract = locate("mkvextract") else { throw RemuxError("MKVToolNix was not found.") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString).xml")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await ProcessRunner.output(extract, [url.path, "tags", file.path])
        let old = (try? Data(contentsOf: file)) ?? Data()
        try merged(old, changes).write(to: file)
        var failure: Error?
        // Also ends with an error when there are only warnings
        do { _ = try await ProcessRunner.output(edit, [url.path, "--tags", "global:" + file.path]) } catch { failure = error }
        let after = try await MediaInfo.read(url)
        guard changes.allSatisfy({ after.tags[$0.key] == $0.value }) else { throw failure ?? RemuxError("The checksums could not be read back.") }
        guard after.audio == before.audio, after.subtitles == before.subtitles, after.videoCodec == before.videoCodec, abs(after.duration - before.duration) < 0.1,
            before.tags.allSatisfy({ tag in changes.contains { $0.key == tag.key } || after.tags[tag.key] == tag.value })
        else { throw RemuxError("The checksums were added, but the file looks different than before. Please check it.") }
    }

    /// All tags for the whole file, with the new ones. Those for tracks and chapters are left out, because they are not replaced.
    static func merged(_ old: Data, _ changes: [Metadata.Change]) throws -> Data {
        let tags = XMLElement(name: "Tags"), names = Set(changes.map(\.key))
        if !old.isEmpty {
            for tag in try XMLDocument(data: old).rootElement()?.elements(forName: "Tag") ?? [] {
                let targets = tag.elements(forName: "Targets").flatMap { $0.children ?? [] }
                guard !targets.contains(where: { $0.name?.hasSuffix("UID") == true && $0.stringValue != "0" }) else { continue }
                for simple in tag.elements(forName: "Simple") where names.contains(simple.elements(forName: "Name").first?.stringValue ?? "") { simple.detach() }
                guard !tag.elements(forName: "Simple").isEmpty else { continue }
                tag.detach()
                tags.addChild(tag)
            }
        }
        let own = XMLElement(name: "Tag")
        own.addChild(XMLElement(name: "Targets"))
        for change in changes {
            let simple = XMLElement(name: "Simple")
            simple.addChild(XMLElement(name: "Name", stringValue: change.key))
            simple.addChild(XMLElement(name: "String", stringValue: change.value))
            own.addChild(simple)
        }
        tags.addChild(own)
        let document = XMLDocument(rootElement: tags)
        (document.version, document.characterEncoding) = ("1.0", "UTF-8")
        return document.xmlData
    }
}
