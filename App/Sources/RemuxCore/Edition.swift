import Foundation

/// Versions of a film, such as "Director's Cut". Only the names of versions with another picture or length are recognized,
/// not those that only describe a box ("Collector's Edition").
enum Edition {
    private static let long = #"(?:the )?(?:(?:extended |ultimate )?director['’]?s|extended|theatrical|unrated|uncut|ultimate|special|imax|final|international) (?:cut|edition|version)"#
    private static let short = #"extended|theatrical|unrated|uncut|imax(?: enhanced)?"#

    /// At the end of a title. There are films called "Final Cut" and "Urban Legends: Final Cut", so this one needs a "The" here.
    static func split(title: String) -> (title: String, edition: String) {
        let patterns = [#"^(.+?)[ ]*(?: [-–] |: |[(\[])[ ]*("# + long + "|" + short + #")[ )\]]*$"#, #"^(.+?) ("# + long + #")$"#]
        for pattern in patterns {
            guard let (range, name) = match(pattern, in: title, group: 2), let (_, rest) = match(pattern, in: title, group: 1), !range.isEmpty else { continue }
            if name.lowercased() == "final cut" { continue }
            return (rest.trimmingCharacters(in: CharacterSet(charactersIn: " -–:")), pretty(name))
        }
        return (title, "")
    }

    /// Behind the year, where it can't be a part of the title. Returns the rest without it.
    static func split(end: String) -> (rest: String, edition: String) {
        guard let (range, name) = match(#"(?<![\p{L}\p{N}])("# + long + "|" + short + #")(?![\p{L}\p{N}])"#, in: end, group: 1) else { return (end, "") }
        var rest = end
        rest.removeSubrange(range)
        // "- Extended - 1080p" leaves an empty part
        let parts = rest.components(separatedBy: " - ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " -–()[]")) }.filter { !$0.isEmpty }
        return (end.contains(#/^[ )\]]*[-–] /#) && !parts.isEmpty ? " - " + parts.joined(separator: " - ") : "", pretty(name))
    }

    /// The way Plex marks it: "Film (1982) {edition-Director's Cut}"
    static func split(braces name: String) -> (rest: String, edition: String) {
        guard let m = name.firstMatch(of: #/ *\{edition-([^{}]+)\}/#.ignoresCase()) else { return (name, "") }
        return (name.replacingCharacters(in: m.range, with: ""), m.1.trimmingCharacters(in: .whitespaces))
    }

    /// The same for "Extended", "Extended Cut" and "The Extended Edition"
    static func key(_ name: String) -> String {
        let all = name.lowercased().replacingOccurrences(of: "[’']", with: "", options: .regularExpression).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let words = all.filter { !["the", "cut", "edition", "version", "enhanced"].contains($0) }
        return TMDB.simplified((words.isEmpty ? all : words).joined())
    }

    private static func pretty(_ name: String) -> String {
        name.split(separator: " ").map(String.init).drop { $0.lowercased() == "the" }.map { word in
            let plain = word.lowercased()
            return plain == "imax" ? "IMAX" : plain.hasPrefix("director") ? "Director's" : plain.prefix(1).uppercased() + plain.dropFirst()
        }.joined(separator: " ")
    }

    private static func match(_ pattern: String, in text: String, group: Int) -> (Range<String.Index>, String)? {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive), let m = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let range = Range(m.range(at: group), in: text) else { return nil }
        return (range, String(text[range]))
    }
}
