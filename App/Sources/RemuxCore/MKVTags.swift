import Foundation

/// Stores checksums and details in MKVs, with the tools of MKVToolNix. Only the tags are changed, picture and sound are not moved or copied.
public enum MKVTags {
    public static func isSupported(_ url: URL) -> Bool { url.pathExtension.lowercased() == "mkv" }

    /// From Homebrew, or inside the app
    static func locate(_ name: String) -> URL? {
        if let tool = try? Tools.locate(name) { return tool }
        let folder = URL(fileURLWithPath: "/Applications"), apps = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return apps.filter { $0.hasPrefix("MKVToolNix") && $0.hasSuffix(".app") }.sorted().reversed()
            .map { folder.appendingPathComponent("\($0)/Contents/MacOS/\(name)") }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static var hasTools: Bool { locate("mkvpropedit") != nil && locate("mkvextract") != nil }

    /// Reads all of the file, then stores its checksums and their ID. Files that have them already stay as they are.
    public static func addChecksums(_ url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try await addChecksums(url, reading: url, since: nil, progress: progress)
    }

    /// `copy`: the file itself, or a copy on this Mac that is faster to read. `since`: what the file was like when the copy was made.
    static func addChecksums(_ url: URL, reading copy: URL, since: CopyCheck.Stamp?, fromDrive: Bool = true, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard isSupported(url) else { throw RemuxError("This is not an MKV.") }
        guard hasTools else { throw RemuxError("MKVToolNix is needed for this. Install it in Terminal with: brew install mkvtoolnix") }
        let before = try await MediaInfo.read(url)
        guard !ContentHash.isStored(in: before) else { return }
        guard FileManager.default.isWritableFile(atPath: url.path) else { throw RemuxError("\(url.lastPathComponent) is write-protected.") }
        let stamp = since ?? CopyCheck.Stamp(url)
        guard CopyCheck.Stamp(url) == stamp else { throw RemuxError("\(url.lastPathComponent) was changed in the meantime.") }
        let hash = try await ContentHash.make(copy, added: .now, fromDrive: fromDrive, progress: progress)
        guard CopyCheck.Stamp(url) == stamp else { throw RemuxError("\(url.lastPathComponent) was changed while it was read.") }
        try Task.checkCancellation()
        // Not stopped halfway when the task is cancelled
        try await Task.detached { try await set(hash.changes, in: url, before) }.value
    }

    static func set(_ changes: [Metadata.Change], in url: URL, _ before: MediaInfo) async throws {
        let tags = changes.map { (MKVDetails.Tag(level: 50, name: $0.key), $0.value) }
        try await edit(url, before, add: tags) { after in changes.allSatisfy { after.tags[$0.key] == $0.value } }
    }

    /// Other tags and attachments stay. `isRight` checks what was read back.
    static func edit(_ url: URL, _ before: MediaInfo, title: String? = nil, drop: [MKVDetails.Tag] = [], add: [(MKVDetails.Tag, String)], cover: Poster? = nil, isRight: (MediaInfo) -> Bool) async throws {
        guard let edit = locate("mkvpropedit"), let extract = locate("mkvextract") else { throw RemuxError("MKVToolNix was not found.") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString)"), file = folder.appendingPathComponent("tags.xml")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await ProcessRunner.output(extract, [url.path, "tags", file.path])
        let old = (try? Data(contentsOf: file)) ?? Data()
        try merged(old, drop: drop, add).write(to: file)
        var arguments = [url.path]
        if let title { arguments += ["--edit", "info", "--set", "title=\(title)"] }
        arguments += ["--tags", "global:" + file.path]
        if let cover {
            for name in try await Poster.names(in: url) where ["cover.jpg", "cover.jpeg", "cover.png"].contains(name.lowercased()) { arguments += ["--delete-attachment", "name:\(name)"] }
            let name = cover.isPNG ? "cover.png" : "cover.jpg", picture = folder.appendingPathComponent(name)
            try cover.data.write(to: picture)
            arguments += ["--attachment-name", name, "--attachment-mime-type", cover.isPNG ? "image/png" : "image/jpeg", "--add-attachment", picture.path]
        }
        var failure: Error?
        // Also ends with an error when there are only warnings
        do { _ = try await ProcessRunner.output(edit, arguments) } catch { failure = error }
        let after = try await MediaInfo.read(url)
        guard isRight(after) else { throw failure ?? RemuxError("What was added could not be read back.") }
        if let cover { guard try await Poster.inside(url) == cover else { throw failure ?? RemuxError("The cover could not be read back.") } }
        // Tags with a language are there twice, such as GENRE and GENRE-eng
        let changed = Set((drop + add.map(\.0)).map { $0.name == "PART_NUMBER" && $0.level == 50 ? "track" : $0.name } + (title == nil ? [] : ["title"]))
        func isChanged(_ key: String) -> Bool { changed.contains(String(key.split(separator: "/").last?.split(separator: "-").first ?? "")) }
        guard after.audio == before.audio, after.subtitles == before.subtitles, after.videoCodec == before.videoCodec, abs(after.duration - before.duration) < 0.1,
            before.tags.allSatisfy({ isChanged($0.key) || after.tags[$0.key] == $0.value }), after.hasCover == (before.hasCover || cover != nil)
        else { throw RemuxError("The tags were added, but the file looks different than before. Please check it.") }
    }

    /// All tags for the whole file, with the new ones instead of old ones with the same name and level.
    /// Those for tracks and chapters are left out, because they are not replaced.
    static func merged(_ old: Data, drop: [MKVDetails.Tag] = [], _ add: [(MKVDetails.Tag, String)]) throws -> Data {
        let tags = XMLElement(name: "Tags"), names = drop + add.map(\.0)
        if !old.isEmpty {
            for tag in try XMLDocument(data: old).rootElement()?.elements(forName: "Tag") ?? [] {
                let targets = tag.elements(forName: "Targets").flatMap { $0.children ?? [] }
                guard !targets.contains(where: { $0.name?.hasSuffix("UID") == true && $0.stringValue != "0" }) else { continue }
                let level = targets.first { $0.name == "TargetTypeValue" }.flatMap { Int($0.stringValue ?? "") } ?? 50
                for simple in tag.elements(forName: "Simple") where names.contains(.init(level: level, name: simple.elements(forName: "Name").first?.stringValue ?? "")) { simple.detach() }
                guard !tag.elements(forName: "Simple").isEmpty else { continue }
                tag.detach()
                tags.addChild(tag)
            }
        }
        for level in Set(add.map(\.0.level)).sorted(by: >) {
            let own = XMLElement(name: "Tag"), targets = XMLElement(name: "Targets")
            own.addChild(targets)
            if level != 50 {
                targets.addChild(XMLElement(name: "TargetTypeValue", stringValue: "\(level)"))
                targets.addChild(XMLElement(name: "TargetType", stringValue: level == 70 ? "COLLECTION" : "SEASON"))
            }
            for (tag, value) in add where tag.level == level {
                let simple = XMLElement(name: "Simple")
                simple.addChild(XMLElement(name: "Name", stringValue: tag.name))
                simple.addChild(XMLElement(name: "String", stringValue: value))
                own.addChild(simple)
            }
            tags.addChild(own)
        }
        let document = XMLDocument(rootElement: tags)
        (document.version, document.characterEncoding) = ("1.0", "UTF-8")
        return document.xmlData
    }
}
