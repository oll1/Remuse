import CryptoKit
import Foundation

/// Reads a finished MP4 back from another drive and compares all of it with what was written there
public struct CopyCheck: Sendable, Equatable {
    public enum Result: Sendable, Equatable { case same(Original), different }

    /// Path, size and date of a file, to notice that it was replaced
    struct Stamp: Sendable, Equatable {
        let url: URL, size: Int64, date: Date
        init?(_ url: URL) {
            guard let a = try? FileManager.default.attributesOfItem(atPath: url.path), let size = a[.size] as? Int64, let date = a[.modificationDate] as? Date else { return nil }
            (self.url, self.size, self.date) = (url, size, date)
        }
    }

    public let file: URL
    let size: Int64
    let checksum: Data
    /// To be removed when the copy is fine
    let original: Stamp?

    /// Throws when the file can't be read, which says nothing about its content
    public func run(report: @escaping @Sendable (ConversionProgress) -> Void) async throws -> Result {
        let start = Date()
        let reading = Task.detached { () throws -> Bool in
            guard let found = Stamp(file) else { throw RemuxError("\(file.lastPathComponent) was not found. Is the network drive connected?") }
            guard found.size == size else { return false }
            Drive.forget(file)
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            _ = fcntl(input.fileDescriptor, F_NOCACHE, 1)
            var hash = SHA256(), done = 0.0, shown = Date.distantPast
            while try autoreleasepool(invoking: {
                guard let data = try input.read(upToCount: 8 << 20), !data.isEmpty else { return false }
                hash.update(data: data)
                done += Double(data.count)
                return true
            }) {
                try Task.checkCancellation()
                if Date().timeIntervalSince(shown) > 0.25 {
                    shown = Date()
                    let rate = done / 1e6 / max(0.001, shown.timeIntervalSince(start)), total = Double(size)
                    report(.timed("Checking the copy", String(format: "%.2f of %.2f GB · %.0f MB/s", done / 1e9, total / 1e9, rate), done / max(1, total), since: start))
                }
            }
            return Data(hash.finalize()) == checksum
        }
        let isSame = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
        try Task.checkCancellation()
        return isSame ? .same(removeOriginal()) : .different
    }

    private func removeOriginal() -> Original {
        guard let original else { return .kept }
        // The check can run hours after converting
        guard let now = Stamp(original.url) else { return .notRemoved("It was not found any more.") }
        guard now == original else { return .notRemoved("It was changed after converting.") }
        guard !Original.isSameFile(original.url, file) else { return .kept }
        return Original.remove(original.url)
    }
}
