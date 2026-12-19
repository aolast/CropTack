import AppKit

@MainActor
func testOptionRows(_ image: CGImage) {
    let canvas = Canvas(Markup(image))
    for bar in [CaptureTools(defaultAction: .pin), CaptureTools()] {
        canvas.tool = .arrow
        bar.sync(canvas)
        let colors = bar.subviews.flatMap(\.subviews).compactMap { $0 as? AnnotationPalette }.first!
        let row = colors.superview!
        for width in [660, 420, 320, 540, 556, 660] {
            let area = CGRect(x: 0, y: 0, width: width, height: 320)
            bar.place(near: area.insetBy(dx: 16, dy: 90), within: area)
            for kind in [Tool.arrow, .line, .shape, .pen, .text, .number, .mosaic, .blur] {
                canvas.tool = kind
                bar.sync(canvas)
                let visible = row.subviews.filter { !$0.isHidden }
                let sorted = visible.sorted { $0.frame.minX < $1.frame.minX }
                check(row.frame.size == row.bounds.size && row.frame.midX == bar.bounds.midX &&
                      bar.bounds.contains(row.frame), "unscaled centered row for \(kind) at \(width)")
                check(visible.allSatisfy { $0.frame.midY == 13 } &&
                      zip(sorted, sorted.dropFirst()).allSatisfy { $0.frame.maxX <= $1.frame.minX },
                      "aligned controls without overlap for \(kind)")
                check(colors.isHidden == kind.isEffect, "only color tools expose the shared palette")
                if !colors.isHidden {
                    let expected: CGFloat = kind == .number || width == 320 ? 26 : (width < 556 ? 58 : 240)
                    check(colors.frame.width == expected, "palette width for \(kind) at \(width), got \(colors.frame.width)")
                }
                if kind.isLine || kind == .text {
                    let styles = visible.first { $0 is ToolbarStyleControls }!
                    let buttons = styles.subviews.compactMap { $0 as? CaptureButton }
                    check(buttons.count >= 2 && zip(buttons, buttons.dropFirst()).allSatisfy {
                        $1.frame.midX - $0.frame.midX == 32
                    }, "consistent mode and typography spacing")
                    if kind == .text {
                        let family = styles.subviews.compactMap { $0 as? ToolbarMenuButton }.first!
                        check(family.image === ToolbarMenuButton.chevron && family.image?.size == CGSize(width: 8, height: 6),
                              "font menu uses the same chevron as line menus")
                    }
                }
            }
        }
    }
    let palette = AnnotationPalette()
    var chosen: NSColor?
    palette.choose = { chosen = $0 }
    palette.sync(.systemRed, available: 240)
    let presets = palette.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden && $0.frame.width == 16 }
    check(presets.count == 8, "expanded palette presets")
    for (index, button) in presets.enumerated() {
        button.sendAction(button.action, to: button.target)
        let color = chosen!
        palette.sync(color, available: 26)
        let menu = palette.colorMenu()
        check(menu.items.indices.filter { menu.items[$0].state == .on } == [index] &&
              menu.items[index].title == button.accessibilityLabel(), "same preset order, labels and selection")
        chosen = nil
        menu.performActionForItem(at: index)
        check(chosen == color, "menu and swatch pick the same color")
        palette.sync(color, available: 240)
    }
    var sampled = false
    palette.sample = { sampled = true }
    palette.sync(.systemRed, available: 26)
    let menu = palette.colorMenu()
    menu.performActionForItem(at: menu.indexOfItem(withTitle: L10n.sampleColor))
    check(sampled && menu.indexOfItem(withTitle: L10n.color) >= 0, "narrow menu retains sampling and custom colors")
}
