import AppKit

// A separate child stays legible even when the pin itself is almost transparent.
final class PinFeedback: NSPanel {
    private typealias Metrics = DesignTokens.Feedback
    enum Notice {
        case success, info, warning, error

        var presentation: (symbol: String, color: NSColor, seconds: Double) {
            switch self {
            case .success: ("checkmark.circle.fill", DesignTokens.Color.success, Metrics.successSeconds)
            case .info: ("info.circle.fill", DesignTokens.Color.info, Metrics.infoSeconds)
            case .warning: ("exclamationmark.triangle.fill", DesignTokens.Color.warning, Metrics.warningSeconds)
            case .error: ("xmark.circle.fill", DesignTokens.Color.error, Metrics.errorSeconds)
            }
        }
    }

    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var symbol = ""
    private var dismiss: Task<Void, Never>?
    private static var notice: PinFeedback?
    private var retry: (() -> Void)?
    private var hovering = false
    private var deadline: TimeInterval?
    private var remaining: TimeInterval = 0
    override var canBecomeKey: Bool { retry != nil }

    init(height: CGFloat = DesignTokens.Feedback.hudHeight) {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 112, height: height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = true
        backgroundColor = .clear
        isOpaque = false
        hidesOnDeactivate = false
        hasShadow = height != Metrics.hudHeight
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = FloatingSurface(radius: height / 2)
        contentView = view
        icon.frame = CGRect(x: 9, y: (height - 16) / 2, width: 16, height: 16)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        icon.setAccessibilityElement(false)
        view.addSubview(icon)
        label.font = DesignTokens.Font.digits
        label.alignment = .center
        label.wantsLayer = true
        view.addSubview(label)
    }

    private func setSymbol(_ name: String, color: NSColor) {
        guard name != symbol else { return }
        symbol = name
        icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        icon.contentTintColor = color
    }

    static func dismissNotice() { notice?.hide() }

    // Only recovery actions accept clicks. Never move focus on presentation.
    static func notify(_ text: String, kind: Notice = .warning, near owner: NSWindow? = nil,
                       actionTitle: String? = nil, retry: (() -> Void)? = nil) {
        notice?.hide()
        guard let space = (owner?.screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main)?.visibleFrame else { return }
        let style = kind.presentation
        let panel = PinFeedback(height: retry == nil ? Metrics.noticeHeight : Metrics.recoveryHeight)
        notice = panel
        panel.level = .popUpMenu
        panel.retry = retry
        panel.setSymbol(style.symbol, color: style.color)
        panel.label.font = DesignTokens.Font.notice
        panel.label.stringValue = text
        panel.label.maximumNumberOfLines = 0
        panel.label.lineBreakMode = .byWordWrapping
        var end: CGFloat = 12
        var retryButton: FloatingButton?
        if retry != nil {
            panel.ignoresMouseEvents = false
            let button = FloatingButton(actionTitle ?? L10n.reselectWindow, target: panel, action: #selector(again))
            button.primary = true
            button.setFrameSize(CGSize(width: ceil(button.fittingSize.width) + 20, height: Metrics.recoveryButton))
            retryButton = button
            button.keyEquivalent = "\r"
            panel.contentView?.addSubview(button)
            panel.initialFirstResponder = button
            end = button.frame.width + 13
            panel.contentView?.addTrackingArea(NSTrackingArea(
                rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                owner: panel, userInfo: nil))
        }
        // Measure with the same wrapping cell for both passes. Intrinsic width
        // can omit line-fragment padding and wrap the final character alone.
        let cell = panel.label.cell!
        let limit = min(500, space.width - 48 - end)
        let natural = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: 4096, height: 4096))
        let w = min(limit, ceil(natural.width))
        let h = ceil(cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: w, height: 4096)).height)
        let size = CGSize(width: 32 + w + end, height: max(panel.frame.height, h + 12))
        panel.setContentSize(size)
        panel.icon.frame = CGRect(x: 10, y: floor(size.height/2)-8, width: 16, height: 16)
        panel.label.frame = CGRect(x: 32, y: floor((size.height-h)/2), width: w, height: h)
        if let button = retryButton {
            button.setFrameOrigin(CGPoint(x: w+40, y: floor((size.height-button.frame.height)/2)))
        }
        let anchor = owner?.frame ?? space
        let x = min(space.maxX-size.width, max(space.minX, anchor.midX-size.width/2))
        let y = min(space.maxY-size.height, max(space.minY, anchor.minY + 28))
        panel.setFrameOrigin(CGPoint(x: floor(x), y: floor(y)))
        panel.orderFrontRegardless()
        panel.remaining = retry == nil ? style.seconds : Metrics.recoverySeconds
        panel.updateDismissal()
    }

    private func updateDismissal() {
        let now = ProcessInfo.processInfo.systemUptime
        if hovering || isKeyWindow {
            if let deadline { remaining = max(0.01, deadline - now) }
            deadline = nil
            dismiss?.cancel()
            dismiss = nil
        } else if dismiss == nil && remaining > 0 {
            scheduleDismissal(after: remaining)
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateDismissal() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateDismissal() }
    override func becomeKey() { super.becomeKey(); updateDismissal() }
    override func resignKey() { super.resignKey(); updateDismissal() }
    override func cancelOperation(_ sender: Any?) { hide() }

    @objc private func again() {
        let action = retry
        hide()
        action?()
    }

    func show(_ text: String, on owner: Pin, symbol: String = "plus.magnifyingglass",
              duration: TimeInterval = DesignTokens.Feedback.hudSeconds) {
        setSymbol(symbol, color: .labelColor)
        if label.stringValue != text {
            label.stringValue = text
            let size = label.fittingSize
            let width = ceil(size.width) + 40
            if frame.width != width { setContentSize(CGSize(width: width, height: Metrics.hudHeight)) }
            let target = CGRect(x: 29, y: floor((Metrics.hudHeight - size.height)/2), width: width-40, height: size.height)
            if label.frame != target { label.frame = target }
        }
        let space = owner.screen?.visibleFrame ?? owner.frame
        let x = min(space.maxX-frame.width, max(space.minX, owner.frame.midX - frame.width/2))
        let below = owner.frame.minY - frame.height - DesignTokens.Surface.anchorGap
        let above = owner.frame.maxY + DesignTokens.Surface.anchorGap
        let y = below >= space.minY ? below : above + frame.height <= space.maxY ? above :
            min(space.maxY-frame.height, max(space.minY, owner.frame.minY + 12))
        let origin = CGPoint(x: round(x), y: round(y))
        if frame.origin != origin { setFrameOrigin(origin) }
        if parent == nil { owner.addChildWindow(self, ordered: .above) }
        scheduleDismissal(after: duration)
    }

    private func scheduleDismissal(after delay: TimeInterval) {
        // A burst of wheel events only extends the deadline of the existing task.
        deadline = ProcessInfo.processInfo.systemUptime + delay
        guard dismiss == nil else { return }
        dismiss = Task { [weak self] in
            while let deadline = self?.deadline {
                let delay = deadline - ProcessInfo.processInfo.systemUptime
                guard delay > 0 else { self?.hide(); return }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }

    func hide() {
        deadline = nil
        remaining = 0
        dismiss?.cancel()
        dismiss = nil
        parent?.removeChildWindow(self)
        orderOut(nil)
        retry = nil
        if Self.notice === self { Self.notice = nil }
    }
}
