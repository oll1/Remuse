import CoreImage
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One or two frames as a PNG, with the names of the files above and the times below them
public struct StillExport: @unchecked Sendable {
    let pictures: [(image: CGImage, name: String, time: Double)]
    /// Nil: next to each other. Otherwise the place of the border, from 0 to 1.
    let border: Double?
    let zoom: Double
    /// The place in the middle, from 0 to 1, counted from the top left
    let center: CGPoint

    public init(_ pictures: [(image: CGImage, name: String, time: Double)], border: Double?, zoom: Double, center: CGPoint) {
        self.pictures = pictures
        self.border = pictures.count == 2 ? border.map { min(1, max(0, $0)) } : nil
        self.zoom = max(1, zoom)
        // Without black edges next to an enlarged picture
        let edge = 0.5 / max(1, zoom)
        self.center = CGPoint(x: min(1 - edge, max(edge, center.x)), y: min(1 - edge, max(edge, center.y)))
    }

    public func png() throws -> Data {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw Self.failed }
        CGImageDestinationAddImage(target, try image(), nil)
        guard CGImageDestinationFinalize(target) else { throw Self.failed }
        return data as Data
    }
    private static let failed = RemuxError("The picture could not be made.")

    /// In the size of the bigger video
    func image() throws -> CGImage {
        guard let biggest = pictures.map(\.image).max(by: { $0.width < $1.width }), let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw Self.failed }
        let cell = CGSize(width: biggest.width, height: biggest.height), columns = border == nil ? pictures.count : 1
        let gap = columns > 1 ? max(2, cell.width / 480).rounded() : 0, bar = max(24, cell.width / 32).rounded()
        let width = cell.width * Double(columns) + gap * Double(columns - 1)
        guard let c = CGContext(data: nil, width: Int(width), height: Int(cell.height + 2 * bar), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Self.failed }
        c.setFillColor(CGColor(gray: 0.08, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: width, height: cell.height + 2 * bar))

        for (n, picture) in pictures.enumerated() {
            let image = try Self.normal(picture.image, space), left = border == nil ? Double(n) * (cell.width + gap) : 0
            let area = CGRect(x: left, y: bar, width: cell.width, height: cell.height)
            c.saveGState()
            c.clip(to: border.map { n == 0 ? area : CGRect(x: area.width * $0, y: bar, width: area.width * (1 - $0), height: area.height) } ?? area)
            let scale = min(area.width / Double(image.width), area.height / Double(image.height)) * zoom
            let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
            c.interpolationQuality = zoom > 1 ? .none : .high
            // Core Graphics counts from the bottom
            c.draw(image, in: CGRect(x: area.midX - center.x * size.width, y: area.midY - (1 - center.y) * size.height, width: size.width, height: size.height))
            c.restoreGState()

            let isHalf = border != nil
            for (text, y) in [(picture.name, bar + cell.height), (Self.text(picture.time), 0)] {
                write(text, in: c, CGRect(x: left + (isHalf && n == 1 ? cell.width / 2 : 0), y: y, width: isHalf ? cell.width / 2 : cell.width, height: bar), isRight: isHalf && n == 1)
            }
        }
        if let border {
            let line = max(2, cell.width / 960).rounded()
            c.setFillColor(CGColor(gray: 1, alpha: 1))
            c.fill(CGRect(x: min(cell.width - line, max(0, cell.width * border - line / 2)), y: bar, width: line, height: cell.height))
        }
        guard let made = c.makeImage() else { throw Self.failed }
        return made
    }

    /// "1:02:03.500", because the files can be some frames apart
    static func text(_ seconds: Double) -> String {
        let all = Int((max(0, seconds) * 1000).rounded())
        return formatDuration(Double(all / 1000)) + String(format: ".%03d", all % 1000)
    }

    /// Most programs show PNGs with HDR in wrong colors
    private static func normal(_ image: CGImage, _ space: CGColorSpace) throws -> CGImage {
        let picture = CIImage(cgImage: image, options: [.toneMapHDRtoSDR: true])
        guard let made = CIContext().createCGImage(picture, from: picture.extent, format: .RGBA8, colorSpace: space) else { throw failed }
        return made
    }

    /// Smaller when a name is long, and shortened in the middle when that is not enough
    private func write(_ text: String, in c: CGContext, _ area: CGRect, isRight: Bool) {
        let space = area.height * 0.4, room = area.width - 2 * space
        func line(_ text: String, _ size: Double) -> CTLine {
            let font = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            ]))
        }
        func width(_ line: CTLine) -> Double { CTLineGetTypographicBounds(line, nil, nil, nil) }
        let normal = area.height * 0.46, size = max(normal * 0.6, normal * min(1, room / max(1, width(line(text, normal)))))
        var fitting = line(text, size)
        if width(fitting) > room { fitting = CTLineCreateTruncatedLine(fitting, room, .middle, line("…", size)) ?? fitting }
        c.textPosition = CGPoint(x: isRight ? area.maxX - space - width(fitting) : area.minX + space, y: area.midY - size * 0.35)
        CTLineDraw(fitting, c)
    }
}
