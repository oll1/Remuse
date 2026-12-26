import Foundation

/// Words corrected in the subtitle editor, remembered for the other episodes of a series.
/// They are only suggested, never applied without asking.
public struct Corrections: Sendable {
    /// Wrong word → right word
    public typealias Words = [String: String]

    public let file: URL
    public static var defaultFile: URL { AppFolder.url.appendingPathComponent("corrections.json") }
    public init(file: URL = defaultFile) { self.file = file }

    private func all() throws -> [String: Words] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: Words].self, from: Data(contentsOf: file))
    }
    private func key(_ series: String) -> String { series.trimmingCharacters(in: .whitespaces).lowercased() }

    public func load(series: String) -> Words { (try? all()[key(series)]) ?? [:] }

    /// An unreadable file is not overwritten but reported
    public func save(_ words: Words, series: String) throws {
        guard !key(series).isEmpty else { return }
        var content = try all()
        guard content[key(series)] ?? [:] != words else { return }
        content[key(series)] = words.isEmpty ? nil : words
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(content).write(to: file, options: .atomic)
    }

    // MARK: Words

    /// Words that were replaced one by one. Real words are left out ("the" → "they" only fits in one place).
    public static func learn(from cues: [SubtitleCue], isWord: (String) -> Bool) -> Words {
        var words: Words = [:]
        for cue in cues where cue.text != cue.original {
            let old = split(cue.original), new = split(cue.text)
            guard old.count == new.count else { continue }
            for (a, b) in zip(old, new) where a != b {
                var wrong = a, right = b
                for end in ["'s", "’s"] where wrong.hasSuffix(end) && right.hasSuffix(end) { wrong.removeLast(2); right.removeLast(2) }
                if wrong.count >= 3, wrong.contains(where: \.isLetter), !isWord(wrong) { words[wrong] = right }
            }
        }
        return words
    }

    /// The corrected text, or nil when no remembered word occurs
    public static func apply(_ words: Words, to text: String) -> String? {
        var result = "", rest = text.startIndex
        for m in text.matches(of: word) {
            result += text[rest..<m.range.lowerBound]
            let found = String(m.0), stem = found.hasSuffix("'s") || found.hasSuffix("’s") ? String(found.dropLast(2)) : found
            result += words[found] ?? words[stem].map { $0 + found.dropFirst(stem.count) } ?? found
            rest = m.range.upperBound
        }
        result += text[rest...]
        return result == text ? nil : result
    }

    private static var word: Regex<Substring> { #/[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)*/# }
    private static func split(_ s: String) -> [String] { s.matches(of: word).map { String($0.0) } }
}
