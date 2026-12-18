import AppKit
import Foundation

guard CommandLine.arguments.count > 1 else {
    fputs("Usage: generate-icon.swift <resources-dir>\n", stderr)
    exit(1)
}

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let iconsetDir = outDir.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let inset = CGFloat(size) * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let radius = cardRect.width * 0.225
    let path = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)

    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.14, green: 0.17, blue: 0.24, alpha: 1.0),
        NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.14, alpha: 1.0),
    ])!
    grad.draw(in: path, angle: -90)

    NSColor(calibratedRed: 0.24, green: 0.56, blue: 1.0, alpha: 0.35).setStroke()
    path.lineWidth = max(1.0, CGFloat(size) * 0.015)
    path.stroke()

    if let symbol = NSImage(systemSymbolName: "earbuds", accessibilityDescription: nil) {
        let cfg = NSImage.SymbolConfiguration(pointSize: CGFloat(size) * 0.44, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: NSColor(calibratedRed: 0.67, green: 0.78, blue: 1.0, alpha: 1.0)))
        let configured = symbol.withSymbolConfiguration(cfg) ?? symbol
        let symSize = configured.size
        let drawRect = NSRect(
            x: (CGFloat(size) - symSize.width) / 2,
            y: (CGFloat(size) - symSize.height) / 2,
            width: symSize.width,
            height: symSize.height
        )
        configured.draw(in: drawRect)
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, px) in specs {
    try renderIcon(size: px).write(to: iconsetDir.appendingPathComponent(filename))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", outDir.appendingPathComponent("AppIcon.icns").path]
try proc.run()
proc.waitUntilExit()
try? FileManager.default.removeItem(at: iconsetDir)
if proc.terminationStatus != 0 {
    exit(proc.terminationStatus)
}
