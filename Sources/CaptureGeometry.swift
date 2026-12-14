import AppKit

// AppKit uses a bottom-left origin. ScreenCaptureKit and CGImage use top-left.
func topDown(_ rect: CGRect, height: CGFloat) -> CGRect {
    CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
}

func extract(_ image: CGImage, rect: CGRect, size: CGSize, radius: CGFloat = 0, outline: [CGPoint] = []) -> CGImage? {
    extractCrop(image, rect: rect, size: size, radius: radius, outline: outline)?.image
}

// The only state kept by “repeat last”. Never retain a desktop image or
// an annotation document after the capture session ends.
struct CaptureRegion {
    let frame: CGRect
    let radius: CGFloat
    let outline: [CGPoint]

    init(_ frame: CGRect, radius: CGFloat = 0, outline: [CGPoint] = []) {
        self.frame = frame
        self.radius = radius
        self.outline = outline
    }

    func crop(_ image: CGImage, in screen: CGRect) -> CaptureCrop? {
        guard screen.contains(frame) else { return nil }
        let local = frame.offsetBy(dx: -screen.minX, dy: -screen.minY)
        return extractCrop(image, rect: local, size: screen.size, radius: radius, outline: outline)
    }
}

// Retain the exact pixel-space clipping path without retaining the screen snapshot.
struct CaptureCrop {
    let image: CGImage
    let mask: CGPath?
    @MainActor var document: Markup? { mask.map { Markup(image, mask: $0) } }
}

func extractCrop(_ image: CGImage, rect: CGRect, size: CGSize, radius: CGFloat, outline: [CGPoint]) -> CaptureCrop? {
    let raw = topDown(rect, height: size.height).applying(
        CGAffineTransform(
            scaleX: CGFloat(image.width) / size.width, y: CGFloat(image.height) / size.height
        ))
    // Avoid integral rounding an exact pixel boundary up by a whole pixel.
    let pixels = raw.insetBy(dx: 0.00001, dy: 0.00001).integral
    // CGImage.cropping can retain the entire screen. Render into independent storage.
    guard let crop = image.cropping(to: pixels),
        let context = CGContext(
            data: nil, width: crop.width, height: crop.height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: (radius > 0 || !outline.isEmpty ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)
    else { return nil }
    let box = CGRect(x: 0, y: 0, width: crop.width, height: crop.height)
    var mask: CGPath?
    if radius > 0 || !outline.isEmpty {
        let r = min(radius * CGFloat(image.width) / size.width, min(box.width, box.height) / 2)
        context.clear(box)
        let path = ElementBox(rect: box, radius: r, outline: outline).path(in: box)
        mask = path
        context.addPath(path)
        context.clip()
    }
    context.draw(crop, in: box)
    return context.makeImage().map { CaptureCrop(image: $0, mask: mask) }
}

@MainActor func handleCursor(_ handle: (Int, Int), dragging: Bool) -> NSCursor {
    // Selection coordinates increase upwards. A positive y grip is the top.
    let position: NSCursor.FrameResizePosition
    switch handle {
    case (-1,  1): position = .topLeft
    case ( 0,  1): position = .top
    case ( 1,  1): position = .topRight
    case (-1,  0): position = .left
    case ( 1,  0): position = .right
    case (-1, -1): position = .bottomLeft
    case ( 0, -1): position = .bottom
    case ( 1, -1): position = .bottomRight
    default: return dragging ? .closedHand : .openHand
    }
    return .frameResize(position: position, directions: .all)
}
