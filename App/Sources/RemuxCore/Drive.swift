import Foundation

/// Decides whether files on other drives are worked on in place or on this Mac first
enum Drive {
    /// In MB/s. Around this speed both ways take about the same time: a copy to this Mac saves reading the original twice
    /// and rewriting the MP4 in place, but has to be made first.
    static let fast = 500.0
    /// Kept free on this Mac
    static let reserve: Int64 = 5_000_000_000

    struct Plan: Equatable { var copiesOriginal = false, writesLocally = false }

    /// - speed: of the drive with the original, nil if it was not measured
    /// - free: space on this Mac
    static func plan(
        original isOriginalElsewhere: Bool, output isOutputElsewhere: Bool, sameDrive: Bool, readsTwice: Bool, speed: Double?, size: Int64, free: Int64
    ) -> Plan {
        let isFast = (speed ?? 0) >= fast
        return Plan(
            copiesOriginal: isOriginalElsewhere && readsTwice && !isFast && free > 2 * size + reserve,
            // The speed of another drive than the one with the original is not known
            writesLocally: isOutputElsewhere && !(sameDrive && isFast) && free > size + reserve)
    }

    static func areSame(_ a: URL, _ b: URL) -> Bool {
        func id(_ url: URL) -> NSObject? { (try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject }
        guard let a = id(a), let b = id(b) else { return true }
        return a.isEqual(b)
    }

    /// Removes the content of a file from the memory of this Mac, so that it is read from its drive
    static func forget(_ file: URL) {
        let handle = open(file.path, O_RDONLY)
        guard handle >= 0 else { return }
        defer { close(handle) }
        let size = Int(lseek(handle, 0, SEEK_END))
        guard size > 0, let memory = mmap(nil, size, PROT_READ, MAP_SHARED, handle, 0), memory != MAP_FAILED else { return }
        msync(memory, size, MS_INVALIDATE)
        munmap(memory, size)
    }

    /// Checksum of the whole file, read from its drive. `read` gets the number of bytes a few times per second.
    static func checksum(of file: URL, read: (Int64) -> Void) throws -> Data {
        let sum = XXH3()
        try FileReader.read(file, whole: [sum], read: read)
        return sum.value()
    }

    /// Compares 16 parts of a file and its copy, read from the drives. Reading everything back from a slow drive takes too long.
    static func looksSame(_ a: URL, _ b: URL) throws -> Bool {
        let files = try [a, b].map { try FileHandle(forReadingFrom: $0) }
        defer { for f in files { try? f.close() } }
        // Otherwise a copy that was just written would come from the memory
        forget(b)
        for f in files { _ = fcntl(f.fileDescriptor, F_NOCACHE, 1) }
        let size = try files[0].seekToEnd(), piece: UInt64 = 8 << 20, parts: UInt64 = 16
        guard try files[1].seekToEnd() == size else { return false }
        for n in 0..<parts {
            try Task.checkCancellation()
            // The last part ends with the file; parts of a small file overlap
            let offset = size > piece ? (size - piece) / (parts - 1) * n + (n == parts - 1 ? (size - piece) % (parts - 1) : 0) : 0
            let isSame = try autoreleasepool {
                let data = try files.map { f in try f.seek(toOffset: offset); return try f.read(upToCount: Int(piece)) }
                return data[0] == data[1]
            }
            if !isSame { return false }
            if size <= piece { break }
        }
        return true
    }

    /// Returns the checksum of what was read, if wanted
    @discardableResult static func copy(_ source: URL, to target: URL, step: String, withChecksum: Bool = false, report: @escaping @Sendable (ConversionProgress) -> Void) async throws -> Data? {
        let start = Date()
        let copying = Task.detached { () throws -> Data? in
            guard FileManager.default.createFile(atPath: target.path, contents: nil) else {
                throw RemuxError("Cannot write to \(target.deletingLastPathComponent().path)")
            }
            let input = try FileHandle(forReadingFrom: source), output = try FileHandle(forWritingTo: target)
            defer { try? input.close(); try? output.close() }
            let total = Double(try input.seekToEnd())
            try input.seek(toOffset: 0)
            var done = 0.0, shown = Date.distantPast
            let hash = XXH3(), hashing = DispatchGroup()
            while try autoreleasepool(invoking: {
                guard let data = try input.read(upToCount: 8 << 20), !data.isEmpty else { return false }
                // While writing, so it takes no extra time
                if withChecksum { DispatchQueue.global(qos: .userInitiated).async(group: hashing) { hash.update(data: data) } }
                defer { hashing.wait() }
                try output.write(contentsOf: data)
                done += Double(data.count)
                return true
            }) {
                try Task.checkCancellation()
                if Date().timeIntervalSince(shown) > 0.25 {
                    shown = Date()
                    let rate = done / 1e6 / max(0.001, shown.timeIntervalSince(start))
                    report(.timed(step, String(format: "%.2f of %.2f GB · %.0f MB/s", done / 1e9, total / 1e9, rate), done / max(1, total), since: start))
                }
            }
            try output.synchronize()
            try output.close()
            // Asks the drive, so a copy that was cut off is noticed
            let size = try FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64
            guard done == total, size == Int64(total) else { throw RemuxError("The copy is incomplete.") }
            guard try looksSame(source, target) else { throw RemuxError("The copy differs from the file it was made from. Check the drive and the network.") }
            return withChecksum ? hash.value() : nil
        }
        return try await withTaskCancellationHandler { try await copying.value } onCancel: { copying.cancel() }
    }

    static func freeSpace(_ folder: URL) -> (bytes: Int64, volume: String) {
        let v = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeNameKey])
        return (max(v?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v?.volumeAvailableCapacity ?? 0)), v?.volumeName ?? folder.path)
    }

    /// Reads parts of the file itself, so the network, the drive and the cable all count. Takes about a second on a slow drive.
    static func speed(of file: URL) async throws -> Double {
        let measuring = Task.detached { () throws -> Double in
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
            let size = try handle.seekToEnd(), piece = 8 << 20
            // Wakes up a sleeping hard disk, which is not counted
            try handle.seek(toOffset: 0)
            _ = try handle.read(upToCount: 1 << 20)
            var bytes = 0, seconds = 0.0
            for part in 1...3 {
                try handle.seek(toOffset: size / 4 * UInt64(part))
                for _ in 0..<6 where seconds < 1.5 {
                    try Task.checkCancellation()
                    let start = DispatchTime.now().uptimeNanoseconds
                    let count = try autoreleasepool { try handle.read(upToCount: piece)?.count ?? 0 }
                    seconds += Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
                    bytes += count
                    if count < piece { break }
                }
            }
            return seconds > 0 ? Double(bytes) / 1e6 / seconds : 0
        }
        return try await withTaskCancellationHandler { try await measuring.value } onCancel: { measuring.cancel() }
    }
}
