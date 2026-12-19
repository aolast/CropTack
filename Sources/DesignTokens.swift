import AppKit

/// AppKit points unless noted. Keep measurements here and the usage rules in DESIGN.md.
enum DesignTokens {
    enum CaptureGuide {
        static let width: CGFloat = 1.5
        static let opacity: CGFloat = 0.9
        static let border: CGFloat = 2
        static let shade: CGFloat = 0.34
        static let cell: CGFloat = 8
    }

    enum Toolbar {
        static let target: CGFloat = 30
        static let wideTarget: CGFloat = 32
        static let gap: CGFloat = 4
        static let pitch = target + gap
        static let inset: CGFloat = 3
        static let selectionGap: CGFloat = 9
        static let height = target + 2 * inset
        static let disk: CGFloat = 26
        static let optionHeight: CGFloat = 26
        static let valueWidth: CGFloat = 54
        static let stepWidth: CGFloat = 18
        static let optionRow = optionHeight + inset
        static let lineMenuWidth: CGFloat = 32
        static let lineChoiceHeight: CGFloat = 22
        static let optionPitch: CGFloat = 32
        static let menuHeight: CGFloat = 24
        static let currentColor: CGFloat = 20
        static let colorWell: CGFloat = 22
        static let paletteInset: CGFloat = 7
        static let optionGap = optionPitch - optionHeight
        static let swatch: CGFloat = 16
        static let swatchPitch: CGFloat = 24
    }

    enum Symbol {
        static let side: CGFloat = 20
        static let standard: CGFloat = 14
        static let small: CGFloat = 13
        static let chevron: CGFloat = 11
        static let sampleScale: CGFloat = 2
    }

    enum Link {
        static let height: CGFloat = 34
        static let fieldInset: CGFloat = 32
        static let errorRow: CGFloat = 19
        static let minimumWidth: CGFloat = 160
        static let maximumWidth: CGFloat = 480
    }

    enum Surface {
        static let anchorGap: CGFloat = 8
        static let dimensionHeight: CGFloat = 22
        static let hintHeight: CGFloat = 24
        static let dimensionPadding: CGFloat = 8
        static let hintPadding: CGFloat = 11
        static let editorHeight: CGFloat = 38
        static let panelRadius: CGFloat = 22
        static let settingsRadius: CGFloat = 12
        static let scanHeight: CGFloat = 36
        static let scanTarget: CGFloat = 28
        static let scrollWidth: CGFloat = 274
        static let scrollHeight: CGFloat = 174
        static let scrollMaximum: CGFloat = 520
        static let scrollButton: CGFloat = 24
    }

    enum Feedback {
        static let hudHeight: CGFloat = 28
        static let noticeHeight: CGFloat = 30
        static let recoveryHeight: CGFloat = 36
        static let recoveryButton: CGFloat = 26
        static let hudSeconds = 0.8
        static let longHUDSeconds = 2.0
        static let successSeconds = 1.5
        static let infoSeconds = 2.5
        static let warningSeconds = 4.0
        static let errorSeconds = 4.0
        static let recoverySeconds = 6.0
    }

    // Resolve the user's accent and its foreground through AppColor at draw time.
    enum Color {
        static let selected: CGFloat = 0.32
        static let hover: CGFloat = 0.10
        static let pressed: CGFloat = 0.20
        static let secondaryFill: CGFloat = 0.09
        static let disabledFill: CGFloat = 0.05
        static let linkHover: CGFloat = 0.13
        static let linkPressed: CGFloat = 0.26
        static let linkPreview: CGFloat = 0.16
        static let scan = NSColor(srgbRed: 1, green: 0.83, blue: 0.12, alpha: 1)
        static let success = NSColor.systemGreen
        static let info = NSColor.systemBlue
        static let warning = NSColor.systemOrange
        static let error = NSColor.systemRed
    }

    @MainActor enum Font {
        static let appName = NSFont.systemFont(ofSize: 21, weight: .semibold)
        static let setting = NSFont.systemFont(ofSize: 13, weight: .medium)
        static let caption = NSFont.systemFont(ofSize: 12)
        static let hint = NSFont.systemFont(ofSize: 12, weight: .medium)
        static let digits = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        static let notice = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        static let scanAction = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        static let address = NSFont.systemFont(ofSize: 12.5)
        static let error = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        static let body = NSFont.systemFont(ofSize: 13)
        static let heading = NSFont.systemFont(ofSize: 13, weight: .semibold)
        static let size = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        static let panelSize = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        static let panelTitle = NSFont.systemFont(ofSize: 15, weight: .semibold)
    }
}
