import AppKit

@MainActor
func testSimpleShapes() {
    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    for scale in [1, 2] {
        let g = rgbaContext(1440 * scale, 900 * scale)!
        g.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        let filled = CGRect(x: 160, y: 520, width: 64, height: 64)
        let subtle = CGRect(x: 320, y: 520, width: 96, height: 64)
        let glyph = CGRect(x: 480, y: 520, width: 64, height: 64)
        let diamond = CGRect(x: 640, y: 520, width: 80, height: 80)
        let small = CGRect(x: 840, y: 520, width: 16, height: 16)
        g.setFillColor(gray: 1, alpha: 1)
        g.fill(bounds)
        g.setFillColor(gray: 0.95, alpha: 1)
        g.fillEllipse(in: subtle)
        g.setFillColor(gray: 0.15, alpha: 1)
        for rect in [filled, glyph, small] { g.fillEllipse(in: rect) }
        g.addLines(between: [
            CGPoint(x: 640, y: 560), CGPoint(x: 680, y: 600),
            CGPoint(x: 720, y: 560), CGPoint(x: 680, y: 520),
        ])
        g.closePath()
        g.fillPath()
        g.setFillColor(gray: 1, alpha: 1)
        g.fill(glyph.insetBy(dx: 30, dy: 20))
        g.fill(glyph.insetBy(dx: 20, dy: 30))

        let map = RegionMap(g.makeImage()!)!
        var trace = CurveTrace()
        let samples = [filled, subtle, glyph, diamond, small]
        var hits = [Bool]()
        let start = CACurrentMediaTime()
        for rect in samples {
            let p = CGPoint(x: rect.midX, y: rect.midY)
            let candidate = trace.find(map, at: p, bounds: bounds)
            hits.append(candidate?.rect.approximately(rect, tolerance: 2) == true)
        }
        let first = CACurrentMediaTime()
        for i in 0..<1000 {
            let rect = samples[i % samples.count]
            _ = trace.find(map, at: CGPoint(x: rect.midX, y: rect.midY), bounds: bounds)
        }
        print(
            "Shapes", scale, hits, "first batch ms", (first - start) * 1000, "1000 lookups ms",
            (CACurrentMediaTime() - first) * 1000)
        check(trace.find(map, at: CGPoint(x: 641, y: 521), bounds: bounds) == nil, "outside diamond")
        check(hits.allSatisfy { $0 }, "circle, low contrast ellipse, plus button, diamond and small circle")
    }
}

@MainActor
func testAvatars() async {
    let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    for scale in [1, 2] {
        let g = rgbaContext(1920 * scale, 1080 * scale)!
        g.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        g.setFillColor(gray: 0.96, alpha: 1)
        g.fill(bounds)
        let frames = [36, 64, 112].enumerated().map { i, size in
            CGRect(x: 350 + 235 * i, y: 530, width: size, height: size)
        }
        for frame in frames {
            g.saveGState()
            g.addEllipse(in: frame)
            g.clip()
            // Synthetic multi-tone photograph with a tempting inner rectangle.
            for y in stride(from: 0, to: Int(frame.height), by: 4) {
                for x in stride(from: 0, to: Int(frame.width), by: 4) {
                    g.setFillColor(gray: CGFloat((x * 29 + y * 13) % 61) / 100 + 0.07, alpha: 1)
                    g.fill(CGRect(x: frame.minX + CGFloat(x), y: frame.minY + CGFloat(y), width: 4, height: 4))
                }
            }
            g.setFillColor(gray: 0.8, alpha: 1)
            g.fill(frame.insetBy(dx: frame.width / 5, dy: frame.height / 3))
            g.restoreGState()
        }
        let square = CGRect(x: 1040, y: 530, width: 64, height: 64)
        g.setFillColor(gray: 0.25, alpha: 1)
        g.addPath(CGPath(roundedRect: square, cornerWidth: 12, cornerHeight: 12, transform: nil))
        g.fillPath()
        let image = g.makeImage()!
        let map = RegionMap(image)!
        let contours = Contours(map)
        var picker = ElementPicker()
        for frame in frames {
            for offset in [0.0, 0.28, -0.31] {
                let p = CGPoint(x: frame.midX + offset * frame.width, y: frame.midY + offset * frame.height / 2)
                var detector = CircleDetector()
                let box = detector.find(map, at: p, bounds: bounds)
                guard let box else { check(false, "missing avatar"); return }
                check(box.rect.approximately(frame) && box.radius == box.rect.width / 2, "whole circular avatar")
                let fragment = frame.insetBy(dx: frame.width / 5, dy: frame.height / 3)
                let card = frame.insetBy(dx: -32, dy: -32)
                let picked = picker.resolve(
                    at: p, bounds: bounds, window: bounds, pane: card,
                    shapes: contours.boxes(at: p, bounds: bounds),
                    accessible: [fragment], image: image, circle: box)
                check(
                    picked == box && picker.levels.last?.rect == bounds, "avatar outranks texture and keeps its parent")
                check(picker.levels.contains { $0.rect == card }, "wheel can expand to parent card")
                check(
                    detector.find(map, at: CGPoint(x: frame.minX + 1, y: frame.minY + 1), bounds: bounds) == nil,
                    "cached avatar excludes transparent corners")
            }
        }
        var detector = CircleDetector()
        check(
            detector.find(map, at: CGPoint(x: square.midX, y: square.midY), bounds: bounds) == nil,
            "keep rounded square")

        let panel = KeyPanel(bounds)
        defer { panel.close() }
        let view = SelectionView(bounds, image: image) { _, _ in }
        panel.contentView = view
        view.configure(.area, candidates: [TargetWindow(id: 55, pid: getpid(), frame: panel.frame)],
                       precise: true, smart: true, rounded: true)
        for frame in frames {
            let point = CGPoint(x: frame.midX, y: frame.midY)
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                           windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: 0, pressure: 0)!
            view.mouseMoved(with: event)
            for _ in 0..<100 where view.cropRadius == 0 { try? await Task.sleep(for: .milliseconds(5)) }
            check(view.selection.approximately(frame) && view.cropRadius == view.selection.width / 2,
                  "hover selects whole photo with circular crop")
            let clip = view.selectionCrop(view.selection)
            check(clip?.mask?.contains(.zero) == false, "transparent corner on export")
        }
    }
    print("Textured avatars, partial rectangles, parent cards and hover to crop PASS")
}

func testFloatingWindows() {
    func window(_ number: CGWindowID, _ level: CGWindowLevelKey, alpha: CGFloat = 1) -> [String: Any] {
        [
            kCGWindowNumber as String: number, kCGWindowLayer as String: Int(CGWindowLevelForKey(level)),
            kCGWindowAlpha as String: alpha, kCGWindowOwnerPID as String: getpid() + 1,
            kCGWindowIsOnscreen as String: true,
            kCGWindowBounds as String: CGRect(x: -200, y: 100, width: 100, height: 120).dictionaryRepresentation,
        ]
    }
    let windows = [
        window(1, .normalWindow, alpha: 0), window(2, .mainMenuWindow),
        window(3, .floatingWindow), window(4, .normalWindow),
    ]
    let candidates = TargetWindow.candidates(windows, height: 900)
    check(candidates.map(\.id) == [3, 4], "ignore invisible windows and preserve floating panel order")
    check(candidates.first?.frame == CGRect(x: -200, y: 680, width: 100, height: 120), "secondary display position")
    check(TargetWindow.candidates(windows, height: 900, validating: 4).map(\.id) == [4], "validate a specific window")
    var otherSpace = window(5, .normalWindow)
    otherSpace.removeValue(forKey: kCGWindowIsOnscreen as String)
    check(TargetWindow.candidates([otherSpace], height: 900, validating: 5).isEmpty,
          "ordinary screenshots still require an onscreen window")
    check(TargetWindow.candidates([otherSpace], height: 900, acrossSpaces: true).isEmpty,
          "Space tracking never adds background windows to the picker")
    check(TargetWindow.candidates([otherSpace], height: 900, validating: 5, acrossSpaces: true).first?.id == 5,
          "a live pin can resume its own window in another Space")
    check(TargetWindow.candidates([otherSpace], height: 900, validating: 6, acrossSpaces: true).isEmpty,
          "a missing live source cannot redirect to a different window")
}
