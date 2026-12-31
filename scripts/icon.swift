// Draws the app icon: swift scripts/icon.swift <folder.iconset>
import AppKit

let folder = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func color(_ hex: Int) -> NSColor {
    NSColor(
        srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255,
        alpha: 1)
}

func draw(_ size: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: color(0x2F4A52), ending: color(0x1B2C33))!.draw(in: tile, angle: -90)
    // Three stones, the largest at the bottom.
    let stones: [(NSRect, Int, Int)] = [
        (NSRect(x: 252, y: 250, width: 520, height: 220), 0xC9D3CF, 0x93A39E),
        (NSRect(x: 322, y: 448, width: 370, height: 170), 0xE9B48A, 0xC98658),
        (NSRect(x: 402, y: 600, width: 220, height: 120), 0xF4EFE6, 0xCFC6B6),
    ]
    for (rect, top, bottom) in stones {
        NSGradient(starting: color(top), ending: color(bottom))!.draw(in: NSBezierPath(ovalIn: rect), angle: -90)
    }
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    try draw(points).write(to: folder.appending(path: "icon_\(points)x\(points).png"))
    try draw(points * 2).write(to: folder.appending(path: "icon_\(points)x\(points)@2x.png"))
}
