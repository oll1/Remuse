import CryptoKit
import CXXHash
import Foundation

/// A checksum that gets its data piece by piece. Used by one thread at a time.
protocol Checksum: AnyObject {
    func update(_ data: UnsafeRawBufferPointer)
    func value() -> Data
}

/// XXH3 with 128 bits: finds accidental damage as reliably as MD5 and SHA-256, and is much faster. It does not protect against forgery.
final class XXH3: Checksum, @unchecked Sendable {
    private let state = remuse_xxh3_create()!
    deinit { remuse_xxh3_free(state) }
    func update(_ data: UnsafeRawBufferPointer) { remuse_xxh3_update(state, data.baseAddress, data.count) }
    func update(data: Data) { data.withUnsafeBytes(update) }
    func value() -> Data {
        var result = Data(count: 16)
        result.withUnsafeMutableBytes { remuse_xxh3_digest(state, $0.baseAddress!.assumingMemoryBound(to: UInt8.self)) }
        return result
    }
}

/// For checksums from older versions
final class OldChecksum<H: HashFunction>: Checksum {
    private var hash = H()
    func update(_ data: UnsafeRawBufferPointer) { hash.update(bufferPointer: data) }
    func value() -> Data { Data(hash.finalize()) }
}

/// Reads a file once from start to end, for checksums of all of it and of the tracks of an MP4
enum FileReader {
    /// `tracks`: where the data of each track is, with its checksum. `fromDrive`: not from the memory of this Mac.
    /// Returns false when a track goes on after the end of the file.
    @discardableResult static func read(_ url: URL, whole: [Checksum], tracks: [(chunks: [MP4Index.Chunk], sum: Checksum)] = [], fromDrive: Bool = true, read report: (Int64) -> Void = { _ in }) throws -> Bool {
        if fromDrive { Drive.forget(url) }
        let input = try FileHandle(forReadingFrom: url), file = input.fileDescriptor
        defer { try? input.close() }
        if fromDrive { _ = fcntl(file, F_NOCACHE, 1) }
        let size = 8 << 20, block = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 1 << 14)
        defer { block.deallocate() }
        func fill(_ offset: UInt64, _ count: Int) throws -> Int {
            var done = 0
            while done < count {
                let n = pread(file, block.baseAddress! + done, count - done, off_t(offset) + off_t(done))
                if n < 0 { if errno == EINTR { continue }; throw RemuxError("\(url.lastPathComponent) can't be read: \(String(cString: strerror(errno)))") }
                if n == 0 { break }
                done += n
            }
            return done
        }

        // Nearly always, the pieces of a track follow each other in the file
        func isInOrder(_ chunks: [MP4Index.Chunk]) -> Bool { zip(chunks, chunks.dropFirst()).allSatisfy { $0.end <= $1.start } }
        let inOrder = tracks.map { isInOrder($0.chunks) }
        var next = tracks.map { _ in 0 }, position: UInt64 = 0, shown = Date.distantPast
        while true {
            try Task.checkCancellation()
            let n = try fill(position, size)
            if n == 0 { break }
            let data = UnsafeRawBufferPointer(rebasing: block[0..<n]), end = position + UInt64(n)
            for sum in whole { sum.update(data) }
            for (t, track) in tracks.enumerated() where inOrder[t] {
                while next[t] < track.chunks.count, case let chunk = track.chunks[next[t]], chunk.start < end {
                    let from = max(chunk.start, position), to = min(chunk.end, end)
                    if to > from { track.sum.update(UnsafeRawBufferPointer(rebasing: data[Int(from - position)..<Int(to - position)])) }
                    if chunk.end > end { break }
                    next[t] += 1
                }
            }
            position = end
            if Date.now.timeIntervalSince(shown) > 0.25 { shown = .now; report(Int64(position)) }
        }
        for (t, track) in tracks.enumerated() where !inOrder[t] {
            for chunk in track.chunks {
                try Task.checkCancellation()
                var at = chunk.start
                while at < chunk.end {
                    let n = try fill(at, min(size, Int(chunk.end - at)))
                    if n == 0 { break }
                    track.sum.update(UnsafeRawBufferPointer(rebasing: block[0..<n]))
                    at += UInt64(n)
                }
            }
        }
        return tracks.allSatisfy { $0.chunks.allSatisfy { $0.end <= position } }
    }
}
