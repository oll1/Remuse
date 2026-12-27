import Foundation

/// Reads an MKV once from start to end, for checksums of all of it and of its tracks.
/// The data of a track is what other programs get when they copy it, so a copied track has the same checksum in an MP4.
final class MKVReader {
    struct Track { let number: UInt64, isVideo: Bool, format: String, prefix: [UInt8], sum: Checksum; var bytes: UInt64 = 0 }
    private struct Damaged: Error {}

    private let url: URL, file: Int32, whole: [Checksum], report: (Int64) -> Void
    private let block = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 << 20, alignment: 1 << 14)
    private var filled = 0, at = 0, shown = Date.distantPast
    /// Of `block` in the file
    private var start: UInt64 = 0
    private var position: UInt64 { start + UInt64(at) }
    private var tracks: [Track] = []

    private init(_ url: URL, _ file: Int32, _ whole: [Checksum], _ report: @escaping (Int64) -> Void) { (self.url, self.file, self.whole, self.report) = (url, file, whole, report) }
    deinit { block.deallocate() }

    /// The first video track and all audio tracks. `isComplete` is false when the file ends too early or its structure is damaged.
    static func read(_ url: URL, whole: [Checksum], fromDrive: Bool, sum: () -> Checksum, read report: @escaping (Int64) -> Void) throws -> (video: Track, audio: [Track], isComplete: Bool) {
        if fromDrive { Drive.forget(url) }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        if fromDrive { _ = fcntl(input.fileDescriptor, F_NOCACHE, 1) }
        let reader = MKVReader(url, input.fileDescriptor, whole, report)
        var isComplete = true
        do { try reader.readAll(sum) } catch is Damaged { isComplete = false }
        // The checksums of all of it need the rest as well
        while try reader.fill() {}
        guard let video = reader.tracks.first(where: \.isVideo), case let audio = reader.tracks.filter({ !$0.isVideo }), !audio.isEmpty else {
            throw RemuxError("Checksums can't be made for this MKV, because its tracks can't be read.")
        }
        return (video, audio, isComplete)
    }

    // MARK: Bytes

    /// The next part of the file. False at the end.
    private func fill() throws -> Bool {
        try Task.checkCancellation()
        start += UInt64(filled)
        (filled, at) = (0, 0)
        while filled < block.count {
            let n = pread(file, block.baseAddress! + filled, block.count - filled, off_t(start) + off_t(filled))
            if n < 0 { if errno == EINTR { continue }; throw RemuxError("\(url.lastPathComponent) can't be read: \(String(cString: strerror(errno)))") }
            if n == 0 { break }
            filled += n
        }
        for sum in whole { sum.update(UnsafeRawBufferPointer(rebasing: block[0..<filled])) }
        if Date.now.timeIntervalSince(shown) > 0.25 { shown = .now; report(Int64(start) + Int64(filled)) }
        return filled > 0
    }
    private func byte() throws -> UInt8 {
        if at == filled, try !fill() { throw Damaged() }
        defer { at += 1 }
        return block[at]
    }
    private func take(_ count: UInt64, _ use: (UnsafeRawBufferPointer) -> Void) throws {
        var left = count
        while left > 0 {
            if at == filled, try !fill() { throw Damaged() }
            let n = Int(min(left, UInt64(filled - at)))
            use(UnsafeRawBufferPointer(rebasing: block[at..<at + n]))
            at += n
            left -= UInt64(n)
        }
    }

    // MARK: Structure

    /// A number whose first byte tells its length. `isID`: the mark of the length belongs to it. Nil: "unknown".
    private func number(isID: Bool = false) throws -> UInt64? {
        let first = try byte(), length = first.leadingZeroBitCount + 1
        guard length <= (isID ? 4 : 8) else { throw Damaged() }
        var value = UInt64(isID ? first : first & UInt8(truncatingIfNeeded: 0xFF >> length))
        for _ in 1..<length { value = value << 8 | UInt64(try byte()) }
        return !isID && value == (1 << (7 * UInt64(length))) - 1 ? nil : value
    }

    private func readAll(_ sum: () -> Checksum) throws {
        var end = UInt64.max
        while position < end {
            // Without a known length, it goes on until the end of the file
            if end == .max, at == filled, try !fill() { return }
            let id = try number(isID: true)!, size = try number()
            switch id {
            case 0x18538067:  // Segment, which holds everything else
                if let size { end = position + size }
            case 0x1F43B675, 0xA0: break  // Cluster and BlockGroup: what is inside comes next
            case 0x1654AE6B where tracks.isEmpty:
                guard let size, size < 64 << 20 else { throw Damaged() }
                var data = Data(capacity: Int(size))
                try take(size) { data.append(contentsOf: $0) }
                try readTracks(data, sum)
            case 0xA3, 0xA1:
                guard let size else { throw Damaged() }
                try readBlock(size)
            default:
                guard let size, size <= end - position else { throw Damaged() }
                try take(size) { _ in }
            }
        }
    }

    /// One or more frames of a track
    private func readBlock(_ size: UInt64) throws {
        let start = position
        func left() throws -> UInt64 {
            guard position - start <= size else { throw Damaged() }
            return size - (position - start)
        }
        guard let number = try number() else { throw Damaged() }
        guard let t = tracks.firstIndex(where: { $0.number == number }) else { return try take(left()) { _ in } }
        _ = (try byte(), try byte())  // time
        let lacing = try byte() >> 1 & 3, sum = tracks[t].sum, prefix = tracks[t].prefix
        var frames: [UInt64] = []
        if lacing != 0 {
            let others = Int(try byte())
            switch lacing {
            case 1:
                for _ in 0..<others {
                    var length: UInt64 = 0, part: UInt8
                    repeat { part = try byte(); length += UInt64(part) } while part == 255
                    frames.append(length)
                }
            case 3:
                for n in 0..<others {
                    if n == 0 { frames.append(try self.number() ?? 0); continue }
                    // The difference to the one before. Its middle is zero.
                    let first = try byte(), length = first.leadingZeroBitCount + 1
                    guard length <= 8 else { throw Damaged() }
                    var value = Int64(first & UInt8(truncatingIfNeeded: 0xFF >> length))
                    for _ in 1..<length { value = value << 8 | Int64(try byte()) }
                    let next = Int64(frames[n - 1]) + value - ((1 << (7 * Int64(length) - 1)) - 1)
                    guard next >= 0 else { throw Damaged() }
                    frames.append(UInt64(next))
                }
            default: frames = try [UInt64](repeating: left() / UInt64(others + 1), count: others)
            }
        }
        let rest = try left(), known = frames.reduce(0, +)
        guard known <= rest else { throw Damaged() }
        frames.append(rest - known)
        tracks[t].bytes += rest + UInt64(prefix.count * frames.count)
        if prefix.isEmpty { return try take(rest) { sum.update($0) } }
        for frame in frames {
            prefix.withUnsafeBytes { sum.update($0) }
            try take(frame) { sum.update($0) }
        }
    }

    private func readTracks(_ data: Data, _ sum: () -> Checksum) throws {
        typealias Element = (id: UInt64, body: Data)
        func elements(_ d: Data) throws -> [Element] {
            var found: [Element] = [], at = d.startIndex
            func number(_ isID: Bool) throws -> UInt64 {
                guard at < d.endIndex, case let length = d[at].leadingZeroBitCount + 1, length <= 8, d.endIndex - at >= length else { throw Damaged() }
                var value = UInt64(isID ? d[at] : d[at] & UInt8(truncatingIfNeeded: 0xFF >> length))
                for i in 1..<length { value = value << 8 | UInt64(d[at + i]) }
                at += length
                return value
            }
            while at < d.endIndex {
                let id = try number(true), size = try number(false)
                guard size <= UInt64(d.endIndex - at) else { throw Damaged() }
                found.append((id, d[at..<at + Int(size)]))
                at += Int(size)
            }
            return found
        }
        func value(_ all: [Element], _ id: UInt64, _ standard: UInt64) -> UInt64 { all.first { $0.id == id }.map { $0.body.reduce(0) { $0 << 8 | UInt64($1) } } ?? standard }

        for entry in try elements(data) where entry.id == 0xAE {
            let parts = try elements(entry.body), type = value(parts, 0x83, 0)
            guard type == 2 || (type == 1 && !tracks.contains(where: \.isVideo)) else { continue }
            var prefix: [UInt8] = []
            for list in parts where list.id == 0x6D80 {
                for encoding in try elements(list.body) where encoding.id == 0x6240 {
                    let about = try elements(encoding.body)
                    guard value(about, 0x5032, 1) & 1 == 1 else { continue }  // not for the frames
                    let method = try about.first { $0.id == 0x5034 }.map { try elements($0.body) } ?? []
                    // Only leaving out a beginning that is always the same
                    guard value(about, 0x5033, 0) == 0, value(method, 0x4254, 0) == 3 else { throw RemuxError("Checksums can't be made for this MKV, because a track is packed or encrypted.") }
                    prefix = Array(method.first { $0.id == 0x4255 }?.body ?? Data()) + prefix
                }
            }
            let codec = String(decoding: parts.first { $0.id == 0x86 }?.body ?? Data(), as: UTF8.self).trimmingCharacters(in: .controlCharacters)
            tracks.append(Track(number: value(parts, 0xD7, 0), isVideo: type == 1, format: Self.format(codec), prefix: prefix, sum: sum()))
        }
    }

    /// The same names as in MP4s, with four characters
    static func format(_ codec: String) -> String {
        let names = [
            "V_MPEGH/ISO/HEVC": "hvc1", "V_MPEG4/ISO/AVC": "avc1", "V_AV1": "av01", "V_MPEG2": "mp2v", "V_VP9": "vp09", "V_MS/VFW/FOURCC": "vfw_", "A_TRUEHD": "mlpa", "A_AC3": "ac-3", "A_EAC3": "ec-3",
            "A_DTS": "dtsc", "A_FLAC": "fLaC", "A_ALAC": "alac", "A_OPUS": "Opus", "A_PCM/INT/LIT": "sowt", "A_PCM/INT/BIG": "twos", "A_MPEG/L3": ".mp3", "A_VORBIS": "vorb",
        ]
        if let name = names[codec] ?? (codec.hasPrefix("A_AAC") ? "mp4a" : nil) { return name }
        let plain = codec.dropFirst(2).filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.lowercased()
        return String(plain.prefix(4)).padding(toLength: 4, withPad: "_", startingAt: 0)
    }
}
