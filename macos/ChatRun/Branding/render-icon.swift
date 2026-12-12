import AppKit

// Deterministic original icon artwork; render directly at each iconset size.
guard CommandLine.arguments.count == 3 else {
    fatalError("Usage: swift render-icon.swift <iconset path> <dev|stable>")
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let dev = CommandLine.arguments[2] == "dev"

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func artwork() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840),
                            xRadius: 194, yRadius: 194)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
    shadow.shadowOffset = NSSize(width: 0, height: -18)
    shadow.shadowBlurRadius = 34
    shadow.set()
    color(0x192432).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0x354A65), ending: color(0x121A27))?.draw(in: tile, angle: -70)
    color(0x637B93).withAlphaComponent(0.55).setStroke()
    tile.lineWidth = 3
    tile.stroke()

    // Chat bubble with a single terminal prompt, without fine decoration.
    let bubble = NSBezierPath()
    bubble.move(to: NSPoint(x: 300, y: 744))
    bubble.line(to: NSPoint(x: 724, y: 744))
    bubble.curve(to: NSPoint(x: 812, y: 656), controlPoint1: NSPoint(x: 773, y: 744), controlPoint2: NSPoint(x: 812, y: 705))
    bubble.line(to: NSPoint(x: 812, y: 404))
    bubble.curve(to: NSPoint(x: 724, y: 316), controlPoint1: NSPoint(x: 812, y: 355), controlPoint2: NSPoint(x: 773, y: 316))
    bubble.line(to: NSPoint(x: 477, y: 316))
    bubble.line(to: NSPoint(x: 342, y: 223))
    bubble.line(to: NSPoint(x: 342, y: 316))
    bubble.line(to: NSPoint(x: 300, y: 316))
    bubble.curve(to: NSPoint(x: 212, y: 404), controlPoint1: NSPoint(x: 251, y: 316), controlPoint2: NSPoint(x: 212, y: 355))
    bubble.line(to: NSPoint(x: 212, y: 656))
    bubble.curve(to: NSPoint(x: 300, y: 744), controlPoint1: NSPoint(x: 212, y: 705), controlPoint2: NSPoint(x: 251, y: 744))
    bubble.close()
    NSGradient(starting: color(0x172331), ending: color(0x0C1420))?.draw(in: bubble, angle: -90)
    color(0x8BE1D5).withAlphaComponent(0.8).setStroke()
    bubble.lineWidth = 13
    bubble.lineJoinStyle = .round
    bubble.stroke()

    let prompt = NSBezierPath()
    prompt.move(to: NSPoint(x: 348, y: 618))
    prompt.line(to: NSPoint(x: 474, y: 530))
    prompt.line(to: NSPoint(x: 348, y: 442))
    prompt.move(to: NSPoint(x: 535, y: 442))
    prompt.line(to: NSPoint(x: 672, y: 442))
    prompt.lineWidth = 42
    prompt.lineCapStyle = .round
    prompt.lineJoinStyle = .round
    color(0xA9F4DD).setStroke()
    prompt.stroke()

    if dev {
        let badge = NSBezierPath(roundedRect: NSRect(x: 564, y: 136, width: 273, height: 116),
                                 xRadius: 45, yRadius: 45)
        color(0xF0BD71).setFill()
        badge.fill()
        let label = "DEV" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 66, weight: .heavy),
            .foregroundColor: color(0x24201B)
        ]
        let size = label.size(withAttributes: attrs)
        label.draw(at: NSPoint(x: 700.5 - size.width / 2, y: 194 - size.height / 2), withAttributes: attrs)
    }
}

func render(_ pixels: Int, name: String) throws {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Cannot create icon canvas")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSColor.clear.setFill()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: pixels, height: pixels)).fill()
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(pixels) / 1024)
    transform.concat()
    artwork()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Cannot encode icon")
    }
    try png.write(to: directory.appendingPathComponent(name))
}

for size in [16, 32, 128, 256, 512] {
    try render(size, name: "icon_\(size)x\(size).png")
    try render(size * 2, name: "icon_\(size)x\(size)@2x.png")
}
