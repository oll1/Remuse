import CryptoKit
import Foundation

/// Remembers checksums of files, to notice later that their content changed on the drive.
/// The first time, nothing can be said about a file.
public actor DamageCheck {
    public enum Result: Sendable, Equatable {
        /// Remembered for the next time
        case new
        case same
        /// Edited or replaced since then, which also gives it another date. Remembered again.
        case changed
        /// Other content, although size and date are the same
        case damaged
        /// Seen for the first time or edited since then, but video and audio fit the checksums inside the file
        case contentSame
        /// Video or audio don't fit the checksums inside the file
        case contentDamaged

        public var isDamage: Bool { self == .damaged || self == .contentDamaged }
    }

    struct Record: Codable, Equatable {
        var size: Int64, date: Date
        /// Of parts of the file
        var samples: Data
        /// Of all of it, and when it was read completely. Made with SHA-256 (32 bytes) until December 27, 2026, now with XXH3 (16 bytes).
        var all: Data?, lastFull: Date?
    }

    /// Nil: only in memory, for tests
    private let file: URL?
    private var records: [String: Record], isSaved = true, lastSave = Date.now

    public static let shared = DamageCheck(AppFolder.url.appendingPathComponent("Checksums.json"))
    init(_ file: URL?) {
        self.file = file
        records = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
    }

    /// Throws when the file can't be read
    public func check(_ url: URL, full: Bool, read: @escaping @Sendable (Int64) -> Void = { _ in }) async throws -> Result {
        guard let stamp = CopyCheck.Stamp(url) else { throw RemuxError("The file was not found. Is the network drive connected?") }
        let old = records[url.path]
        // Some network drives only keep whole or even seconds
        let isUntouched = old.map { $0.size == stamp.size && abs($0.date.timeIntervalSince(stamp.date)) <= 2 } ?? false
        let content = full ? await ContentHash.stored(in: url) : nil, isOldKind = isUntouched && old?.all?.count == 32
        let reading = Task.detached { () throws -> (samples: Data, all: Data?, old: Data?, isContentSame: Bool?) in
            let samples = try Self.samples(of: url)
            read(0)
            guard full else { return (samples, nil, nil, nil) }
            // Everything is read once for all checksums
            let sum = XXH3(), oldSum = isOldKind ? OldChecksum<SHA256>() : nil, whole: [Checksum] = [sum] + (oldSum.map { [$0] } ?? [])
            var isContentSame: Bool?
            if let content { isContentSame = try content.isSame(ContentHash.read(url, content.kind, whole: whole, read: read).hash) }
            else { try FileReader.read(url, whole: whole, read: read) }
            return (samples, sum.value(), oldSum?.value(), isContentSame)
        }
        let (samples, all, oldAll, isContentSame) = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
        try Task.checkCancellation()
        // Someone is writing to it
        guard CopyCheck.Stamp(url) == stamp else { throw RemuxError("The file was changed during the check.") }

        if let old, isUntouched, old.samples != samples || (all != nil && old.all != nil && old.all != (oldAll ?? all)) { return .damaged }
        // Not remembered, otherwise it would count as unchanged the next time
        if isContentSame == false { return .contentDamaged }
        var new = isUntouched ? old! : Record(size: stamp.size, date: stamp.date, samples: samples)
        if let all { (new.all, new.lastFull) = (all, .now) }
        if new != old { records[url.path] = new; isSaved = false }
        if full || Date.now.timeIntervalSince(lastSave) > 5 { save() }
        return isUntouched && (!full || old?.all != nil) ? .same : isContentSame == true ? .contentSame : old == nil ? .new : isUntouched ? .same : .changed
    }

    /// Files that were completely read since `date` and not touched afterwards
    public func checked(_ urls: [URL], since date: Date) -> Set<URL> {
        Set(urls.filter { url in
            guard let r = records[url.path], let last = r.lastFull, last >= date, let now = CopyCheck.Stamp(url) else { return false }
            return r.size == now.size && abs(r.date.timeIntervalSince(now.date)) <= 2
        })
    }
    /// The longest unchecked files first, so that a stopped check goes on where it was
    public func sorted(_ urls: [URL]) -> [URL] {
        let dates = urls.map { records[$0.path]?.lastFull ?? .distantPast }
        return zip(urls, dates).enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
    }

    public func move(_ files: [Renaming.Move]) {
        let old = files.map { records.removeValue(forKey: $0.from.path) }
        for (move, record) in zip(files, old) where record != nil { records[move.to.path] = record }
        isSaved = false
        save()
    }

    public func save() {
        lastSave = .now
        guard !isSaved, let file, let data = try? JSONEncoder().encode(records) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: file, options: .atomic)) != nil { isSaved = true }
    }

    /// 64 parts of 256 KB from the start to the end, 16 MB in all
    static func samples(of url: URL) throws -> Data {
        Drive.forget(url)
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        _ = fcntl(input.fileDescriptor, F_NOCACHE, 1)
        let size = try input.seekToEnd(), piece: UInt64 = 256 << 10, parts: UInt64 = 64
        var hash = SHA256()
        for n in 0..<parts {
            try Task.checkCancellation()
            // The parts of a small file follow each other
            let offset = size > piece * parts ? (size - piece) / (parts - 1) * n + (n == parts - 1 ? (size - piece) % (parts - 1) : 0) : piece * n
            guard offset < size else { break }
            try autoreleasepool {
                try input.seek(toOffset: offset)
                guard let data = try input.read(upToCount: Int(piece)), data.count == Int(min(piece, size - offset)) else { throw RemuxError("The end of the file can't be read.") }
                hash.update(data: data)
            }
        }
        return Data(hash.finalize())
    }
}
