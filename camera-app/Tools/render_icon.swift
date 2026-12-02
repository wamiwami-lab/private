import AppKit

// Renders the CameraApp icon (1024x1024 PNG): a near-black background, a
// simple white camera glyph, and a teal question mark as the only accent.
// Run on the macOS build runner before XcodeGen generates the project:
//   swift Tools/render_icon.swift
// The PNG is a build artifact and is intentionally not committed.

let size = 1024
let out = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Sources/CameraApp/Assets.xcassets/AppIcon.appiconset/icon-1024.png"

guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0),
      let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
    FileHandle.standardError.write("failed to create bitmap context\n".data(using: .utf8)!)
    exit(1)
}
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = ctx

let bounds = NSRect(x: 0, y: 0, width: size, height: size)
let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.20, alpha: 1),
    NSColor(calibratedRed: 0.03, green: 0.04, blue: 0.08, alpha: 1),
])
gradient?.draw(in: bounds, angle: -90)

// Camera body (white outline, rounded).
let bodyRect = NSRect(x: 172, y: 330, width: 680, height: 400)
let body = NSBezierPath(roundedRect: bodyRect, xRadius: 70, yRadius: 70)
NSColor.white.setStroke()
body.lineWidth = 34
body.stroke()

// Top bump (shutter / viewfinder housing).
let bumpRect = NSRect(x: 392, y: 712, width: 240, height: 74)
let bump = NSBezierPath(roundedRect: bumpRect, xRadius: 30, yRadius: 30)
bump.lineWidth = 34
bump.stroke()

// Lens.
let lens = NSBezierPath(ovalIn: NSRect(x: 402, y: 420, width: 220, height: 220))
lens.lineWidth = 30
lens.stroke()
let inner = NSBezierPath(ovalIn: NSRect(x: 472, y: 490, width: 80, height: 80))
NSColor.white.setFill()
inner.fill()

// Question mark accent (teal), upper right.
let qAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 300, weight: .bold),
    .foregroundColor: NSColor(calibratedRed: 0.08, green: 0.72, blue: 0.65, alpha: 1),
]
let q = NSAttributedString(string: "?", attributes: qAttrs)
q.draw(at: NSPoint(x: 742, y: 640))

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write("png encode failed\n".data(using: .utf8)!)
    exit(1)
}
let url = URL(fileURLWithPath: out)
try! FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
try! png.write(to: url)
print("wrote \(out)")
