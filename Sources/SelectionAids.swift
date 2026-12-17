import AppKit

// Helpers draw above the frozen background. Snapshot pixels alone are exported.
@MainActor
final class SelectionAids {
    private typealias Guide = DesignTokens.CaptureGuide
    private let contrast = CAShapeLayer()
    private let cross = CAShapeLayer()
    private let grips = CAShapeLayer()
    private let glass = CALayer()
    private let sample = CALayer()
    private let cursorContrast = CAShapeLayer()
    private let cursor = CAShapeLayer()
    private let label = CATextLayer()
    private let scale: CGFloat
    private let bounds: CGRect
    private let image: CGImage
    private var last: CGPoint?
    var enabled = !UserDefaults.standard.bool(forKey: "disableGuides")

    @MainActor init(image: CGImage, bounds: CGRect, host: CALayer) {
        self.image = image
        self.bounds = bounds
        scale = CGFloat(image.width)/bounds.width
        for layer in [contrast, cross, grips, glass] {
            host.addSublayer(layer)
            layer.contentsScale = scale
        }
        cross.frame = bounds
        cross.lineWidth = Guide.width
        cross.lineDashPattern = [5,3]
        // Keep a contrasting stroke in the gaps without a display-sized shadow pass.
        contrast.frame = bounds
        contrast.lineWidth = Guide.width
        contrast.fillColor = nil
        cross.fillColor = nil
        grips.frame = bounds
        grips.fillColor = NSColor.white.cgColor
        refreshAccent()
        grips.lineWidth = 1.5
        glass.bounds = CGRect(x:0,y:0,width:144,height:168)
        glass.backgroundColor = NSColor(white:0.075, alpha:0.94).cgColor
        glass.cornerRadius = 14
        glass.cornerCurve = .continuous
        glass.borderColor = NSColor.white.withAlphaComponent(0.5).cgColor
        glass.borderWidth = 1
        glass.shadowOpacity = 0.32
        glass.shadowRadius = 10
        glass.shadowOffset = CGSize(width:0,height:-4)
        sample.frame = CGRect(x:4,y:28,width:136,height:136)
        sample.magnificationFilter = .nearest
        sample.minificationFilter = .nearest
        sample.masksToBounds = true
        // Leave the centers of the four corner pixels visible.
        sample.cornerRadius = 10
        sample.cornerCurve = .continuous
        glass.addSublayer(sample)
        let grid = CAShapeLayer()
        grid.frame = sample.bounds
        grid.contentsScale = scale
        grid.strokeColor = NSColor.gray.withAlphaComponent(0.45).cgColor
        grid.lineWidth = 1/scale
        let lines = CGMutablePath()
        for i in 1..<17 {
            lines.move(to: CGPoint(x:i*8,y:0)); lines.addLine(to: CGPoint(x:i*8,y:136))
            lines.move(to: CGPoint(x:0,y:i*8)); lines.addLine(to: CGPoint(x:136,y:i*8))
        }
        grid.path = lines
        sample.addSublayer(grid)
        // Move a single fixed reticle with the sampled pixel. The sample clips
        // its arms when the target moves off center at a screen edge.
        let reach = sample.bounds.width
        let reticle = CGMutablePath()
        reticle.addRect(CGRect(x: -4, y: -4, width: 8, height: 8))
        for end in [-reach, reach] {
            let edge: CGFloat = end < 0 ? -4 : 4
            reticle.move(to: CGPoint(x: edge, y: 0))
            reticle.addLine(to: CGPoint(x: end, y: 0))
            reticle.move(to: CGPoint(x: 0, y: edge))
            reticle.addLine(to: CGPoint(x: 0, y: end))
        }
        for layer in [cursorContrast, cursor] {
            layer.bounds = reticle.boundingBox
            layer.contentsScale = scale
            layer.fillColor = nil
            layer.path = reticle
            sample.addSublayer(layer)
        }
        cursorContrast.lineWidth = Guide.width + 1
        cursor.lineWidth = Guide.width
        label.frame = CGRect(x:2,y:5,width:140,height:17)
        label.contentsScale = scale
        label.font = NSFont.monospacedSystemFont(ofSize:12, weight:.medium)
        label.fontSize = 12
        label.foregroundColor = NSColor.white.cgColor
        label.alignmentMode = .center
        glass.addSublayer(label)
        glass.isHidden = true
    }

    func refreshAccent() {
        let accent = AppColor.accent.color
        grips.strokeColor = accent.cgColor
        cross.strokeColor = accent.withAlphaComponent(Guide.opacity).cgColor
        cursor.strokeColor = cross.strokeColor
        contrast.strokeColor = AppColor.contrastingText(on: accent).withAlphaComponent(0.6).cgColor
        cursorContrast.strokeColor = contrast.strokeColor
    }

    @MainActor func update(_ point: CGPoint?, selection: CGRect, adjusting: Bool, showHandles: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        grips.path = nil
        if showHandles && !selection.isEmpty {
            let dots = CGMutablePath()
            for x in [selection.minX,selection.midX,selection.maxX] {
                for y in [selection.minY,selection.midY,selection.maxY] where x != selection.midX || y != selection.midY {
                    dots.addEllipse(in: CGRect(x:x-3.5,y:y-3.5,width:7,height:7))
                }
            }
            grips.path = dots
        }
        guard enabled, let p = point else {
            cross.path = nil
            contrast.path = nil
            glass.isHidden = true
            return
        }
        let lines = CGMutablePath()
        func rule(_ a: CGPoint, _ b: CGPoint) { lines.move(to:a); lines.addLine(to:b) }
        rule(CGPoint(x:p.x,y:0),CGPoint(x:p.x,y:bounds.maxY))
        rule(CGPoint(x:0,y:p.y),CGPoint(x:bounds.maxX,y:p.y))
        if adjusting && selection.width > 90 && selection.height > 90 {
            for t in [CGFloat(1)/3,CGFloat(2)/3] {
                let x = selection.minX + selection.width*t, y = selection.minY + selection.height*t
                rule(CGPoint(x:x,y:selection.minY),CGPoint(x:x,y:selection.maxY))
                rule(CGPoint(x:selection.minX,y:y),CGPoint(x:selection.maxX,y:y))
            }
        }
        contrast.path = lines
        cross.path = lines
        guard adjusting, image.width >= 17, image.height >= 17, bounds.width >= 190, bounds.height >= 190 else { glass.isHidden = true; return }
        let x = max(0,min(image.width-1,Int(floor(p.x*scale))))
        let y = max(0,min(image.height-1,Int(floor((bounds.height-p.y)*scale))))
        let origin = CGPoint(x:x,y:y)
        if last != origin {
            let left = max(0,min(image.width-17,x-8)), top = max(0,min(image.height-17,y-8))
            sample.contents = image.cropping(to: CGRect(x:left,y:top,width:17,height:17))
            let column = x - left, row = 16 - (y - top)
            cursor.position = CGPoint(x: column * 8 + 4, y: row * 8 + 4)
            cursorContrast.position = cursor.position
            label.string = L10n.pixelCoordinates(String(x),String(y))
            last = origin
        }
        let ox = p.x+172 < bounds.maxX ? p.x+20 : p.x-164
        let oy = p.y > 194 ? p.y-188 : p.y+20
        glass.frame.origin = CGPoint(x:max(5,min(bounds.maxX-149,ox)),y:max(5,min(bounds.maxY-173,oy)))
        glass.isHidden = false
    }
}
