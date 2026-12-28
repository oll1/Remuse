import Foundation

extension MKVTags {
    /// The ID that every MKV gets from the program that made it. MediaInfo shows it as "Unique ID". It stays when tags are changed.
    /// 32 characters, unlike the 64 of `ContentHash.id`. Only reads a few parts of the file.
    public static func uniqueID(_ url: URL) -> String? {
        guard isSupported(url), let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        func read(_ offset: UInt64, _ count: Int) -> [UInt8] {
            guard (try? file.seek(toOffset: offset)) != nil else { return [] }
            return (try? file.read(upToCount: count)).flatMap { $0 }.map(Array.init) ?? []
        }
        /// A number whose first byte tells its length. `isID`: the mark of the length belongs to it.
        func number(_ d: [UInt8], _ at: inout Int, isID: Bool) -> UInt64? {
            guard at < d.count, case let length = d[at].leadingZeroBitCount + 1, length <= 8, d.count - at >= length else { return nil }
            var value = UInt64(isID ? d[at] : d[at] & UInt8(truncatingIfNeeded: 0xFF >> length))
            for i in 1..<length { value = value << 8 | UInt64(d[at + i]) }
            at += length
            return value
        }
        func element(_ offset: UInt64) -> (id: UInt64, body: UInt64, size: UInt64)? {
            let head = read(offset, 12)
            var at = 0
            guard let id = number(head, &at, isID: true), let size = number(head, &at, isID: false) else { return nil }
            return (id, offset + UInt64(at), size)
        }
        func parts(_ d: [UInt8]) -> [(id: UInt64, body: [UInt8])] {
            var found: [(UInt64, [UInt8])] = [], at = 0
            while let id = number(d, &at, isID: true), let size = number(d, &at, isID: false), size <= UInt64(d.count - at) {
                found.append((id, Array(d[at..<at + Int(size)])))
                at += Int(size)
            }
            return found
        }
        func id(_ info: (id: UInt64, body: UInt64, size: UInt64)) -> String? {
            guard info.id == 0x1549A966, info.size < 1 << 20, let id = parts(read(info.body, Int(info.size))).first(where: { $0.id == 0x73A4 })?.body, id.count == 16, id.contains(where: { $0 != 0 }) else { return nil }
            return id.map { String(format: "%02x", $0) }.joined()
        }

        guard let start = element(0), start.id == 0x1A45DFA3, let segment = element(start.body + start.size), segment.id == 0x18538067 else { return nil }
        var at = segment.body, places: [UInt64] = []
        // Up to the first pictures. After a change, the information can be at the end, and the list at the start tells where.
        for _ in 0..<50 {
            guard let next = element(at), next.id != 0x1F43B675 else { break }
            if next.id == 0x1549A966 { return id(next) }
            if next.id == 0x114D9B74, next.size < 1 << 20 {
                for entry in parts(read(next.body, Int(next.size))) where entry.id == 0x4DBB {
                    let entry = parts(entry.body)
                    guard entry.first(where: { $0.id == 0x53AB })?.body == [0x15, 0x49, 0xA9, 0x66], let place = entry.first(where: { $0.id == 0x53AC })?.body, place.count <= 8 else { continue }
                    places.append(place.reduce(0) { $0 << 8 | UInt64($1) })
                }
            }
            at = next.body + next.size
        }
        return places.lazy.compactMap { element(segment.body &+ $0) }.compactMap(id).first
    }
}
