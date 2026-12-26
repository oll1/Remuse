// Draws the app icon and writes AppIcon.icns next to this file.
// Run after changing it: swift App/Icon/make-icon.swift
import AppKit

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
}
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil) }

/// Everything is laid out on a 1024 point canvas, origin at the bottom left.
func draw(_ c: CGContext, small: Bool) {
    let body = CGRect(x: 100, y: 100, width: 824, height: 824), shape = rounded(body, 186)

    // Drop shadow and background
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    c.addPath(shape); c.setFillColor(color(0x1B1147)); c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(shape); c.clip()
    c.drawLinearGradient(gradient([(0, color(0x5B2BE0)), (0.5, color(0x35188F)), (1, color(0x120A36))]),
        start: CGPoint(x: 200, y: 924), end: CGPoint(x: 800, y: 100), options: [])
    c.drawRadialGradient(gradient([(0, color(0xFF4FA3, 0.75)), (1, color(0xFF4FA3, 0))]),
        startCenter: CGPoint(x: 850, y: 850), startRadius: 0, endCenter: CGPoint(x: 850, y: 850), endRadius: 560, options: [])
    c.drawRadialGradient(gradient([(0, color(0x21C7FF, 0.55)), (1, color(0x21C7FF, 0))]),
        startCenter: CGPoint(x: 160, y: 200), startRadius: 0, endCenter: CGPoint(x: 160, y: 200), endRadius: 480, options: [])

    // Film strip running diagonally through the background
    c.saveGState()
    c.translateBy(x: 512, y: 512); c.rotate(by: 0.42)
    let strip = CGRect(x: -760, y: -290, width: 1520, height: 580)
    c.setFillColor(color(0x0B0626, 0.42)); c.fill(strip)
    c.setFillColor(color(0xFFFFFF, 0.2))
    c.fill(CGRect(x: -760, y: 286, width: 1520, height: 4)); c.fill(CGRect(x: -760, y: -290, width: 1520, height: 4))
    let step: CGFloat = small ? 152 : 95, hole: CGFloat = small ? 78 : 50
    for x in stride(from: -760 + step / 2, to: 760, by: step) {
        for y: CGFloat in [240, -240] {
            c.addPath(rounded(CGRect(x: x - hole / 2, y: y - 20, width: hole, height: 40), 12))
        }
    }
    c.setFillColor(color(0xFFFFFF, 0.34)); c.fillPath()
    c.restoreGState()

    // Glossy light from above
    c.drawLinearGradient(gradient([(0, color(0xFFFFFF, 0.22)), (1, color(0xFFFFFF, 0))]),
        start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])

    // Play button with rounded corners
    let play = CGMutablePath(), a = CGPoint(x: 388, y: 772), b = CGPoint(x: 388, y: 392), t = CGPoint(x: 722, y: 582)
    play.move(to: CGPoint(x: 388, y: 582))
    play.addArc(tangent1End: a, tangent2End: t, radius: 46)
    play.addArc(tangent1End: t, tangent2End: b, radius: 46)
    play.addArc(tangent1End: b, tangent2End: a, radius: 46)
    play.closeSubpath()
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -14), blur: 44, color: color(0x08031F, 0.65))
    c.addPath(play); c.setFillColor(color(0xFFFFFF)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(play); c.clip()
    c.drawLinearGradient(gradient([(0, color(0xFFE27A)), (0.5, color(0xFF8A4C)), (1, color(0xFF3D8B))]),
        start: CGPoint(x: 400, y: 780), end: CGPoint(x: 600, y: 400), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.drawLinearGradient(gradient([(0, color(0xFFFFFF, 0.5)), (1, color(0xFFFFFF, 0))]),
        start: CGPoint(x: 470, y: 780), end: CGPoint(x: 500, y: 600), options: [])
    c.restoreGState()

    // Subtitle lines
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: color(0x08031F, 0.6))
    c.setFillColor(color(0xFFFFFF, 0.96))
    if small {
        c.addPath(rounded(CGRect(x: 272, y: 212, width: 480, height: 76), 38))
    } else {
        for r in [CGRect(x: 262, y: 270, width: 316, height: 44), CGRect(x: 606, y: 270, width: 156, height: 44),
                  CGRect(x: 342, y: 196, width: 130, height: 44), CGRect(x: 500, y: 196, width: 182, height: 44)] { c.addPath(rounded(r, 22)) }
    }
    c.fillPath()
    c.restoreGState()
    c.restoreGState()

    // Fine bright edge
    c.addPath(rounded(body.insetBy(dx: 2, dy: 2), 184)); c.setLineWidth(4); c.replacePathWithStrokedPath(); c.clip()
    c.drawLinearGradient(gradient([(0, color(0xFFFFFF, 0.55)), (1, color(0xFFFFFF, 0.08))]),
        start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
}

func png(_ pixels: Int) -> Data {
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    draw(c, small: pixels <= 64)
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
for size in [16, 32, 128, 256, 512] {
    try png(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", folder.appendingPathComponent("AppIcon.icns").path]
try tool.run()
tool.waitUntilExit()
guard tool.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Written: \(folder.path)/AppIcon.icns")
