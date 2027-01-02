import Foundation

extension Library {
    /// What a whole list consists of. Tests and files that can't be read are left out.
    public struct Overview: Sendable {
        public struct Share: Sendable, Equatable, Identifiable {
            public let name: String, count: Int
            public var id: String { name }
        }
        /// A series, or all movies
        public struct Group: Sendable, Identifiable {
            public let id: String, name: String
            public let files: Int, bytes: Int64, duration: Double, score: Int
            /// To show only these files
            public var search: Search {
                var s = Search()
                if id.isEmpty { s.isShow = false } else { s.group = .init(key: id, season: nil, name: name) }
                return s
            }
        }
        public let files: Int, bytes: Int64, duration: Double
        /// Average of all files
        public let score: Int
        public let resolutions: [Share], ranges: [Share], sounds: [Share]
        /// The biggest first
        public let groups: [Group]
        /// The lowest scores first. Files with a better copy in the list are left out, because they are already marked.
        public let lowest: [Row]
    }

    public static func overview(_ rows: [Row], lowest count: Int = 10) -> Overview {
        let rows = rows.filter { $0.file?.report != nil && $0.file?.isTest == false }, files = rows.compactMap(\.file)
        func average(_ rows: [Row]) -> Int { rows.isEmpty ? 0 : Int((Double(rows.reduce(0) { $0 + $1.points }) / Double(rows.count)).rounded()) }
        func bytes(_ rows: [Row]) -> Int64 { rows.reduce(0) { $0 + $1.bytes } }
        func duration(_ rows: [Row]) -> Double { rows.reduce(0) { $0 + ($1.file?.report?.duration ?? 0) } }
        /// In a fixed order, so that the best is always at the top
        func shares(_ order: [String], _ value: (FileReport) -> String) -> [Overview.Share] {
            let counts = Dictionary(grouping: files.compactMap(\.report), by: value).mapValues(\.count)
            return (order + counts.keys.filter { !order.contains($0) }.sorted()).compactMap { name in counts[name].map { .init(name: name, count: $0) } }
        }
        let names = Dictionary(uniqueKeysWithValues: series(files).map { ($0.key, $0.name) })
        let groups = Dictionary(grouping: zip(keys(files), rows)) { key, row in row.isEpisode ? key : "" }.map { key, all in
            let rows = all.map(\.1)
            return Overview.Group(id: key, name: key.isEmpty ? "Movies" : names[key] ?? key, files: rows.count, bytes: bytes(rows), duration: duration(rows), score: average(rows))
        }
        return Overview(
            files: rows.count, bytes: bytes(rows), duration: duration(rows), score: average(rows),
            resolutions: shares(["4K", "1080p", "720p", "SD"], \.resolutionText),
            ranges: shares(["Dolby Vision", "HDR10+", "HDR10", "HLG", "SDR"], \.rangeText),
            sounds: shares(["Dolby Atmos", "DTS:X", "Lossless", "Compressed", "None"], \.soundKind),
            groups: groups.sorted { ($0.bytes, $1.name) > ($1.bytes, $0.name) },
            lowest: Array(rows.filter { if case .worse = $0.copy { false } else { true } }.sorted { ($0.points, $0.order) < ($1.points, $1.order) }.prefix(count)))
    }
}
