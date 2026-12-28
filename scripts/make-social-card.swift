// Composes social preview images from a real Mac Pulse window capture.
//   swift scripts/make-social-card.swift docs/images/mac-pulse-overview.png build/social
// Writes 1280x640 (GitHub social preview) and 1200x630 (link previews). The capture is only scaled and cropped.
import AppKit

guard CommandLine.arguments.count == 3, let shot = NSImage(contentsOfFile: CommandLine.arguments[1]),
      let icon = NSImage(contentsOfFile: "MacPulse/Assets.xcassets/AppIcon.appiconset/icon_512x512.png") else {
    print("Usage: swift scripts/make-social-card.swift <capture.png> <output folder> (run from the project folder)")
    exit(1)
}
let output = CommandLine.arguments[2]
try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)

func text(_ string: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, in rect: NSRect) {
    (string as NSString).draw(with: rect, options: [.usesLineFragmentOrigin], attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
}

for (width, height) in [(1280, 640), (1200, 630)] {
    let w = CGFloat(width), h = CGFloat(height)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    NSColor(srgbRed: 0.05, green: 0.09, blue: 0.10, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: w, height: h).fill()
    icon.draw(in: NSRect(x: 64, y: h - 176, width: 104, height: 104))
    text("Mac Pulse", size: 60, weight: .bold, color: .white, in: NSRect(x: 64, y: h - 275, width: 440, height: 80))
    text("CPU, memory and storage, explained in plain language.", size: 30, weight: .medium,
         color: NSColor(white: 0.85, alpha: 1), in: NSRect(x: 64, y: h - 420, width: 400, height: 125))
    text("Free and open source for macOS", size: 22, weight: .regular,
         color: NSColor(srgbRed: 0.2, green: 0.85, blue: 0.75, alpha: 1), in: NSRect(x: 64, y: 64, width: 420, height: 32))
    let shotWidth = w - 520
    let shotHeight = shotWidth * shot.size.height / shot.size.width
    let frame = NSRect(x: 500, y: (h - shotHeight) / 2, width: shotWidth, height: shotHeight)
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: frame, xRadius: 12, yRadius: 12).addClip()
    shot.draw(in: frame)
    NSGraphicsContext.restoreGraphicsState()
    let path = "\(output)/mac-pulse-social-\(width)x\(height).png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    print(path)
}
