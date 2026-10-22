// Renders the VidGrab icon (indigo rounded square, white download arrow) as PNGs.
// Usage: swift scripts/make-icons.swift <output-dir> [size ...]

import AppKit

let args = CommandLine.arguments.dropFirst()
guard let output = args.first else {
    FileHandle.standardError.write(Data("usage: make-icons.swift <output-dir> [size ...]\n".utf8))
    exit(2)
}
let sizes = args.dropFirst().compactMap { Int($0) }
let outputURL = URL(filePath: output, directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)

func render(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let inset = s * 0.04
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let background = NSBezierPath(roundedRect: rect, xRadius: s * 0.22, yRadius: s * 0.22)
    NSGradient(
        starting: NSColor(srgbRed: 0.42, green: 0.40, blue: 0.96, alpha: 1),
        ending: NSColor(srgbRed: 0.27, green: 0.22, blue: 0.80, alpha: 1)
    )?.draw(in: background, angle: -90)

    let arrow = NSBezierPath()
    arrow.lineWidth = max(1.5, s * 0.1)
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: s * 0.5, y: s * 0.76))
    arrow.line(to: NSPoint(x: s * 0.5, y: s * 0.36))
    arrow.move(to: NSPoint(x: s * 0.32, y: s * 0.52))
    arrow.line(to: NSPoint(x: s * 0.5, y: s * 0.34))
    arrow.line(to: NSPoint(x: s * 0.68, y: s * 0.52))
    arrow.move(to: NSPoint(x: s * 0.28, y: s * 0.22))
    arrow.line(to: NSPoint(x: s * 0.72, y: s * 0.22))
    NSColor.white.setStroke()
    arrow.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for size in sizes.isEmpty ? [16, 32, 48, 128] : sizes {
    guard let data = render(size: size) else { exit(1) }
    try data.write(to: outputURL.appending(path: "icon\(size).png"))
}
