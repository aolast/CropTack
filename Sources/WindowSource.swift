import AppKit
@preconcurrency import ScreenCaptureKit

struct TargetWindow {
    let id: CGWindowID
    let pid: pid_t
    let frame: CGRect // AppKit screen coordinates

    var isDock = false
    // The Dock's level-20 backing window can cover a whole display. It must
    // never obscure ordinary application targets in the frozen window list.
    func onDisplay(_ screen: CGRect, visible: CGRect) -> Self? {
        guard frame.intersects(screen) else { return nil }
        guard isDock else { return self }
        let part = screen.intersection(frame)
        if part.width < screen.width * 0.45 || part.height < screen.height * 0.45 {
            return self
        }
        let strips = [
            CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: visible.minY-screen.minY),
            CGRect(x: screen.minX, y: screen.minY, width: visible.minX-screen.minX, height: visible.height),
            CGRect(x: visible.maxX, y: screen.minY, width: screen.maxX-visible.maxX, height: visible.height)
        ]
        guard let band = strips.first(where: { min($0.width,$0.height) >= 16 && part.intersects($0) }) else { return nil }
        return Self(id: id, pid: pid, frame: part.intersection(band), isDock: true)
    }
    static func list(height: CGFloat, only id: CGWindowID? = nil, includeDock: Bool = false,
                     acrossSpaces: Bool = false) -> [Self] {
        let options: CGWindowListOption = id == nil ? [.optionOnScreenOnly, .excludeDesktopElements] : [.optionIncludingWindow]
        let windows = CGWindowListCopyWindowInfo(options, id ?? kCGNullWindowID) as? [[String: Any]] ?? []
        return candidates(windows, height: height, validating: id, includeDock: includeDock, acrossSpaces: acrossSpaces)
    }

    // Preserve WindowServer order. Floating utility panels belong above their
    // document, while invisible windows, menus and overlays must not intercept it.
    static func candidates(_ windows: [[String: Any]], height: CGFloat, validating id: CGWindowID? = nil,
                           includeDock: Bool = false, acrossSpaces: Bool = false) -> [Self] {
        let floating = Int(CGWindowLevelForKey(.floatingWindow))
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return windows.compactMap { info in
            let layer = info[kCGWindowLayer as String] as? Int
            let dock = includeDock && layer == dockLevel &&
                info[kCGWindowOwnerName as String] as? String == "Dock"
            guard let owner = info[kCGWindowOwnerPID as String] as? pid_t,
                  id != nil || owner != ownPID,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  id.map({ $0 == number }) ?? (layer == 0 || layer == floating || dock),
                  (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  (acrossSpaces && id != nil) || info[kCGWindowIsOnscreen as String] as? Bool == true,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width >= 8, rect.height >= 8
            else { return nil }
            return Self(id: number, pid: owner, frame: topDown(rect, height: height), isDock: dock)
        }
    }
}

@MainActor
final class WindowSource {
    enum Failure: Error { case changed }
    let target: TargetWindow
    let filter: SCContentFilter
    let config = SCStreamConfiguration()
    let area: CGRect
    let scale: CGFloat
    let desktopHeight: CGFloat

    init(_ target: TargetWindow, area: CGRect, acrossSpaces: Bool = false) async throws {
        let list: SCShareableContent
        if target.pid == ProcessInfo.processInfo.processIdentifier {
            list = try await SCShareableContent.currentProcess
        } else {
            list = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: !acrossSpaces)
        }
        guard let window = list.windows.first(where: {
            $0.windowID == target.id && $0.owningApplication?.processID == target.pid
        }) else { throw Failure.changed }
        self.target = target
        self.area = area.intersection(target.frame)
        desktopHeight = NSScreen.screens.first?.frame.height ?? 0
        filter = SCContentFilter(desktopIndependentWindow: window)
        scale = CGFloat(filter.pointPixelScale)
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.width = Int((target.frame.width * scale).rounded())
        config.height = Int((target.frame.height * scale).rounded())
        config.captureResolution = .best
        guard !self.area.isEmpty, config.width > 0, config.height > 0 else { throw Failure.changed }
    }

    private func validate() throws {
        guard let current = TargetWindow.list(height: desktopHeight, only: target.id).first,
              current.pid == target.pid, current.frame == target.frame else { throw Failure.changed }
    }
    func take() async throws -> CGImage {
        try validate()
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try validate()
        if area == target.frame { return image }
        let r = area.offsetBy(dx: -target.frame.minX, dy: -target.frame.minY)
        guard let part = extract(image, rect: r, size: target.frame.size) else { throw Failure.changed }
        return part
    }
}
