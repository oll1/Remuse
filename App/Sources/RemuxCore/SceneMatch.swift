import Accelerate
import Foundation

/// Finds the scene of one file in another one, for example when a version has a different intro.
/// The sound tells quickly where it is, the movement in the picture tells the exact frame. Sizes, black bars, colors and languages may differ.
public enum SceneMatch {
    /// How far away it looks, in seconds, up to an hour for extended versions. The first step is usually enough.
    static let steps: [ClosedRange<Double>] = {
        let far = [180.0, 600, 1200, 1800, 2700, 3600]
        return [-180...180] + zip(far, far.dropFirst()).flatMap { [$0...$1, -$1 ... -$0] }
    }()
    static let window = 8.0
    private static let soundWindow = 30.0, rate = 100.0, columns = 32, rows = 12

    /// How much later the scene at `time` is in `right`. Nil when it was not found. `expected`: where to look first.
    public static func find(_ left: FileReport, at time: Double, in right: FileReport, expected: Double = 0, report: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Double? {
        report("Reading the scene…")
        let start = max(0, min(time - 2, left.duration - window)), clip = try await frames(left, from: start, length: window)
        guard clip.hasMovement else { throw RemuxError("There is too little movement here to compare. Try another scene.") }
        /// Compares the picture around a place
        func check(_ shift: Double, _ reach: Double) async throws -> Double? {
            let from = max(0, start + shift - reach), to = min(right.duration, start + shift + window + reach)
            guard to - from >= window else { return nil }
            let other = try await frames(right, from: from, length: to - from)
            guard let match = place(of: clip, in: other), let first = clip.times.firstIndex(where: { $0 >= time - 0.001 }) else { return nil }
            // A bit before the frame, so that rounding never shows the one before or after it
            return match.time(ofFrame: first) - time - clip.step / 4
        }

        if let (a, b) = tracks(left, right) {
            let from = max(0, min(time - soundWindow / 2, left.duration - soundWindow))
            let sound = try await loudness(left, track: a, from: from, length: soundWindow)
            if sound.count > Int(10 * rate) {
                for step in steps {
                    let first = max(0, from + expected + step.lowerBound), last = min(right.duration, from + expected + step.upperBound + soundWindow)
                    guard last - first >= soundWindow else { continue }
                    let far = Int(max(abs(step.lowerBound), abs(step.upperBound)) / 60)
                    report("Looking up to \(far) minutes away…")
                    let other = try await loudness(right, track: b, from: first, length: last - first)
                    for at in peaks(sound, in: other) {
                        report("Comparing the picture…")
                        if let found = try await check(first + Double(at) / rate - from, 1.5) { return found }
                    }
                }
            }
        }
        // Without sound, or when it is too different. This is much slower.
        report("Comparing only the picture…")
        return try await check(expected, 40)
    }

    // MARK: Sound

    /// Tracks in the same language, if there are any. Music and noises are the same in the others.
    static func tracks(_ left: FileReport, _ right: FileReport) -> (Int, Int)? {
        func order(_ file: FileReport) -> [Int] {
            func value(_ i: Int) -> Int { (file.audio[i].isSigns ? 2 : 0) + (file.audio[i].isDefault ? 0 : 1) }
            return file.audio.indices.sorted { (value($0), $0) < (value($1), $1) }
        }
        let a = order(left), b = order(right)
        for i in a where !left.audio[i].isSigns {
            if let j = b.first(where: { !right.audio[$0].isSigns && right.audio[$0].language == left.audio[i].language }) { return (i, j) }
        }
        return a.first.flatMap { i in b.first.map { (i, $0) } }
    }

    private static func run(_ arguments: [String]) async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await ProcessRunner.output(Tools.locate("ffmpeg"), ["-nostdin", "-hide_banner", "-loglevel", "error", "-y"] + arguments + [file.path])
        return (try? Data(contentsOf: file)) ?? Data()
    }
    private static func text(_ seconds: Double) -> String { String(format: "%.4f", seconds) }

    /// How loud it is 100 times per second, compared with the second around it. Independent of volume and channels.
    private static func loudness(_ file: FileReport, track: Int, from: Double, length: Double) async throws -> [Float] {
        let data = try await run(["-ss", text(from), "-t", text(length), "-i", file.url.path, "-map", "0:a:\(track)", "-vn", "-ac", "1", "-ar", "8000", "-c:a", "pcm_s16le", "-f", "s16le"])
        let size = 8000 / Int(rate)
        let samples = data.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map(Float.init) }
        let levels = stride(from: 0, to: samples.count - size + 1, by: size).map { at in
            log(1 + samples[at..<at + size].reduce(0) { $0 + $1 * $1 } / Float(size))
        }
        return flattened(levels)
    }
    static func flattened(_ levels: [Float]) -> [Float] {
        let reach = Int(rate / 2)
        var sums: [Double] = [0]
        for level in levels { sums.append(sums.last! + Double(level)) }
        return levels.indices.map { i in
            let a = max(0, i - reach), b = min(levels.count, i + reach + 1)
            return levels[i] - Float((sums[b] - sums[a]) / Double(b - a))
        }
    }

    /// Up to three places that fit best
    static func peaks(_ part: [Float], in all: [Float], atLeast: Float = 0.3) -> [Int] {
        var scores = correlation(part, in: all), found: [Int] = []
        while found.count < 3, let best = scores.indices.max(by: { scores[$0] < scores[$1] }), scores[best] >= atLeast {
            found.append(best)
            for i in max(0, best - Int(rate))...min(scores.count - 1, best + Int(rate)) { scores[i] = -1 }
        }
        return found
    }

    /// From -1 to 1 for each place of `part` in `all`, moved by `step` values
    static func correlation(_ part: [Float], in all: [Float], step: Int = 1) -> [Float] {
        guard !part.isEmpty, all.count >= part.count else { return [] }
        let length = vDSP.sumOfSquares(part).squareRoot()
        return all.withUnsafeBufferPointer { all in
            stride(from: 0, through: all.count - part.count, by: step).map { at in
                let other = UnsafeBufferPointer(rebasing: all[at..<at + part.count]), size = vDSP.sumOfSquares(other).squareRoot() * length
                return size > 0 ? vDSP.dot(part, other) / size : 0
            }
        }
    }

    // MARK: Picture

    struct Frames {
        var times: [Double]
        /// Brightness of all frames, one after the other
        var pixels: [Float]
        static let size = columns * rows
        var step: Double { times.count > 1 ? (times.last! - times[0]) / Double(times.count - 1) : 1 / 24 }
        /// What changes from one frame to the next
        var changes: [Float] { pixels.count > Self.size ? vDSP.subtract(pixels[Self.size...], pixels[..<(pixels.count - Self.size)]) : [] }
        /// A picture that only has noise can't be recognized
        var hasMovement: Bool {
            let changes = changes
            return !changes.isEmpty && vDSP.rootMeanSquare(changes) > 0.001
        }
        /// Of the same frame rate as the other file
        func resampled(_ step: Double) -> Frames {
            guard let first = times.first, abs(self.step / step - 1) > 0.002 else { return self }
            var new = Frames(times: [], pixels: []), at = 0
            for n in 0... {
                let time = first + Double(n) * step
                guard time <= times.last! else { break }
                while at + 1 < times.count, abs(times[at + 1] - time) < abs(times[at] - time) { at += 1 }
                new.times.append(times[at])
                new.pixels += pixels[at * Self.size..<(at + 1) * Self.size]
            }
            return new
        }
    }

    /// Small gray pictures of the middle, which is the same with and without black bars
    static func frames(_ file: FileReport, from: Double, length: Double) async throws -> Frames {
        let list = FileManager.default.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: list) }
        let filter = "[0:v:0]crop=w=iw:h='min(ih,trunc(iw*sar/2.5/2)*2)',scale=\(columns):\(rows):flags=area:out_range=pc,format=gray16le,split[a][b]"
        // The graphics chip is much faster with 4K. ffmpeg goes on without it when it can't be used.
        let data = try await run(["-hwaccel", "videotoolbox", "-ss", text(from), "-t", text(length), "-i", file.url.path, "-filter_complex", filter,
            "-map", "[a]", "-fps_mode", "passthrough", "-enc_time_base", "1:90000", "-f", "framecrc", list.path, "-map", "[b]", "-fps_mode", "passthrough", "-f", "rawvideo"])
        let times = (try String(contentsOf: list, encoding: .utf8)).split(separator: "\n").filter { !$0.hasPrefix("#") }.compactMap { line in
            line.split(separator: ",").dropFirst(2).first.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }.map { from + $0 / 90000 }
        }
        let pixels = data.withUnsafeBytes { raw in raw.bindMemory(to: UInt16.self).map { Float($0) / 65535 } }, count = min(times.count, pixels.count / Frames.size)
        return Frames(times: Array(times.prefix(count)), pixels: Array(pixels.prefix(count * Frames.size)))
    }

    struct Place {
        let frames: Frames, first: Int, score: Float, likeness: Float
        func time(ofFrame n: Int) -> Double { first + n < frames.times.count ? frames.times[first + n] : frames.times[first] + Double(n) * frames.step }
    }
    /// Where all of `clip` is in `all`. The movement decides about the frame, the picture itself whether it is the same scene.
    static func place(of clip: Frames, in all: Frames) -> Place? {
        let all = all.resampled(clip.step), scores = correlation(clip.changes, in: all.changes, step: Frames.size)
        guard let best = scores.indices.max(by: { scores[$0] < scores[$1] }) else { return nil }
        let count = clip.times.count
        let likeness = (0..<count).map { n -> Float in
            func picture(_ f: Frames, _ i: Int) -> [Float] {
                let p = Array(f.pixels[i * Frames.size..<(i + 1) * Frames.size])
                return vDSP.add(-vDSP.mean(p), p)
            }
            return correlation(picture(clip, n), in: picture(all, best + n)).first ?? 0
        }.reduce(0, +) / Float(max(1, count))
        let place = Place(frames: all, first: best, score: scores[best], likeness: likeness)
        return place.score >= 0.4 && place.likeness >= 0.6 ? place : nil
    }
}
