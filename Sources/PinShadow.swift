import AppKit

/// One noninteractive child follows the pin through native WindowServer drags.
/// The image itself never receives a stroke, tint or shadow layer.
@MainActor
final class PinShadow: NSPanel {
    static let margin: CGFloat = 28
    private static let neutral = ring(tint:nil)
    private static var accent: (color: CGColor, image: CGImage)?
    private let surface = CALayer()
    private(set) var tint: CGColor?
    private var imageRect: CGRect?
    private weak var source: PinView?

    // Nine-slice textures are shared across rectangular pins. Keep the center
    // empty so translucent pins don't show the shadow through their image.
    private static func ring(tint: CGColor?) -> CGImage {
        let m = Int(margin)*2
        let side = m*4+4
        let g = rgbaContext(side,side)!
        let inner = CGRect(x:m,y:m,width:side-2*m,height:side-2*m)
        func coverage(_ v: Double, inset: Double) -> Double {
            0.5 * erfc((max(Double(m)-v, v-Double(side-m)) + inset) / 25)
        }
        let bytes = g.data!.assumingMemoryBound(to:UInt8.self)
        let focused = tint != nil
        let horizontal = (0..<side).map { coverage(Double($0)+0.5, inset:focused ? 1 : 6) }
        for y in 0..<side {
            let vertical = coverage(Double(y)-(focused ? 3.5 : 10.5), inset:1)
            for x in 0..<side where !inner.contains(CGPoint(x:x,y:y)) {
                let alpha = (focused ? 0.46 : 0.24) * horizontal[x] * vertical
                bytes[y*g.bytesPerRow+4*x+3] = UInt8((alpha*255).rounded())
            }
        }
        if let tint {
            g.setBlendMode(.sourceIn)
            g.setFillColor(tint)
            g.fill(CGRect(x:0,y:0,width:side,height:side))
        }
        return g.makeImage()!
    }

    private static func texture(_ tint: CGColor?) -> CGImage {
        guard let tint else { return neutral }
        if let accent, accent.color == tint { return accent.image }
        let image = ring(tint:tint)
        accent = (tint,image)
        return image
    }

    // For small or transparent pins the visible alpha already describes the
    // silhouette, including clipped curves and pasted images. Bound the work
    // by the viewport, independent of the source document's pixel count.
    private func silhouette(_ image: CGImage, in rect: CGRect) -> CGImage? {
        let size = frame.size
        let scale = min(1,768/max(size.width,size.height))
        let w = Int(ceil(size.width*scale)), h = Int(ceil(size.height*scale))
        guard let mask = rgbaContext(w,h), let g = rgbaContext(w,h) else { return nil }
        mask.scaleBy(x:CGFloat(w)/size.width,y:CGFloat(h)/size.height)
        mask.clip(to:CGRect(origin:.zero,size:size).insetBy(dx:Self.margin,dy:Self.margin))
        mask.draw(image,in:rect.offsetBy(dx:Self.margin,dy:Self.margin))
        guard let shape = mask.makeImage() else { return nil }
        let area = CGRect(x:0,y:0,width:w,height:h)
        let color = tint?.copy(alpha:0.46) ?? CGColor(gray:0,alpha:0.23)
        // Displace the caster outside the canvas, then punch out its interior.
        g.setShadow(offset:CGSize(width:area.width,height:(tint == nil ? -5 : -2)*scale),
                    blur:18*scale,color:color)
        g.draw(shape,in:area.offsetBy(dx:-area.width,dy:0))
        g.setShadow(offset:.zero,blur:0,color:nil)
        g.setBlendMode(.destinationOut)
        g.draw(shape,in:area)
        return g.makeImage()
    }

    init(_ owner: Pin) {
        let r = owner.frame.insetBy(dx:-Self.margin,dy:-Self.margin)
        super.init(contentRect:r, styleMask:[.borderless,.nonactivatingPanel], backing:.buffered,defer:false)
        isReleasedWhenClosed = false
        hasShadow = false
        isOpaque = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isMovable = false
        animationBehavior = .none
        backgroundColor = .clear
        collectionBehavior = owner.collectionBehavior
        let host = NSView(frame:CGRect(origin:.zero,size:r.size))
        surface.actions = ["bounds":NSNull(),"position":NSNull(),"contents":NSNull()]
        host.layer = surface
        host.wantsLayer = true
        contentView = host
        alphaValue = owner.alphaValue
        level = owner.level
        refreshStrength()
        update(owner)
        owner.addChildWindow(self,ordered:.below)
    }

    func refreshStrength() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.opacity = UserDefaults.standard.bool(forKey: "lightShadow") ? 0.5 : 1
        CATransaction.commit()
    }

    func update(_ owner: Pin) {
        let r = owner.frame.insetBy(dx:-Self.margin,dy:-Self.margin)
        let resized = r.size != frame.size
        if r != frame { setFrame(r,display:false) }
        let next = owner.isKeyWindow && !owner.ignoresMouseEvents ? AppColor.accent.color.cgColor : nil
        let changed = tint != next || surface.contents == nil
        tint = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if owner.hasOpaqueImage && min(owner.frame.width,owner.frame.height) >= Self.margin*2+2 {
            guard changed || imageRect != nil else { return }
            imageRect = nil
            source = nil
            let texture = Self.texture(tint)
            let inset = Self.margin*4/CGFloat(texture.width)
            surface.contentsScale = 2
            surface.contentsCenter = CGRect(x:inset,y:inset,width:1-2*inset,height:1-2*inset)
            surface.contents = texture
        } else {
            let view = owner.displayedDocument
            let rect = view.convert(view.bounds, to: nil)
            guard changed || resized || imageRect != rect || source !== owner.picture else { return }
            imageRect = rect
            source = owner.picture
            surface.contentsScale = 1
            surface.contentsCenter = CGRect(x:0,y:0,width:1,height:1)
            surface.contents = silhouette(owner.bitmap,in:rect)
        }
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
