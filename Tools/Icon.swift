import AppKit

// Source geometry in a 1024-point square. Build each representation independently.
@MainActor
func render(_ n: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
    let g = NSGraphicsContext.current!.cgContext
    g.scaleBy(x: CGFloat(n)/1024, y: CGFloat(n)/1024)
    func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16)/255, green: CGFloat((hex >> 8)&255)/255,
                blue: CGFloat(hex & 255)/255, alpha: alpha)
    }
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                            xRadius: 190, yRadius: 190)
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -12), blur: 22, color: rgb(0x101120, 0.24).cgColor)
    rgb(0x1B1C29).setFill()
    tile.fill()
    g.restoreGState()

    // Leave the top-right corner open for the pin. Align the small frame to pixels.
    let small = n <= 32
    let edge: CGFloat = small ? 320 : 304
    let end: CGFloat = small ? 480 : 504
    let frame = CGMutablePath()
    frame.move(to: CGPoint(x: end, y: 1024 - edge))
    for corner in [CGPoint(x: edge, y: 1024 - edge), CGPoint(x: edge, y: edge),
                   CGPoint(x: 1024 - edge, y: edge)] {
        let next = CGPoint(x: 1024 - corner.y, y: corner.x)
        frame.addArc(tangent1End: corner, tangent2End: next, radius: 86)
    }
    frame.addLine(to: CGPoint(x: 1024 - edge, y: end))
    g.setLineWidth(small ? 128 : 96)
    g.setLineCap(.round)
    g.setStrokeColor(rgb(0xFAF9F5).cgColor)
    g.addPath(frame)
    g.strokePath()

    g.setFillColor(rgb(0xFF673D).cgColor)
    g.fillEllipse(in: CGRect(x: 592, y: 592, width: 208, height: 208))
    return bitmap.representation(using:.png,properties:[:])!
}

for size in [16,32,128,256,512] {
    for factor in 1...2 {
        let name = "icon_\(size)x\(size)" + (factor == 2 ? "@2x" : "") + ".png"
        try render(size*factor).write(to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name))
    }
}
