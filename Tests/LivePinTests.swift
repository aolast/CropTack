import AppKit

// Use only this process's synthetic windows, never the user's desktop pixels.
@MainActor
func testLivePin() async {
    let frame = CGRect(x: 140, y: 160, width: 320, height: 180)
    let area = CGRect(x: 160, y: 265, width: 120, height: 60)
    let source = KeyPanel(frame)
    source.backgroundColor = .blue
    let patch = NSView(frame: source.convertFromScreen(area))
    patch.wantsLayer = true
    source.contentView!.addSubview(patch)
    func paint(_ color: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        patch.layer!.backgroundColor = color.cgColor
        CATransaction.commit()
        source.display()
        CATransaction.flush()
    }
    source.orderFrontRegardless()
    paint(.red)
    let cover = KeyPanel(frame.insetBy(dx: -30, dy: -30))
    cover.backgroundColor = .black
    cover.orderFrontRegardless()
    defer { cover.close() }
    // Give WindowServer time to publish the synthetic source to SCShareableContent.
    try? await Task.sleep(for: .milliseconds(150))

    let target = TargetWindow(id: CGWindowID(source.windowNumber), pid: getpid(), frame: frame)
    let front = TargetWindow(id: 42, pid: 1, frame: area.offsetBy(dx: 20, dy: 0))
    check(LiveRegion(area: area, candidates: [front, target]) == nil, "mixed window selection stays static")
    check(LiveRegion(area: frame, candidates: [target])?.local.size == frame.size, "entire window")
    let region = LiveRegion(area: area, candidates: [target])!
    check(region.local == patch.frame, "screen to window coordinates")
    let initial = rgbaContext(240, 120)!.makeImage()!
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let pin = Pin(image: initial, frame: area, board: board, engine: .vision, postpone: true, live: region)
    pin.orderFrontRegardless()
    func matches(_ green: Bool, in image: CGImage) -> Bool {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let color = bitmap.colorAt(x: image.width/2, y: image.height/2)?.usingColorSpace(.sRGB) else { return false }
        return green ? color.greenComponent > 0.8 : color.redComponent > 0.8 && color.greenComponent < 0.5
    }
    // Verify the composited window independently of the on-demand export bitmap.
    // The selected patch is above and left of center, surrounded by blue pixels.
    func checkVisibleCrop(_ green: Bool) async {
        pin.displayIfNeeded()
        CATransaction.flush()
        try? await Task.sleep(for: .milliseconds(150))
        let window = TargetWindow(id: CGWindowID(pin.windowNumber), pid: getpid(), frame: pin.frame)
        do {
            let source = try await WindowSource(window, area: pin.frame)
            source.config.includeChildWindows = false  // Exclude the shadow and zoom HUD.
            let image = try await source.take()
            check(matches(green, in: image), "displayed live crop matches source")
            let pixels = NSBitmapImageRep(cgImage: image)
            for x in [3, image.width - 4] {
                for y in [3, image.height - 4] {
                    let color = pixels.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                    check(color.blueComponent < 0.6 && (green ? color.greenComponent : color.redComponent) > 0.7,
                          "cropped display excludes neighboring pixels")
                }
            }
        } catch { check(false, "live display capture: \(error)") }
    }
    func waitFor(_ name: String, _ condition: () -> Bool) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        check(false, name)
    }
    let menu = pin.pinMenu()
    check(menu.items.first?.action == #selector(Pin.toggleLive), "live menu for sourced pin")
    let start = CACurrentMediaTime(), ticks = clock()
    menu.performActionForItem(at: 0)
    await waitFor("first live crop") { pin.bitmap !== initial && matches(false, in: pin.bitmap) }
    let first = CACurrentMediaTime(), firstCPU = clock()
    check(pin.watching && pin.pinMenu().items.first?.title == L10n.freezeLive, "freeze action")
    check(pin.bitmap.width == Int(area.width * source.backingScaleFactor)
        && pin.bitmap.height == Int(area.height * source.backingScaleFactor), "native crop resolution")
    source.setFrameOrigin(CGPoint(x: 155, y: 175))
    pin.setZoom(1.25)
    pin.ignoresMouseEvents = true
    let count = CommandLine.arguments.contains("live-pin") ? 21 : 3
    for i in 0..<count {
        let previous = pin.bitmap
        paint(i.isMultiple(of: 2) ? .green : .red)
        await waitFor("live changes after movement") {
            pin.bitmap !== previous && matches(i.isMultiple(of: 2), in: pin.bitmap)
        }
    }
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print("Live pin first/update wall ms", (first-start)*1000, (CACurrentMediaTime()-first)*1000/Double(count),
          "CPU ms", (firstCPU-ticks)/1000, Double(clock()-firstCPU)/1000/Double(count), "peak RSS MiB", usage.ru_maxrss/1048576)
    check(pin.frame.width == 150 && pin.picture.layoutText == nil && pin.lens == nil, "live zoom without OCR or scan")
    await checkVisibleCrop(true)
    pin.ignoresMouseEvents = false
    let copy = pin.pinMenu()
    copy.performActionForItem(at: copy.indexOfItem(withTitle: L10n.copyImage))
    guard let data = board.data(forType: .png) ?? board.data(forType: .tiff),
          let copied = NSBitmapImageRep(data: data)?.cgImage else {
        check(false, "live clipboard data")
        return
    }
    check(matches(true, in: copied) && copied.width == pin.bitmap.width && pin.watching, "copy current live crop")
    let saved = try? PNG.data(pin.bitmap)
    check(saved.flatMap { NSBitmapImageRep(data: $0)?.cgImage }.map {
        $0.width == copied.width && $0.height == copied.height && matches(true, in: $0)
    } == true, "live PNG uses the same native resolution crop")
    pin.orderOut(nil)
    paint(.red)
    try? await Task.sleep(for: .milliseconds(180))
    check(pin.watching && matches(true, in: pin.bitmap), "hidden pin pauses")
    pin.orderFrontRegardless()
    await waitFor("visible pin resumes") { matches(false, in: pin.bitmap) }
    pin.pinMenu().performActionForItem(at: 0)
    let frozen = pin.bitmap
    paint(.green)
    try? await Task.sleep(for: .milliseconds(180))
    check(!pin.watching && pin.bitmap === frozen && matches(false, in: pin.bitmap), "freeze keeps last pixels")
    await checkVisibleCrop(false)
    pin.toggleLive()
    await waitFor("restart after freeze") { matches(true, in: pin.bitmap) }
    source.setContentSize(CGSize(width: 280, height: 160))
    try? await Task.sleep(for: .milliseconds(180))
    check(pin.watching && matches(true, in: pin.bitmap), "transient size holds the last valid crop")
    source.setContentSize(frame.size)
    paint(.red)
    await waitFor("original size resumes the live crop") { matches(false, in: pin.bitmap) }
    try? await Task.sleep(for: .milliseconds(1600))
    check(pin.watching, "restoring the size cancels the pending freeze")
    source.setContentSize(CGSize(width: 200, height: 140))
    await waitFor("resizing source freezes the pin") { !pin.watching }
    check(matches(false, in: pin.bitmap), "no content outside original area")
    pin.close()

    let whole = LiveRegion(area: source.frame, candidates: [
        TargetWindow(id: target.id, pid: getpid(), frame: source.frame)
    ])!
    let full = Pin(image: initial, frame: source.frame, postpone: true, live: whole)
    full.orderFrontRegardless()
    full.toggleLive()
    await waitFor("whole window streams") { full.bitmap !== initial }
    source.close()
    await waitFor("closing the source freezes the last frame") { !full.watching }
    full.toggleLive()
    full.close()
    check(!full.watching, "closing a live pin stops capture")
    let marked = Pin(image: initial, frame: area, postpone: true, document: Markup(initial), live: region)
    check(!marked.pinMenu().items.contains { $0.action == #selector(Pin.toggleLive) }, "never replace a marked image")
    marked.close()
    print("Live pin crop, move, hide, freeze, resize and close PASS")
}
