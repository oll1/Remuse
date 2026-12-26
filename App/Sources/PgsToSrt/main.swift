// Converts a Blu-ray PGS subtitle file (.sup) to .srt with Apple's Vision text
// recognition (English). Called by the app.
// Usage: PgsToSrt input.sup output.srt [--cues folder]
// With --cues, the folder also gets every subtitle as an image and cues.json with
// times and texts (for the subtitle editor of the app). Everything is then read twice
// in different arrangements; where the readings differ, both are given.
// Prints "progress <done> <total>" lines and finally "result <text>".
//
// Speed: Vision handles one request at a time per process, so threads do not help.
// Instead several subtitles are read per request, by several worker processes
// (this program calling itself with --worker).
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Vision

struct Bitmap { var w: Int, h: Int, px: [UInt8] }  // 0 = text, 255 = background
struct Event { var start: Double, end: Double, images: [Bitmap] }
struct Line: Codable { var text: String, glyph: [Double]?, complete: Bool }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

// MARK: PGS parsing

func decodeRLE(_ d: ArraySlice<UInt8>, _ w: Int, _ h: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: w * h)
    var i = d.startIndex, x = 0, y = 0
    func next() -> Int { defer { i += 1 }; return i < d.endIndex ? Int(d[i]) : 0 }
    while i < d.endIndex && y < h {
        var color = next(), run = 1
        if color == 0 {
            let flags = next()
            if flags == 0 { x = 0; y += 1; continue }
            run = flags & 0x3F
            if flags & 0x40 != 0 { run = run << 8 | next() }
            color = flags & 0x80 != 0 ? next() : 0
        }
        let stop = min(x + run, w)
        while x < stop { out[y * w + x] = UInt8(color); x += 1 }
    }
    return out
}

func parse(_ d: [UInt8]) -> [Event] {
    func u16(_ i: Int) -> Int { Int(d[i]) << 8 | Int(d[i + 1]) }
    var palettes: [Int: [Int: (y: Int, a: Int)]] = [:]
    var objects: [Int: (w: Int, h: Int, data: [UInt8])] = [:]
    var events: [Event] = [], current: Event?
    var composition: (time: Double, palette: Int, parts: [(id: Int, y: Int)])?
    var pos = 0
    while pos + 13 <= d.count {
        guard d[pos] == 0x50, d[pos + 1] == 0x47 else { fail("Not a valid PGS file (offset \(pos))") }
        let time = Double(u16(pos + 2) << 16 | u16(pos + 4)) / 90000
        let type = d[pos + 10], s = pos + 13, end = s + u16(pos + 11)
        pos = end
        if end > d.count { break }
        switch type {
        case 0x16:  // composition
            if d[s + 7] & 0x80 != 0 { objects = [:]; palettes = [:] }
            var parts: [(id: Int, y: Int)] = [], i = s + 11
            for _ in 0..<Int(d[s + 10]) where i + 8 <= end {
                parts.append((u16(i), u16(i + 6)))
                i += d[i + 3] & 0x80 != 0 ? 16 : 8
            }
            composition = (time, Int(d[s + 9]), parts)
        case 0x14:  // palette
            var i = s + 2
            while i + 5 <= end {
                palettes[Int(d[s]), default: [:]][Int(d[i])] = (Int(d[i + 1]), Int(d[i + 4]))
                i += 5
            }
        case 0x15:  // object, possibly split over several segments
            if d[s + 3] & 0x80 != 0 {
                objects[u16(s)] = (u16(s + 7), u16(s + 9), Array(d[(s + 11)..<end]))
            } else {
                objects[u16(s)]?.data += d[(s + 4)..<end]
            }
        case 0x80:  // end of display set
            guard let c = composition else { break }
            composition = nil
            if var e = current { e.end = c.time; events.append(e); current = nil }
            var images: [Bitmap] = []
            for part in c.parts.sorted(by: { $0.y < $1.y }) {
                guard let o = objects[part.id], o.w > 0, o.h > 0 else { continue }
                // Bright, opaque pixels are the letters; outline and background become white
                var lut = [UInt8](repeating: 255, count: 256)
                for (index, color) in palettes[c.palette] ?? [:] {
                    lut[index] = UInt8(255 - min(255, max(0, color.y - 16) * color.a / 219))
                }
                let m = 24, w = o.w + 2 * m, h = o.h + 2 * m
                var px = [UInt8](repeating: 255, count: w * h)
                let raw = decodeRLE(o.data[...], o.w, o.h)
                for y in 0..<o.h { for x in 0..<o.w { px[(y + m) * w + x + m] = lut[Int(raw[y * o.w + x])] } }
                images.append(Bitmap(w: w, h: h, px: px))
            }
            if !images.isEmpty { current = Event(start: c.time, end: c.time + 4, images: images) }
        default: break
        }
    }
    if let e = current { events.append(e) }
    return events
}

// MARK: Text recognition

// Shape of the first glyph in a text line (16x16 grid + aspect ratio), used to
// tell a music note apart from a real letter.
func firstGlyph(_ b: Bitmap, _ box: CGRect) -> [Double]? {
    let x0 = 0, x1 = min(b.w, Int(box.maxX * Double(b.w)))
    let y0 = max(0, Int((1 - box.maxY) * Double(b.h)) + 2), y1 = min(b.h, Int((1 - box.minY) * Double(b.h)) - 2)
    guard x1 > x0, y1 > y0 else { return nil }
    func ink(_ x: Int, _ y: Int) -> Bool { b.px[y * b.w + x] < 160 }
    var left = -1, right = -1, gap = 0
    for x in x0..<x1 {
        if (y0..<y1).contains(where: { ink(x, $0) }) {
            if left < 0 { left = x }
            right = x; gap = 0
        } else if left >= 0 { gap += 1; if gap >= 5 { break } }
    }
    guard left >= 0 else { return nil }
    let rows = (y0..<y1).filter { y in (left...right).contains { ink($0, y) } }
    guard let top = rows.first, let bottom = rows.last else { return nil }
    let w = right - left + 1, h = bottom - top + 1
    var grid = [Double](repeating: 0, count: 256), count = grid
    for y in top...bottom { for x in left...right {
        let cell = (y - top) * 16 / h * 16 + (x - left) * 16 / w
        count[cell] += 1
        if ink(x, y) { grid[cell] += 1 }
    } }
    return zip(grid, count).map { $1 > 0 ? $0 / $1 : 0 } + [Double(w) / Double(h) * 40]
}

// False when there is more text to the left or right of the recognized area
func coversInk(_ b: Bitmap, _ box: CGRect) -> Bool {
    let y0 = max(0, Int((1 - box.maxY) * Double(b.h)) + 4), y1 = min(b.h, Int((1 - box.minY) * Double(b.h)) - 4)
    guard y1 > y0 else { return false }
    let slack = Double(y1 - y0) * 0.4
    let columns = (0..<b.w).filter { x in (y0..<y1).contains { b.px[$0 * b.w + x] < 160 } }
    guard let left = columns.first, let right = columns.last else { return false }
    return Double(left) > box.minX * Double(b.w) - slack && Double(right) < box.maxX * Double(b.w) + slack
}

// Number of text lines in a bitmap, counted from its rows of pixels
func countRows(_ b: Bitmap) -> Int {
    var heights: [Int] = [], run = 0
    for y in 0..<b.h {
        if (0..<b.w).contains(where: { b.px[y * b.w + $0] < 160 }) { run += 1 } else if run > 0 { heights.append(run); run = 0 }
    }
    let tallest = heights.max() ?? 0
    return heights.filter { $0 * 2 > tallest }.count
}

// Signs of a misread subtitle: missing lines, cut off text or unknown words
func isSuspicious(_ lines: [Line], _ b: Bitmap) -> Bool {
    if lines.count < countRows(b) || lines.contains(where: { !$0.complete }) { return true }
    let text = lines.map(\.text).joined(separator: " ")
    var start = 0
    while start < text.utf16.count {
        let range = NSSpellChecker.shared.checkSpelling(
            of: text, startingAt: start, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        if range.location == NSNotFound || range.length == 0 { return false }
        // Capitalized words are mostly names
        if let word = (text as NSString).substring(with: range).first, word.isLowercase { return true }
        start = range.location + range.length
    }
    return false
}

func distance(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } }

func cgImage(_ b: Bitmap) -> CGImage {
    guard let provider = CGDataProvider(data: Data(b.px) as CFData),
        let image = CGImage(
            width: b.w, height: b.h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: b.w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { fail("Cannot create image") }
    return image
}

// Puts bitmaps below each other
func stack(_ parts: [Bitmap], gap: Int) -> (bitmap: Bitmap, tops: [Int]) {
    let w = parts.map(\.w).max() ?? 1, h = parts.reduce(0) { $0 + $1.h + gap }
    var px = [UInt8](repeating: 255, count: w * h), tops: [Int] = [], top = 0
    for p in parts {
        for y in 0..<p.h { px.replaceSubrange(((top + y) * w)..<((top + y) * w + p.w), with: p.px[(y * p.w)..<((y + 1) * p.w)]) }
        tops.append(top)
        top += p.h + gap
    }
    return (Bitmap(w: w, h: h, px: px), tops)
}

func textRequest() -> VNRecognizeTextRequest {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = true
    return request
}

// macOS prepares its text recognition on first use and keeps the result in a cache for each app.
// Several workers doing that at once broke the cache on macOS 27.3 (nilError, e5rtError), and then
// every attempt failed. A single process fills the cache correctly and also repairs a broken one.
func prepareRecognition(_ b: Bitmap) {
    let file = open(NSTemporaryDirectory() + "Remuse-text-recognition.lock", O_CREAT | O_RDWR, 0o600)
    if file >= 0 { flock(file, LOCK_EX) }  // another file may be read at the same time
    defer { if file >= 0 { close(file) } }
    for attempt in 1...3 {
        do { return try VNImageRequestHandler(cgImage: cgImage(b)).perform([textRequest()]) } catch {
            if attempt == 3 { fail("Text recognition failed: \(error)") }
        }
    }
}

// Stacks several bitmaps into one image, so one request reads them all (much
// faster than one request each), and splits the result up again.
func recognize(_ parts: [Bitmap]) -> [[Line]] {
    let (b, tops) = stack(parts, gap: 24)
    let request = textRequest()
    do { try VNImageRequestHandler(cgImage: cgImage(b)).perform([request]) } catch { fail("Text recognition failed: \(error)") }
    var byPart = [[VNRecognizedTextObservation]](repeating: [], count: parts.count)
    for o in request.results ?? [] {
        let y = Int((1 - o.boundingBox.midY) * Double(b.h))
        byPart[tops.lastIndex { $0 <= y } ?? 0].append(o)
    }
    return byPart.map { lines(of: $0, in: b) }
}

func lines(of observations: [VNRecognizedTextObservation], in b: Bitmap) -> [Line] {
    // Group into rows (top to bottom), then left to right within a row
    var rows: [[VNRecognizedTextObservation]] = []
    for o in observations.sorted(by: { $0.boundingBox.midY > $1.boundingBox.midY }) {
        if let last = rows.last?.first, last.boundingBox.midY - o.boundingBox.midY < last.boundingBox.height / 2 {
            rows[rows.count - 1].append(o)
        } else { rows.append([o]) }
    }
    return rows.map { row in
        let sorted = row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        return Line(
            text: sorted.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " "),
            glyph: firstGlyph(b, sorted[0].boundingBox),
            complete: coversInk(b, sorted[0].boundingBox.union(sorted.last!.boundingBox)))
    }
}

// MARK: Corrections for typical recognition errors

func replace(_ s: String, _ pattern: String, _ with: String) -> String {
    s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
}
func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

// Music notes are read as all kinds of characters. These are never a word of
// their own, so their glyphs show what a note looks like on this disc.
let surelyNote = "^[&=•¿*\"“”FfJ♪♫♬] (?=\\S)"

func noteGlyphs(_ lines: [Line]) -> [[Double]] {
    let found = lines.filter { matches($0.text, surelyNote) }.compactMap { $0.glyph }
    // Ignore one-off misreadings: a real note shape turns up several times
    return found.filter { g in found.filter { distance($0, g) < 30 }.count >= max(3, found.count / 4) }
}

let lookalikes = Dictionary(uniqueKeysWithValues: zip("АВЕКМНОРСТХаеорсух", "ABEKMHOPCTXaeopcyx"))

// After improving this, increase SubtitleReader.version in the app
func clean(_ lines: [Line], _ notes: [[Double]]) -> String {
    var text = lines.map { line -> String in
        var t = line.text
        if let g = line.glyph, notes.contains(where: { distance($0, g) < 30 }) {
            t = "♫ " + replace(t, "^\\S (?=\\S)", "")
        } else if !notes.isEmpty, matches(t, "^[&=•¿*] (?=\\S)") {
            t = "♫ " + t.dropFirst(2)
        } else {
            t = replace(t, "^[♪♬] ?", "♫ ")
        }
        t = replace(t, "(?<![\\w'’])[l|](?![\\w])", "I")
        t = replace(t, "(?<= )/$", "I")
        t = replace(t, "\\b(I'Il|I'lI|I'II|l'll|l'Il|lIl)\\b", "I'll")
        t = replace(t, "(?<=[a-z])'(Il|lI|II)\\b", "'ll")
        t = replace(t, "^1 (?=am\\b)", "I ")
        t = replace(replace(t, "…", "..."), "\\.{4,}", "...")
        return replace(t, "(?<!\\.)\\.\\.(?!\\.)", "...")
    }
    // Notes after a dash ("-♫ Hey"), then notes at the end of a line. A single character
    // there is no word, except after a number, and "&" may continue on the next line.
    text = text.map { replace($0, "^(- ?)[&б♪♬] (?=\\S)", "$1♫ ") }
    let isSong = text.contains { $0.contains("♫") }
    for i in text.indices {
        text[i] = replace(text[i], "(?<=[^\\s\\d]) \(isSong ? "[&б‹«♪♬dsSi]" : i == text.count - 1 ? "[&б‹«♪♬dsi]" : "[б‹«♪♬dsi]")$", " ♫")
        // An italic I, but not "5 / 6" or "and / or"
        text[i] = replace(text[i], "(?<!\\S)(?<!\\d )(?<!and )/(?= \\D)", "I")
        // Cyrillic letters that look like Latin ones
        text[i] = String(text[i].map { lookalikes[$0] ?? $0 })
    }
    // An opening double quote read as a single one, and the other way round
    if text.joined().filter({ $0 == "\"" }).count % 2 == 1 {
        text = text.map { replace(replace($0, "\\['(?=[^'\"]*\")", "[\""), "(?i)^(- ?)?\"(?=(cause|til|em|bout)\\b[^\"]*$)", "$1'") }
    }
    let all = text.joined()
    if all.contains("["), !all.contains("]"), let last = text.indices.last {
        // At the end, or after a name: "[Lexil Hey!"
        let end = replace(text[last], "[Il1J|]$", "]")
        if end != text[last] { text[last] = end } else if let i = text.firstIndex(where: { $0.contains("[") }) {
            text[i] = replace(text[i], "(\\[[A-Z][a-z]+)[Il1|](?= [A-Z]|\\.\\.\\.)", "$1]")
        }
    }
    if all.contains("]"), !all.contains("["), let i = text.firstIndex(where: { matches($0, "^- ?[Il1¡|][^ ].*\\]") }) {
        // The second speaker: "-Iboy 2] Oh"
        text[i] = replace(text[i], "^(- ?)[Il1¡|]", "$1[")
    } else if all.contains("]"), !all.contains("["), !text.isEmpty {
        // A narrow first glyph is the bracket itself, misread as a letter
        let narrow = matches(text[0], "^[Il1¡|](?! )") || (lines[0].glyph?.last ?? 40) < 18
        text[0] = "[" + (narrow ? String(text[0].dropFirst()) : text[0])
    }
    return text.filter { !$0.isEmpty }.joined(separator: "\n")
}

// MARK: Main

let args = CommandLine.arguments
let isWorker = args.count == 6 && args[2] == "--worker"
let cueFolder = args.count == 5 && args[3] == "--cues" ? URL(fileURLWithPath: args[4]) : nil
guard args.count == 3 || isWorker || cueFolder != nil else { fail("Usage: PgsToSrt input.sup output.srt [--cues folder]") }
guard let data = FileManager.default.contents(atPath: args[1]) else { fail("Cannot read \(args[1])") }
let events = parse([UInt8](data))

// All images in order, grouped into batches of limited height
let images = events.enumerated().flatMap { e in e.element.images.indices.map { (event: e.offset, image: $0) } }
func makeBatches(pass: Int) -> [[Int]] {
    var batches: [[Int]] = [], height = 0
    for (n, i) in images.enumerated() {
        let h = events[i.event].images[i.image].h
        if batches.isEmpty || height + h > (pass == 0 ? 2000 : 1500) { batches.append([]); height = 0 }
        batches[batches.count - 1].append(n)
        height += h
    }
    return batches
}

struct Answer: Codable { var image: Int, lines: [Line] }

// Worker: reads every n-th batch and prints one JSON line per batch
if isWorker, let worker = Int(args[3]), let count = Int(args[4]), let pass = Int(args[5]) {
    let batches = makeBatches(pass: pass)
    for n in stride(from: worker, to: batches.count, by: count) {
        autoreleasepool {
            let bitmaps = batches[n].map { events[images[$0].event].images[images[$0].image] }
            var lines = recognize(bitmaps)
            for (i, b) in bitmaps.enumerated() where bitmaps.count > 1 && isSuspicious(lines[i], b) {
                let single = recognize([b])[0]
                if !single.isEmpty { lines[i] = single }
            }
            let answer = zip(batches[n], lines).map { Answer(image: $0, lines: $1) }
            guard let json = try? JSONEncoder().encode(answer) else { fail("Cannot encode result") }
            FileHandle.standardOutput.write(json + Data("\n".utf8))
        }
    }
    exit(0)
}

func report(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }

let passes = cueFolder == nil ? 1 : 2
var done = 0
let lock = NSLock()
report("progress 0 \(images.count)")

/// Reads all images with several worker processes. Result: lines per event and image.
func readAll(pass: Int) -> [[[Line]]] {
    var results = events.map { $0.images.map { _ in [Line]() } }
    let workerCount = min(makeBatches(pass: pass).count, min(3, max(1, ProcessInfo.processInfo.activeProcessorCount / 2)))
    var processes: [(Process, Pipe)] = []
    for n in 0..<workerCount {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: args[0])  // not Bundle.main: that is the app when embedded in one
        p.arguments = [args[1], "--worker", "\(n)", "\(workerCount)", "\(pass)"]
        p.standardOutput = pipe
        do { try p.run() } catch { fail("Cannot start worker: \(error)") }
        processes.append((p, pipe))
    }
    DispatchQueue.concurrentPerform(iterations: workerCount) { n in
        var buffer = Data()
        while true {
            let chunk = processes[n].1.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            buffer += chunk
            while let end = buffer.firstIndex(of: 10) {
                let line = buffer[buffer.startIndex..<end]
                guard let answers = try? JSONDecoder().decode([Answer].self, from: Data(line)) else { fail("Invalid worker output") }
                buffer = Data(buffer[(end + 1)...])
                lock.lock()
                for a in answers { results[images[a.image].event][images[a.image].image] = a.lines }
                done += answers.count
                report("progress \(done / passes) \(images.count)")
                lock.unlock()
            }
        }
        processes[n].0.waitUntilExit()
    }
    guard processes.allSatisfy({ $0.0.terminationStatus == 0 }), done == images.count * (pass + 1) else { fail("A text recognition worker failed") }
    return results
}

func texts(_ results: [[[Line]]]) -> [String] {
    let notes = noteGlyphs(Array(results.joined().joined()))
    return results.map { clean(Array($0.joined()), notes) }
}
if let first = images.first { prepareRecognition(events[first.event].images[first.image]) }
let readings = texts(readAll(pass: 0))
let secondReadings = passes == 2 ? texts(readAll(pass: 1)) : readings

struct Cue: Codable { var start: Double, end: Double, text: String, alternative: String?, image: String }
var allCues: [Cue] = [], unreadable = 0
for (n, event) in events.enumerated() {
    let text = readings[n]
    if text.isEmpty { unreadable += 1 }
    // The same text shown again without a pause (fades, refreshes) is one subtitle
    if !text.isEmpty, let last = allCues.last, last.text == text, event.start - last.end < 0.05 {
        allCues[allCues.count - 1].end = event.end
        continue
    }
    let image = String(format: "%05d.png", n)
    allCues.append(Cue(start: event.start, end: event.end, text: text, alternative: secondReadings[n] == text ? nil : secondReadings[n], image: image))
    if let cueFolder {
        let url = cueFolder.appendingPathComponent(image)
        guard let file = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { fail("Cannot write \(url.path)") }
        CGImageDestinationAddImage(file, cgImage(stack(event.images, gap: 0).bitmap), nil)
        guard CGImageDestinationFinalize(file) else { fail("Cannot write \(url.path)") }
    }
}
if let cueFolder {
    do { try JSONEncoder().encode(allCues).write(to: cueFolder.appendingPathComponent("cues.json")) } catch { fail("\(error)") }
}
let cues = allCues.filter { !$0.text.isEmpty }
func stamp(_ t: Double) -> String {
    let ms = Int((t * 1000).rounded())
    return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
}
let srt = cues.enumerated().map { "\($0 + 1)\n\(stamp($1.start)) --> \(stamp($1.end))\n\($1.text)\n" }.joined(separator: "\n")
do { try srt.write(toFile: args[2], atomically: true, encoding: .utf8) } catch { fail("\(error)") }
report("result \(cues.count) subtitles" + (unreadable > 0 ? ", \(unreadable) images without readable text" : ""))
