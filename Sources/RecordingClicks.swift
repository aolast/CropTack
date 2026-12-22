import AppKit

/// Short-lived, non-interactive markers. No move/scroll/key events or click history.
@MainActor
final class RecordingClicks {
    private let bounds: CGRect
    private weak var controls: NSWindow?
    private let panel = KeyPanel(CGRect(x: 0, y: 0, width: 44, height: 44))
    private let ring = CAShapeLayer()
    private let contrast = CAShapeLayer()
    private var monitors = [Any]()
    private var dismiss: Task<Void, Never>?
    private var held = false
    private(set) var active = false

    init(_ bounds: CGRect, excluding controls: NSWindow) {
        self.bounds = bounds
        self.controls = controls
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.contentView?.wantsLayer = true
        for layer in [contrast, ring] {
            layer.opacity = 0
            layer.frame = CGRect(origin: .zero, size: panel.frame.size)
            layer.path = CGPath(ellipseIn: layer.bounds.insetBy(dx: 7, dy: 7), transform: nil)
            layer.fillColor = nil
            layer.lineCap = .round
            layer.lineWidth = layer === ring ? 3 : 5
            layer.strokeColor = layer === ring ? NSColor.systemBlue.cgColor : NSColor.white.cgColor
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOffset = .zero
            layer.shadowOpacity = 0.45
            layer.shadowRadius = 1
            panel.contentView?.layer?.addSublayer(layer)
        }
    }

    // Resolve this single transparent window before capture. It is the only
    // exception when the app is excluded, even if highlights start later.
    func prepareWindow() throws -> CGWindowID {
        panel.setFrameOrigin(CGPoint(x: bounds.midX - 22, y: bounds.midY - 22))
        panel.orderFrontRegardless()
        guard let id = CGWindowID(exactly: panel.windowNumber) else { throw WindowSource.Failure.changed }
        return id
    }

    func install() -> Bool {
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp,
            .rightMouseDown, .rightMouseDragged, .rightMouseUp,
        ]
        guard
            let global = NSEvent.addGlobalMonitorForEvents(
                matching: mask,
                handler: { [weak self] event in
                    self?.handle(event.type, at: NSEvent.mouseLocation)
                })
        else { return false }
        monitors.append(global)
        guard
            let local = NSEvent.addLocalMonitorForEvents(
                matching: mask,
                handler: { [weak self] event in
                    if event.window === self?.controls { return event }
                    self?.handle(event.type, at: NSEvent.mouseLocation)
                    return event
                })
        else { stop(); return false }
        monitors.append(local)
        return true
    }

    func start() { active = true }
    func stop() {
        active = false
        held = false
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        dismiss?.cancel()
        panel.orderOut(nil)
    }

    func handle(_ type: NSEvent.EventType, at point: CGPoint) {
        guard active else { return }
        let pressed = type == .leftMouseDown || type == .rightMouseDown
        let released = type == .leftMouseUp || type == .rightMouseUp
        if pressed { held = bounds.contains(point) }
        guard held else { return }
        if released { held = false }
        guard bounds.contains(point) else { panel.orderOut(nil); return }
        panel.setFrameOrigin(CGPoint(x: point.x - 22, y: point.y - 22))
        if pressed {
            dismiss?.cancel()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in [contrast, ring] {
                layer.removeAllAnimations()
                layer.strokeEnd = type == .rightMouseDown ? 0.78 : 1
                layer.opacity = 1
            }
            CATransaction.commit()
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        guard released else { return }
        for layer in [contrast, ring] {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = 0.35
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            layer.add(fade, forKey: "fade")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let scale = CABasicAnimation(keyPath: "transform.scale")
                scale.fromValue = 1
                scale.toValue = 1.22
                scale.duration = fade.duration
                layer.add(scale, forKey: "pulse")
            }
        }
        dismiss = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { self?.panel.orderOut(nil) }
        }
    }
}
