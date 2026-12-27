import Foundation

/// Compares the lengths of the titles on a disc with the lengths of the episodes on TMDB.
/// TMDB only knows whole minutes, usually rounded up, and some entries are all off by the same amount.
public enum EpisodeLengths {
    public enum Result: Equatable, Sendable {
        /// The numbers fit, and nothing else fits nearly as well
        case fits
        /// These numbers fit clearly better
        case better([Int])
        /// The episodes are too similar
        case unclear
        /// Neither these nor other numbers fit
        case different
        /// TMDB does not know the lengths
        case unknown
    }

    /// `titles` in seconds in the order of the disc, `minutes` per episode of the season
    public static func compare(_ titles: [Double], numbers: [Int], minutes: [Int: Int]) -> Result {
        let known = minutes.filter { $0.value > 0 }, n = titles.count
        guard n > 0, n == numbers.count, !known.isEmpty else { return .unknown }

        // Other places in the season in the same order, and another order of the same episodes
        var others: Set<[Int]> = []
        for first in known.keys { others.insert(Array(first..<(first + n))) }
        others.formUnion(n <= 6 ? orders(numbers) : swaps(numbers))
        others.remove(numbers)

        // Several titles that all fit to the minute are no coincidence, unless other numbers nearly do as well
        if n > 1 {
            let all = [numbers] + others
            let exact = all.filter { o in rounding(titles, o, known).map { $0 == 0 } ?? false }
            if exact.count == 1, all.allSatisfy({ $0 == exact[0] || rounding(titles, $0, known).map { $0 > 1 } ?? true }) {
                return exact[0] == numbers ? .fits : .better(exact[0])
            }
            if !exact.isEmpty { return .unclear }
        }

        // Otherwise TMDB is less exact here, so only clear differences count
        let now = misfit(titles, numbers, known)
        let ranked = others.compactMap { o in misfit(titles, o, known).map { (numbers: o, misfit: $0) } }.sorted { ($0.misfit, $0.numbers[0]) < ($1.misfit, $1.numbers[0]) }
        // More titles add up more rounding errors
        let margin = max(2, 0.4 * Double(n)), limit = max(1.5, Double(n))
        guard let now else {
            // A number the season does not have, or an episode without a length
            guard numbers.contains(where: { minutes[$0] == nil }), let best = ranked.first, best.misfit <= limit else { return .unknown }
            return ranked.count > 1 && ranked[1].misfit - best.misfit < margin ? .unclear : .better(best.numbers)
        }
        guard let best = ranked.first else { return now <= limit ? .fits : .different }
        if now - best.misfit >= margin, best.misfit <= limit {
            return ranked.count > 1 && ranked[1].misfit - best.misfit < margin ? .unclear : .better(best.numbers)
        }
        if now > limit { return .different }
        return best.misfit - now >= margin ? .fits : .unclear
    }

    /// Titles whose length is far from their episode, compared with the others
    public static func outliers(_ titles: [Double], numbers: [Int], minutes: [Int: Int]) -> Set<Int> {
        let off = zip(titles, numbers).map { seconds, number in minutes[number].flatMap { $0 > 0 ? Double($0) - seconds / 60 : nil } }
        let all = off.compactMap { $0 }
        let usual = all.count >= 3 ? median(all) : 0.5
        return Set(off.indices.filter { i in off[i].map { abs($0 - usual) > 3 } ?? false })
    }

    /// Files whose length fits other episodes clearly better than the one in their name. Gives the episodes for each file, mostly none.
    /// Names are usually right and any set of episodes can be there, so this is stricter than for the titles of a disc.
    public static func others(_ files: [(number: Int, seconds: Double)], minutes: [Int: Int]) -> [[Int]] {
        let known = minutes.filter { $0.value > 0 }
        var result = files.map { _ in [Int]() }
        // Tests and trailers say nothing
        guard let shortest = known.values.min() else { return result }
        let usable = files.indices.filter { files[$0].seconds / 60 > Double(shortest) * 0.6 }

        // An MKV and its MP4 count once
        var groups: [[Int]] = []
        for i in usable.sorted(by: { (files[$0].number, files[$0].seconds) < (files[$1].number, files[$1].seconds) }) {
            if let last = groups.last?[0], files[last].number == files[i].number, abs(files[last].seconds - files[i].seconds) < 30 { groups[groups.count - 1].append(i) }
            else { groups.append([i]) }
        }
        let numbers = groups.map { files[$0[0]].number }, seconds = groups.map { files[$0[0]].seconds }
        if groups.count > 1, Set(numbers).count == numbers.count, case .better(let new) = compare(seconds, numbers: numbers, minutes: minutes) {
            for (group, pair) in zip(groups, zip(numbers, new)) where pair.0 != pair.1 { for i in group { result[i] = [pair.1] } }
            return result
        }

        // Each file alone. From three on, the others show how exact TMDB is for this season.
        let off = zip(numbers, seconds).compactMap { number, s in known[number].map { Double($0) - s / 60 } }
        let usual = off.count >= 3 ? median(off) : 0.5
        for (group, (number, s)) in zip(groups, zip(numbers, seconds)) {
            func distance(_ m: Int) -> Double { abs(Double(m) - s / 60 - usual) }
            // Without a length nothing can be said about an episode, but one that the season does not have is wrong
            guard let now = known[number].map(distance) ?? (minutes[number] == nil ? .infinity : nil), now > 3 else { continue }
            let better = known.filter { distance($0.value) <= 1.5 && now - distance($0.value) >= 2 }.keys.sorted()
            // Too many are as good as none
            if better.count <= 3 { for i in group { result[i] = better } }
        }
        return result
    }

    /// "episode 2" or "episodes 2 or 5"
    public static func text(_ numbers: [Int]) -> String {
        "The length fits episode\(numbers.count == 1 ? "" : "s") \(numbers.map(String.init).formatted(.list(type: .or).locale(FileReport.locale))) better"
    }

    /// How far the worst title is from its episode in minutes, apart from rounding. Nil when a length is missing.
    private static func rounding(_ titles: [Double], _ numbers: [Int], _ minutes: [Int: Int]) -> Double? {
        var worst = 0.0
        for (seconds, number) in zip(titles, numbers) {
            guard let m = minutes[number] else { return nil }
            let off = Double(m) - seconds / 60
            worst = max(worst, -0.6 - off, off - 1.1)
        }
        return worst
    }

    /// In minutes over all titles. Nil when a length is missing.
    private static func misfit(_ titles: [Double], _ numbers: [Int], _ minutes: [Int: Int]) -> Double? {
        var off: [Double] = []
        for (seconds, number) in zip(titles, numbers) {
            guard let m = minutes[number] else { return nil }
            off.append(Double(m) - seconds / 60)
        }
        let usual = median(off)
        // Several episodes that are all off by the same amount still show their order, one alone does not
        return off.reduce(0) { $0 + abs($1 - usual) } + max(0, abs(usual - 0.5) - 1) * (off.count >= 3 ? 0.25 : 1)
    }

    private static func median(_ values: [Double]) -> Double {
        let v = values.sorted(), n = v.count
        return n % 2 == 1 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) / 2
    }

    private static func orders(_ numbers: [Int]) -> [[Int]] {
        guard numbers.count > 1 else { return [numbers] }
        return numbers.indices.flatMap { i -> [[Int]] in
            var rest = numbers
            let first = rest.remove(at: i)
            return orders(rest).map { [first] + $0 }
        }
    }
    private static func swaps(_ numbers: [Int]) -> [[Int]] {
        numbers.indices.flatMap { i in
            numbers.indices.filter { $0 > i }.map { j in
                var other = numbers
                other.swapAt(i, j)
                return other
            }
        }
    }
}
