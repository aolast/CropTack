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
    AppIcon.draw(in: g, size: CGFloat(n), small: n <= 32, dot: AppIcon.originalDot)
    return bitmap.representation(using:.png,properties:[:])!
}

@main
struct IconBuilder {
    static func main() throws {
        for size in [16,32,128,256,512] {
            for factor in 1...2 {
                let name = "icon_\(size)x\(size)" + (factor == 2 ? "@2x" : "") + ".png"
                try render(size*factor).write(to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name))
            }
        }
    }
}
