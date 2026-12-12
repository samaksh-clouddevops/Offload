import AppKit

// Draw the original stacked-volume mark at each native iconset resolution.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("Unable to render icon") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        let background = NSBezierPath(roundedRect: NSRect(x: 82, y: 82, width: 860, height: 860), xRadius: 196, yRadius: 196)
        NSGradient(starting: NSColor(srgbRed: 0.04, green: 0.18, blue: 0.42, alpha: 1),
                   ending: NSColor(srgbRed: 0.06, green: 0.75, blue: 0.73, alpha: 1))?.draw(in: background, angle: 70)
        for level in 0..<3 {
            let y = CGFloat(310 + level * 170)
            let layer = NSBezierPath()
            layer.move(to: NSPoint(x: 215, y: y))
            layer.line(to: NSPoint(x: 512, y: y - 132))
            layer.line(to: NSPoint(x: 809, y: y))
            layer.line(to: NSPoint(x: 512, y: y + 132))
            layer.close(); layer.lineWidth = 46; layer.lineJoinStyle = .round
            NSColor(srgbRed: 0.12, green: 0.42, blue: 0.62, alpha: 1).setFill(); layer.fill()
            NSColor.white.withAlphaComponent(0.5 + CGFloat(level) * 0.25).setStroke(); layer.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        let path = output.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("Unable to encode icon") }
        try png.write(to: path)
    }
}