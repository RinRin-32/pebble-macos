// Draws the app icon: swift scripts/icon.swift <folder.iconset>
import AppKit

let folder = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func color(_ hex: Int) -> NSColor {
    NSColor(
        srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255,
        alpha: 1)
}

// pebble's rock, pixel for pixel the one beside its name in the web UI.
let rock = [
    ".....KKKKKK.....", "...KKABBAACCKK..", "..KABBAAACCCCDK.", ".KABAAAACCCCCDDK",
    ".KAAAACCCCCCCDDK", ".KAAACCCCCCCDDDK", ".KACCCCCCCCDDDDK", "..KCCCCCCCDDDDDK",
    "..KKDCCCDDDDDDK.", "....KKKKKKKKKK..", "..EEEEEEEEEEEEEE",
]
let colors: [Character: NSColor] = [
    "K": color(0x2B2B33), "A": color(0xB9BCC4), "B": color(0xEEF0F2), "C": color(0x8D919B),
    "D": color(0x5F636E), "E": NSColor(white: 0, alpha: 0.2),
]

func bitmap(_ size: Int, _ paint: () -> Void) -> NSBitmapImageRep {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    paint()
    return bitmap
}

// Drawn once and scaled down, so the small sizes show no seams between pixels.
let full = bitmap(1024) {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: color(0xBACEA0), ending: color(0x7A9868))!.draw(in: tile, angle: -90)
    for (row, line) in rock.enumerated() {
        for (column, key) in line.enumerated() {
            guard let fill = colors[key] else { continue }
            fill.setFill()
            NSRect(x: 138 + column * 44, y: 699 - row * 44, width: 44, height: 44).fill(using: .sourceOver)
        }
    }
}

func draw(_ size: Int) throws -> Data {
    let scaled = bitmap(size) {
        NSGraphicsContext.current!.imageInterpolation = .high
        full.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    }
    return scaled.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    try draw(points).write(to: folder.appending(path: "icon_\(points)x\(points).png"))
    try draw(points * 2).write(to: folder.appending(path: "icon_\(points)x\(points)@2x.png"))
}
