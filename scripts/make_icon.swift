// Draws the Sotto app icon and writes the asset catalog entries.
// Usage: swift scripts/make_icon.swift <path to Assets.xcassets>

import AppKit
import Foundation

let bars: [CGFloat] = [0.38, 0.68, 1.0, 0.68, 0.38]

func drawIcon(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let size = CGFloat(pixels)

    // macOS icon grid: the tile is 824/1024 of the canvas, centered.
    let inset = size * 100 / 1024
    let tile = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = tile.width * 0.2237
    let shape = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)

    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowBlurRadius = size * 0.02
    shadow.shadowOffset = NSSize(width: 0, height: -size * 0.01)
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.current?.restoreGraphicsState()

    let gradient = NSGradient(colors: [
        NSColor(srgbRed: 0.55, green: 0.42, blue: 0.99, alpha: 1),
        NSColor(srgbRed: 0.36, green: 0.27, blue: 0.84, alpha: 1),
        NSColor(srgbRed: 0.18, green: 0.14, blue: 0.52, alpha: 1),
    ])!
    gradient.draw(in: shape, angle: -60)

    // Soft highlight across the top half.
    NSGraphicsContext.current?.saveGraphicsState()
    shape.addClip()
    let glow = NSGradient(colors: [NSColor.white.withAlphaComponent(0.16), NSColor.white.withAlphaComponent(0)])!
    glow.draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
    NSGraphicsContext.current?.restoreGraphicsState()

    let barWidth = tile.width * 0.082
    let gap = tile.width * 0.066
    let maxHeight = tile.height * 0.5
    let total = CGFloat(bars.count) * barWidth + CGFloat(bars.count - 1) * gap
    var x = tile.midX - total / 2
    NSColor.white.setFill()
    for height in bars {
        let barHeight = maxHeight * height
        let rect = NSRect(x: x, y: tile.midY - barHeight / 2, width: barWidth, height: barHeight)
        NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
        x += barWidth + gap
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    print("usage: swift scripts/make_icon.swift <Assets.xcassets>")
    exit(1)
}
let catalog = URL(fileURLWithPath: arguments[1])
let iconSet = catalog.appendingPathComponent("AppIcon.appiconset")
let accent = catalog.appendingPathComponent("AccentColor.colorset")
let fm = FileManager.default
try fm.createDirectory(at: iconSet, withIntermediateDirectories: true)
try fm.createDirectory(at: accent, withIntermediateDirectories: true)

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try drawIcon(pixels: points * scale).write(to: iconSet.appendingPathComponent(name))
        images.append([
            "idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name,
        ])
    }
}

func writeJSON(_ object: Any, to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: url)
}

let info: [String: Any] = ["author": "xcode", "version": 1]
try writeJSON(["images": images, "info": info], to: iconSet.appendingPathComponent("Contents.json"))
try writeJSON(["info": info], to: catalog.appendingPathComponent("Contents.json"))
try writeJSON(
    [
        "colors": [
            [
                "idiom": "universal",
                "color": [
                    "color-space": "srgb",
                    "components": ["red": "0.490", "green": "0.370", "blue": "0.960", "alpha": "1.000"],
                ],
            ]
        ],
        "info": info,
    ], to: accent.appendingPathComponent("Contents.json"))

print("Wrote \(images.count) icon sizes to \(iconSet.path)")
