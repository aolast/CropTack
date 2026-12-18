import AppKit

// Shared attachment, screen avoidance and text editing for OCR actions.
class InlinePanel: NSPanel {
    let surface = FloatingSurface(radius: DesignTokens.Link.height / 2)

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = surface
    }

    func configure(_ editor: NSTextView) {
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
    }

    @discardableResult
    func position(on pin: Pin, targetRect: CGRect, width: CGFloat, height: CGFloat) -> Bool {
        let anchor = pin.frame
        let space = (pin.screen?.visibleFrame ?? pin.frame).insetBy(dx: 5, dy: 5)
        let x = min(space.maxX - width, max(space.minX, anchor.midX - width / 2))
        let below = anchor.minY - height - DesignTokens.Surface.anchorGap
        let above = anchor.maxY + DesignTokens.Surface.anchorGap
        let y: CGFloat
        if below >= space.minY { y = below }
        else if above + height <= space.maxY { y = above }
        else {
            let linkY = pin.picture.convert(targetRect, to: nil).midY
            y = linkY < anchor.height / 2 ? space.maxY - height : space.minY
        }
        let target = CGRect(x: round(x), y: round(y), width: width, height: height)
        guard frame != target else { return false }
        setFrame(target, display: false)
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The menu-bar app has no standard Edit menu to route field shortcuts.
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if let editor = firstResponder as? NSTextView, flags == .command || flags == [.command, .shift] {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": editor.selectAll(nil)
            case "c": editor.copy(nil)
            case "x": editor.cut(nil)
            case "v": editor.pasteAsPlainText(nil)
            case "z": if flags.contains(.shift) { editor.undoManager?.redo() } else { editor.undoManager?.undo() }
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

}
