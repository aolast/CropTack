import AppKit

// Helpers draw above the frozen background. Snapshot pixels alone are exported.
@MainActor
final class SelectionAids {
    private let contrast = CAShapeLayer()
    private let cross = CAShapeLayer()
    private let grips = CAShapeLayer()
    private let glass = CALayer()
    private let sample = CALayer()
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
        cross.strokeColor = NSColor.white.withAlphaComponent(0.76).cgColor
        cross.lineWidth = 1/scale
        cross.lineDashPattern = [5,3]
        // Alternate dark and light dashes without a display-sized shadow pass.
        contrast.frame = bounds
        contrast.lineWidth = 1/scale
        contrast.strokeColor = NSColor.black.withAlphaComponent(0.6).cgColor
        contrast.fillColor = nil
        cross.fillColor = nil
        grips.frame = bounds
        grips.fillColor = NSColor.white.cgColor
        refreshAccent()
        grips.lineWidth = 1.5
        glass.bounds = CGRect(x:0,y:0,width:144,height:168)
        glass.backgroundColor = NSColor(white:0.075, alpha:0.94).cgColor
        glass.cornerRadius = 18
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
        sample.cornerRadius = 14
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
        cursor.frame = sample.bounds
        cursor.contentsScale = scale
        cursor.fillColor = nil
        cursor.strokeColor = NSColor.systemOrange.cgColor
        cursor.lineWidth = 2
        sample.addSublayer(cursor)
        label.frame = CGRect(x:2,y:5,width:140,height:17)
        label.contentsScale = scale
        label.font = NSFont.monospacedSystemFont(ofSize:12, weight:.medium)
        label.fontSize = 12
        label.foregroundColor = NSColor.white.cgColor
        label.alignmentMode = .center
        glass.addSublayer(label)
        glass.isHidden = true
    }

    func refreshAccent() { grips.strokeColor = AppColor.accent.color.cgColor }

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
            cursor.path = CGPath(rect:CGRect(x:(x-left)*8,y:(16-y+top)*8,width:8,height:8), transform:nil)
            label.string = L10n.pixelCoordinates(String(x),String(y))
            last = origin
        }
        let ox = p.x+172 < bounds.maxX ? p.x+20 : p.x-164
        let oy = p.y > 194 ? p.y-188 : p.y+20
        glass.frame.origin = CGPoint(x:max(5,min(bounds.maxX-149,ox)),y:max(5,min(bounds.maxY-173,oy)))
        glass.isHidden = false
    }
}
