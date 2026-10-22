// Renders the installer window artwork: the VidGrab icon and name in the bottom-left corner,
// under the installer's step list, on a transparent background that suits light and dark mode.
// Usage: swift scripts/make-installer-art.swift <output.png>

import AppKit

guard let output = CommandLine.arguments.dropFirst().first else {
    FileHandle.standardError.write(Data("usage: make-installer-art.swift <output.png>\n".utf8))
    exit(2)
}

// Drawn at 2x; the installer scales it to the window (620 x 418 points).
let scale: CGFloat = 2
let width = 620 * scale
let height = 418 * scale

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: Int(height), bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { exit(1) }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let indigo = NSColor(srgbRed: 0.36, green: 0.32, blue: 0.93, alpha: 1)

// Soft brand glow in the corner.
let glow = NSGradient(colors: [indigo.withAlphaComponent(0.28), indigo.withAlphaComponent(0)])
glow?.draw(fromCenter: NSPoint(x: 70 * scale, y: 60 * scale), radius: 0,
           toCenter: NSPoint(x: 70 * scale, y: 60 * scale), radius: 190 * scale, options: [])

// App icon: rounded indigo square with a white download arrow (same artwork as the app icon).
let size = 72 * scale
let origin = NSPoint(x: 28 * scale, y: 40 * scale)
let tile = NSRect(origin: origin, size: NSSize(width: size, height: size))
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
shadow.shadowOffset = NSSize(width: 0, height: -3 * scale)
shadow.shadowBlurRadius = 10 * scale
shadow.set()
let rounded = NSBezierPath(roundedRect: tile, xRadius: size * 0.22, yRadius: size * 0.22)
NSGradient(
    starting: NSColor(srgbRed: 0.42, green: 0.40, blue: 0.96, alpha: 1),
    ending: NSColor(srgbRed: 0.27, green: 0.22, blue: 0.80, alpha: 1)
)?.draw(in: rounded, angle: -90)
NSGraphicsContext.restoreGraphicsState()

let arrow = NSBezierPath()
arrow.lineWidth = size * 0.1
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: origin.x + size * x, y: origin.y + size * y) }
arrow.move(to: point(0.5, 0.76)); arrow.line(to: point(0.5, 0.36))
arrow.move(to: point(0.32, 0.52)); arrow.line(to: point(0.5, 0.34)); arrow.line(to: point(0.68, 0.52))
arrow.move(to: point(0.28, 0.22)); arrow.line(to: point(0.72, 0.22))
NSColor.white.setStroke()
arrow.stroke()

// Wordmark under the icon, in the brand colour so it reads on light and dark backgrounds.
let title = NSAttributedString(string: "VidGrab", attributes: [
    .font: NSFont.systemFont(ofSize: 20 * scale, weight: .bold),
    .foregroundColor: indigo,
])
title.draw(at: NSPoint(x: origin.x, y: origin.y - 30 * scale))

NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(filePath: output))
