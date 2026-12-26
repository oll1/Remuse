import Foundation

/// Corrects names like "DTS-HD MA 5.1" on tracks that are ALAC or E-AC-3 in finished MP4s.
/// Only the few bytes of the name are changed in place. Nothing moves, so video and audio stay untouched.
public enum AudioNames {
    public struct Change: Sendable, Equatable {
        public let track: Int
        public let old: String, new: String
    }

    /// Only names of another format are wrong. "Surround" or "Commentary" are left alone.
    public static func changes(for info: MediaInfo) -> [Change] {
        guard ["mp4", "m4v"].contains(info.url.pathExtension.lowercased()) else { return [] }
        return info.audio.compactMap { t in
            let format: AudioFormat, wrong: Regex<Substring>
            switch t.codec {
            case "alac": (format, wrong) = (.alac, #/(?i)\b(?:DTS|TrueHD|L?PCM|FLAC|Atmos|Dolby|DDP?|E?-?AC-?3|AAC)/#)
            case "eac3": (format, wrong) = (.eac3, #/(?i)\b(?:DTS|TrueHD|L?PCM|FLAC)/#)
            default: return nil
            }
            return t.title.contains(wrong) ? Change(track: t.id, old: t.title, new: t.convertedName(format)) : nil
        }
    }

    public static func fix(_ info: MediaInfo) async throws -> [Change] {
        let changes = changes(for: info)
        guard !changes.isEmpty else { return [] }
        let url = info.url
        let patches = try await Task.detached { try write(changes, to: url) }.value
        // Read the file again, and put the old bytes back if anything else looks different
        do {
            let after = try await MediaInfo.read(url)
            guard after.duration == info.duration, after.videoCodec == info.videoCodec, after.subtitles == info.subtitles,
                after.audio.map(\.codec) == info.audio.map(\.codec), after.audio.map(\.channels) == info.audio.map(\.channels),
                self.changes(for: after).isEmpty
            else { throw RemuxError("The new name could not be read back.") }
        } catch {
            try patches.apply(\.old, to: url)
            throw RemuxError("The name was not changed: \(error.localizedDescription)")
        }
        return changes
    }

    // MARK: MP4 structure

    struct Patch { let offset: UInt64; let old: Data, new: Data }

    static func patches(_ changes: [Change], index: Data, at base: UInt64) throws -> [Patch] {
        func child(_ type: String, _ b: MP4Index.Box) -> MP4Index.Box? { MP4Index.boxes(index, b.body..<b.end).first { $0.type == type } }
        guard let moov = MP4Index.boxes(index, 0..<index.count).first else { throw RemuxError("The structure of this MP4 is not supported.") }
        func handler(_ track: MP4Index.Box) -> MP4Index.Box? { child("mdia", track).flatMap { child("hdlr", $0) } }
        let audio = MP4Index.boxes(index, moov.body..<moov.end).filter { t in
            guard t.type == "trak", let h = handler(t), h.body + 24 <= h.end else { return false }
            return index[h.body + 8..<h.body + 12].elementsEqual("soun".utf8)
        }
        var result: [Patch] = []
        func replace(_ range: Range<Int>, _ new: Data) {
            result.append(Patch(offset: base + UInt64(range.lowerBound), old: Data(index[range]), new: new))
        }
        for change in changes {
            let new = Data(change.new.utf8)
            guard audio.indices.contains(change.track), let udta = child("udta", audio[change.track]), let name = child("name", udta),
                index[name.body..<name.end].elementsEqual(change.old.utf8)
            else { throw RemuxError("The audio name was not found in the MP4.") }
            let room = name.end - name.body
            // Unused bytes at the end are zero. Without enough room the wrong name is taken out completely.
            if new.count <= room { replace(name.body..<name.end, new + Data(count: room - new.count)) }
            else { replace(name.start + 4..<name.start + 8, Data("free".utf8)) }
            // Second place for the name, which some players show. It follows 24 bytes of version, type and reserved fields.
            if let h = handler(audio[change.track]), case let r = h.body + 24..<h.end, new.count < r.count {
                replace(r, new + Data(count: r.count - new.count))
            }
        }
        return result
    }

    private static func write(_ changes: [Change], to url: URL) throws -> [Patch] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let (index, base) = try MP4Index.read(file)
        let patches = try patches(changes, index: index, at: base)
        do { try patches.apply(\.new, to: url) }
        catch {
            try? patches.apply(\.old, to: url)
            throw error
        }
        return patches
    }
}

extension [AudioNames.Patch] {
    func apply(_ part: KeyPath<AudioNames.Patch, Data>, to url: URL) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        for p in self {
            try file.seek(toOffset: p.offset)
            try file.write(contentsOf: p[keyPath: part])
        }
        try file.synchronize()
    }
}
