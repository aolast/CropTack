import AppKit

/// Embed the shipped measurements so the handbook also works directly over file://.
@main
enum DesignGuide {
    @MainActor static func main() throws {
        typealias Bar = DesignTokens.Toolbar
        typealias Symbol = DesignTokens.Symbol
        typealias Link = DesignTokens.Link
        typealias Surface = DesignTokens.Surface
        typealias Feedback = DesignTokens.Feedback
        typealias Color = DesignTokens.Color
        typealias Font = DesignTokens.Font
        let values: [String: Any] = [
            "target": Bar.target, "wideTarget": Bar.wideTarget, "pitch": Bar.pitch,
            "bar": Bar.height, "disk": Bar.disk, "optionRow": Bar.optionRow, "selectionGap": Bar.selectionGap,
            "swatch": Bar.swatch, "swatchPitch": Bar.swatchPitch,
            "side": Symbol.side, "standard": Symbol.standard, "small": Symbol.small,
            "chevron": Symbol.chevron, "sampleScale": Symbol.sampleScale,
            "link": Link.height, "field": Link.fieldInset, "errorRow": Link.errorRow,
            "linkMin": Link.minimumWidth, "linkMax": Link.maximumWidth,
            "anchor": Surface.anchorGap, "dimension": Surface.dimensionHeight,
            "hint": Surface.hintHeight, "dimensionPad": Surface.dimensionPadding, "hintPad": Surface.hintPadding,
            "editor": Surface.editorHeight, "radius": Surface.panelRadius, "settingsRadius": Surface.settingsRadius,
            "scan": Surface.scanHeight, "scanButton": Surface.scanTarget,
            "scrollWidth": Surface.scrollWidth, "scrollHeight": Surface.scrollHeight,
            "scrollMax": Surface.scrollMaximum, "scrollButton": Surface.scrollButton,
            "hud": Feedback.hudHeight, "notice": Feedback.noticeHeight, "retry": Feedback.recoveryHeight,
            "retryButton": Feedback.recoveryButton, "hudTime": Feedback.hudSeconds,
            "successTime": Feedback.successSeconds, "infoTime": Feedback.infoSeconds,
            "warningTime": Feedback.warningSeconds, "errorTime": Feedback.errorSeconds,
            "retryTime": Feedback.recoverySeconds,
            "hover": Color.hover, "pressed": Color.pressed, "selected": Color.selected,
            "linkHover": Color.linkHover, "linkPressed": Color.linkPressed, "linkPreview": Color.linkPreview,
            "secondary": Color.secondaryFill, "disabled": Color.disabledFill,
            "scanColor": [Color.scan.redComponent, Color.scan.greenComponent, Color.scan.blueComponent]
                .map { Int(($0 * 255).rounded()) },
            "appFont": Font.appName.pointSize, "settingFont": Font.setting.pointSize, "captionFont": Font.caption.pointSize,
            "hintFont": Font.hint.pointSize, "digitsFont": Font.digits.pointSize,
            "noticeFont": Font.notice.pointSize, "addressFont": Font.address.pointSize,
            "errorFont": Font.error.pointSize, "scanFont": Font.scanAction.pointSize,
            "bodyFont": Font.body.pointSize, "headingFont": Font.heading.pointSize,
            "sizeFont": Font.size.pointSize, "panelSizeFont": Font.panelSize.pointSize,
            "titleFont": Font.panelTitle.pointSize
        ]
        let url = URL(fileURLWithPath: "Design/guide.html")
        let html = try String(contentsOf: url, encoding: .utf8)
        let start = #"<script id="tokens" type="application/json">"#
        guard let marker = html.range(of: start),
              let end = html.range(of: "</script>", range: marker.upperBound..<html.endIndex) else {
            print("Missing design data in Design/guide.html")
            exit(1)
        }
        let data = try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])
        let json = "\n" + String(decoding: data, as: UTF8.self) + "\n"
        let updated = html.replacingCharacters(in: marker.upperBound..<end.lowerBound, with: json)
        if CommandLine.arguments.contains("--check") {
            guard html == updated else {
                print("Design/guide.html is out of date. Run make design.")
                exit(1)
            }
        } else if updated != html {
            try updated.write(to: url, atomically: true, encoding: .utf8)
        }
        print("Design/guide.html matches \(values.count) native design values")
    }
}
