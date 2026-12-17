import AppKit

// A separate child stays legible even when the pin itself is almost transparent.
final class PinFeedback: NSPanel {
    private let label = NSTextField(labelWithString: "")
    private var dismiss: Task<Void, Never>?
    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 140, height: 32),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = true
        backgroundColor = .clear
        isOpaque = false
        hidesOnDeactivate = false
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = contentView!
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.9).cgColor
        view.layer?.cornerRadius = 16
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        label.textColor = .white
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.alignment = .center
        label.frame = CGRect(x: 0, y: 7, width: 140, height: 18)
        view.addSubview(label)
    }
    private static var notice: PinFeedback?
    private var retry: (() -> Void)?

    static func dismissNotice() { notice?.hide() }

    // One short-lived, non-key notice. Only recovery actions accept clicks.
    static func notify(_ text: String, near owner: NSWindow? = nil, retry: (() -> Void)? = nil) {
        notice?.hide()
        guard let space = (owner?.screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main)?.visibleFrame else { return }
        let panel = PinFeedback()
        notice = panel
        panel.level = .popUpMenu
        panel.retry = retry
        panel.label.stringValue = text
        panel.label.font = .systemFont(ofSize: 13, weight: .medium)
        let button = NSButton(title: L10n.reselectWindow, target: panel, action: #selector(again))
        button.sizeToFit()
        let extra = retry == nil ? 0 : button.frame.width + 12
        let w = min(space.width - extra - 48, 500, ceil(panel.label.intrinsicContentSize.width))
        panel.label.maximumNumberOfLines = 0
        panel.label.lineBreakMode = .byWordWrapping
        let h = max(22, panel.label.cell!.cellSize(forBounds: CGRect(x: 0, y: 0, width: w, height: 300)).height)
        let size = CGSize(width: w + extra + 36, height: h + 20)
        panel.setContentSize(size)
        panel.label.frame = CGRect(x: 18, y: 10, width: w, height: h)
        if retry != nil {
            panel.ignoresMouseEvents = false
            button.setFrameOrigin(CGPoint(x: w+26, y: floor((size.height-button.frame.height)/2)))
            panel.contentView?.addSubview(button)
        }
        let anchor = owner?.frame ?? space
        let x = min(space.maxX-size.width, max(space.minX, anchor.midX-size.width/2))
        let y = min(space.maxY-size.height, max(space.minY, anchor.minY + 28))
        panel.setFrameOrigin(CGPoint(x: floor(x), y: floor(y)))
        panel.orderFrontRegardless()
        panel.dismiss = Task { [weak panel] in
            do { try await Task.sleep(for: .seconds(retry == nil ? 2 : 6)) } catch { return }
            panel?.hide()
        }
    }
    @objc private func again() {
        let action = retry
        hide()
        action?()
    }

    func show(_ text: String, on owner: Pin) {
        dismiss?.cancel()
        label.stringValue = text
        let space = owner.screen?.visibleFrame ?? owner.frame
        let x = min(space.maxX-frame.width, max(space.minX, owner.frame.midX - frame.width/2))
        let y = min(space.maxY-frame.height, max(space.minY, owner.frame.minY + (owner.frame.height > 65 ? 12 : -38)))
        setFrameOrigin(CGPoint(x: round(x), y: round(y)))
        if parent == nil { owner.addChildWindow(self, ordered: .above) }
        dismiss = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(720)) } catch { return }
            self?.hide()
        }
    }
    func hide() {
        dismiss?.cancel()
        dismiss = nil
        parent?.removeChildWindow(self)
        orderOut(nil)
        retry = nil
        if Self.notice === self { Self.notice = nil }
    }
}
