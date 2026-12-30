import Foundation

/// Names of audio and subtitle tracks such as "ALAC 5.1". ffmpeg only writes them to a field that many players don't read,
/// so two tracks in the same language look the same there. This adds the fields of Apple's players and of players based on ffmpeg.
enum TrackNames {
    static let unsupported = RemuxError("The structure of this MP4 is not supported.")

    /// The index with the additional fields, or nil when nothing is missing
    static func added(to index: Data) throws -> Data? {
        guard let moov = MP4Index.boxes(index, 0..<index.count).first, moov.type == "moov" else { throw unsupported }
        func child(_ b: MP4Index.Box, _ type: String) -> MP4Index.Box? { MP4Index.boxes(index, b.body..<b.end).first { $0.type == type } }
        func copy(_ b: MP4Index.Box) -> Data { index[b.start..<b.end] }
        func name(_ track: MP4Index.Box, _ kinds: [String]) -> Data? {
            guard track.type == "trak", let h = child(track, "mdia").flatMap({ child($0, "hdlr") }), h.end - h.body >= 12,
                kinds.contains(String(decoding: index[h.body + 8..<h.body + 12], as: UTF8.self)), let name = child(track, "udta").flatMap({ child($0, "name") })
            else { return nil }
            // Unused bytes at the end are zero, see AudioNames
            let text = Data(index[name.body..<name.end].prefix { $0 != 0 })
            return text.isEmpty || text.count > 1000 ? nil : text
        }
        let parts = MP4Index.boxes(index, moov.body..<moov.end)
        // A single subtitle track needs no name besides its language
        let kinds = parts.filter { name($0, ["sbtl"]) != nil }.count > 1 ? ["soun", "sbtl"] : ["soun"]
        var isMissing = false, content = Data()
        for part in parts {
            guard let name = name(part, kinds), let user = child(part, "udta"), child(user, "titl") == nil else { content += copy(part); continue }
            isMissing = true
            let english = MP4Index.bytes(UInt16(5 << 10 | 14 << 5 | 7))
            var fields = Data(index[user.body..<user.end])
            // Players based on ffmpeg. The first letter is one byte, not UTF-8.
            if !MP4Index.boxes(index, user.body..<user.end).contains(where: { index[$0.start + 4..<$0.start + 8].elementsEqual([0xA9] + "nam".utf8) }) {
                fields += MP4Index.bytes(UInt32(name.count + 12)) + Data([0xA9] + "nam".utf8) + MP4Index.bytes(UInt16(name.count)) + english + name
            }
            // Apple
            fields += MP4Index.box("titl", Data(count: 4) + english + name + Data(count: 1))
            content += MP4Index.box("trak", MP4Index.boxes(index, part.body..<part.end).reduce(Data()) { $0 + ($1.start == user.start ? MP4Index.box("udta", fields) : copy($1)) })
        }
        return isMissing ? MP4Index.box("moov", content) : nil
    }

    /// For finished MP4s
    static func areMissing(in url: URL) async -> Bool {
        guard Metadata.isSupported(url) else { return false }
        return await Task.detached {
            guard let file = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? file.close() }
            guard let (index, _) = try? MP4Index.read(file) else { return false }
            return (try? added(to: index)) != nil
        }.value
    }

    // MARK: New MP4s

    /// A tag that keeps room in the index, so that it can stay at the start of the file
    static func placeholder(for names: [String], room: Int = 0) -> String { "comment=" + String(repeating: "-", count: names.reduce(64 + room) { $0 + 2 * $1.utf8.count + 32 }) }

    /// Puts the names into the room of the placeholder
    /// `programs`: what made each subtitle track, in the order of the file. Nil for those that were in the original as text.
    static func write(to mp4: URL, programs: [String?] = []) throws {
        try edit(mp4) { try Metadata.apply([.init(key: "comment", value: "")], to: marked(added(to: $0) ?? $0, programs)) }
    }

    /// Room for `programs`
    static func room(_ programs: [String?]) -> Int { programs.reduce(0) { $0 + ($1.map { $0.utf8.count + 20 } ?? 0) } }

    /// The program is stored in the track, in the field "©swr" of QuickTime. ffmpeg already writes the date to every track.
    private static func marked(_ index: Data, _ programs: [String?]) throws -> Data {
        guard programs.contains(where: { $0 != nil }) else { return index }
        guard let moov = MP4Index.boxes(index, 0..<index.count).first, moov.type == "moov" else { throw unsupported }
        func child(_ b: MP4Index.Box, _ type: String) -> MP4Index.Box? { MP4Index.boxes(index, b.body..<b.end).first { $0.type == type } }
        var n = 0, content = Data()
        for part in MP4Index.boxes(index, moov.body..<moov.end) {
            let copy = Data(index[part.start..<part.end])
            guard part.type == "trak", let h = child(part, "mdia").flatMap({ child($0, "hdlr") }), h.end - h.body >= 12, index[h.body + 8..<h.body + 12].elementsEqual("sbtl".utf8) else { content += copy; continue }
            defer { n += 1 }
            guard n < programs.count, let program = programs[n] else { content += copy; continue }
            let text = Data(program.utf8), field = MP4Index.bytes(UInt32(text.count + 12)) + Data([0xA9] + "swr".utf8) + MP4Index.bytes(UInt16(text.count)) + MP4Index.bytes(UInt16(5 << 10 | 14 << 5 | 7)) + text
            let user = child(part, "udta")
            var boxes = MP4Index.boxes(index, part.body..<part.end).filter { $0.start != user?.start }.reduce(Data()) { $0 + index[$1.start..<$1.end] }
            boxes += MP4Index.box("udta", (user.map { Data(index[$0.body..<$0.end]) } ?? Data()) + field)
            content += MP4Index.box("trak", boxes)
        }
        return MP4Index.box("moov", content)
    }

    /// Replaces the index in its place. What it doesn't need is left as free room, which can be used the next time.
    static func edit(_ mp4: URL, _ change: (Data) throws -> Data) throws {
        let file = try FileHandle(forUpdating: mp4)
        defer { try? file.close() }
        let (old, position) = try MP4Index.read(file)
        var new = try change(old)
        if let moov = MP4Index.boxes(new, 0..<new.count).first, let last = MP4Index.boxes(new, moov.body..<moov.end).last, last.type == "free" {
            new = MP4Index.box("moov", new[moov.body..<last.start])
        }
        let room = old.count - new.count
        guard room == 0 || room >= 8 else { throw unsupported }
        if room > 0 { new = MP4Index.box("moov", new.dropFirst(8) + MP4Index.box("free", Data(count: room - 8))) }
        try file.seek(toOffset: position)
        try file.write(contentsOf: new)
        try file.synchronize()
    }
}
