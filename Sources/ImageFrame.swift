import AppKit

// Frame geometry is expressed in export pixels. The image origin and all
// annotation coordinates stay fixed when a frame is changed or undone.
enum ImageFrame: Int, CaseIterable {
    case none, light, dark, mist, paper
    var title: String {
        [L10n.frameNone, L10n.frameLight, L10n.frameDark, L10n.frameMist, L10n.framePaper][rawValue]
    }
    // Use one neutral sample for every frame. Never expose the unredacted source in a menu.
    @MainActor var preview: NSImage {
        NSImage(size: CGSize(width: 54, height: 36), flipped: false) { rect in
            guard let g = NSGraphicsContext.current?.cgContext else { return false }
            let crop = CGRect(x: 0, y: 0, width: 324, height: 186)
            let bounds = geometry(crop).bounds
            let scale = min(rect.width / bounds.width, rect.height / bounds.height)
            g.saveGState()
            defer { g.restoreGState() }
            g.translateBy(x: rect.midX, y: rect.midY)
            g.scaleBy(x: scale, y: scale)
            g.translateBy(x: -bounds.midX, y: -bounds.midY)
            draw(g, crop: crop)
            g.setFillColor(CGColor(red: 0.42, green: 0.74, blue: 0.94, alpha: 1))
            g.fill(crop)
            g.setFillColor(CGColor(red: 1, green: 0.91, blue: 0.68, alpha: 1))
            g.fillEllipse(in: CGRect(x: 222, y: 105, width: 50, height: 50))
            g.setFillColor(CGColor(red: 0.12, green: 0.38, blue: 0.53, alpha: 1))
            g.addLines(between: [.zero, CGPoint(x: 109, y: 127), CGPoint(x: 190, y: 45),
                                 CGPoint(x: 258, y: 87), CGPoint(x: crop.width, y: 0)])
            g.fillPath()
            return true
        }
    }

    struct Geometry {
        let bounds, window: CGRect
        let radius, title: CGFloat
    }
    func geometry(_ r: CGRect) -> Geometry {
        let unit = min(2, max(0.45, (r.width / 720)))
        let inset = self == .none ? 0 : (unit * (self == .paper ? 24 : 40)).rounded()
        let title = self == .light || self == .dark ? (unit * 36).rounded() : 0
        let window = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height + title)
        let radius = self == .paper ? 0 : min(13 * unit, min(r.width, r.height)/4)
        return Geometry(bounds: window.insetBy(dx: -inset, dy: -inset), window: window, radius: radius, title: title)
    }

    // Leaves the context clipped to the screenshot. No hidden original pixels
    // outside a crop can enter the frame, including when filters are in use.
    func draw(_ g: CGContext, crop: CGRect) {
        guard self != .none else { g.clip(to: crop); return }
        let m = geometry(crop)
        let r = m.bounds
        // A gradient extends perpendicular to its axis. The editor's clip view
        // can be larger than the export canvas, unlike the bitmap renderer.
        g.clip(to: r)
        let dark = self == .dark
        func color(_ hex: Int) -> CGColor {
            CGColor(red: CGFloat(hex >> 16)/255, green: CGFloat(hex >> 8 & 255)/255,
                    blue: CGFloat(hex & 255)/255, alpha: 1)
        }
        if self == .paper {
            g.setFillColor(color(0xffffff))
            g.fill(r)
        } else {
            let palette = dark ? [0x1e2438,0x454363,0x20263d] :
                self == .mist ? [0x91c5ff,0xc7c3ff,0x8ee3dc] : [0xc7dbf5,0xe8e7f8,0xbdd5ed]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: palette.map(color) as CFArray, locations: [0,0.55,1]) {
                g.drawLinearGradient(gradient, start: CGPoint(x:r.minX,y:r.maxY),
                                     end: CGPoint(x:r.maxX,y:r.minY), options: [])
            }
        }
        let path = CGPath(roundedRect: m.window, cornerWidth: m.radius, cornerHeight: m.radius, transform: nil)
        g.saveGState()
        if self != .paper {
            g.setShadow(offset: CGSize(width: 0, height: -m.radius * 0.55), blur: m.radius * 1.55,
                        color: CGColor(gray: 0, alpha: dark ? 0.42 : 0.24))
        }
        g.setFillColor(color(dark ? 0x292a30 : 0xf7f8fb))
        g.addPath(path)
        g.fillPath()
        g.restoreGState()
        g.addPath(path)
        g.clip()
        if m.title > 0 {
            let d = min(m.title / 3, crop.width / 8)
            for (i, hex) in [0xff5f57, 0xfebc2e, 0x28c840].enumerated() {
                g.setFillColor(color(hex))
                g.fillEllipse(in: CGRect(x: crop.minX + (1.15 + CGFloat(i)*1.64)*d,
                                         y: crop.maxY + (m.title-d)/2, width: d, height: d))
            }
            g.setFillColor(CGColor(gray: dark ? 1 : 0, alpha: 0.12))
            g.fill(CGRect(x: crop.minX, y: crop.maxY, width: crop.width, height: 1))
        }
        g.clip(to: crop)
    }
}
