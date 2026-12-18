import AppKit
import CoreImage

@MainActor
func testBarcodes(_ ordinary: CGImage) async throws {
    let previous = UserDefaults.standard.object(forKey: "disableAutoScan")
    defer { UserDefaults.standard.set(previous, forKey: "disableAutoScan") }
    UserDefaults.standard.removeObject(forKey: "disableAutoScan")
    let context = CIContext(options: [.useSoftwareRenderer: true])
    let link = "https://example.invalid/docs?id=29"
    let serial = "SNAPIN-290"
    let chinese = "你好，Snapin！"
    func symbol(_ value: String, barcode: Bool = false, scale: Int = 7) -> CGImage {
        let filter = CIFilter(name: barcode ? "CICode128BarcodeGenerator" : "CIQRCodeGenerator")!
        filter.setValue(Data(value.utf8), forKey: "inputMessage")
        if barcode { filter.setValue(58, forKey: "inputBarcodeHeight") }
        let code = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)))
        return context.createCGImage(code, from: code.extent)!
    }
    func sheet(_ height: Int, _ items: [(CGImage, Int)]) -> CGImage {
        let g = rgbaContext(760, height)!
        g.setFillColor(gray: 1, alpha: 1)
        g.fill(CGRect(x: 0, y: 0, width: 760, height: height))
        g.interpolationQuality = .none
        for (image, top) in items {
            g.draw(
                image,
                in: CGRect(
                    x: (760 - image.width) / 2, y: height - top - image.height,
                    width: image.width, height: image.height))
        }
        return g.makeImage()!
    }
    let qr = symbol(link), bar = symbol(serial, barcode: true, scale: 3)
    let mix = sheet(640, [(qr, 50), (bar, 400)])
    check(AutomaticScan.allows(CGSize(width: 32, height: 32)), "minimum automatic size")
    check(!AutomaticScan.allows(CGSize(width: 31, height: 400)), "narrow image is manual only")
    check(AutomaticScan.allows(CGSize(width: 2000, height: 2000)), "automatic scan budget")
    check(!AutomaticScan.allows(CGSize(width: 2000, height: 2001)), "over budget is manual only")
    let reader = BarcodeReader.shared
    let startCPU = clock()
    var times = [Double]()
    for _ in 0..<11 {
        let start = CACurrentMediaTime()
        let codes = try await reader.scan(mix)
        times.append(1000 * (CACurrentMediaTime() - start))
        check(codes.map(\.value) == [link, serial] && codes[0].qr && !codes[1].qr, "QR and Code 128 in reading order")
        check(codes[0].website?.absoluteString == link && codes[1].website == nil, "only web links offer opening")
    }
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print(
        "Barcode first / warm p50 ms", times[0], times.dropFirst().sorted()[4],
        "CPU ms for 11", Double(clock() - startCPU) * 1000 / Double(CLOCKS_PER_SEC), "RSS MiB", usage.ru_maxrss >> 20)
    for payload in [
        "file:///tmp/data", "javascript:alert(1)", "https://user@host.example", "snapin://example",
        "https://example.invalid\nmore",
    ] {
        check(
            ScannedCode(value: payload, qr: true, bounds: .zero).website == nil, "no external scheme or ambiguous URL")
    }
    let small = try await reader.scan(symbol(chinese, scale: 3))
    check(small.first?.value == chinese, "tight small Chinese QR")
    let width = CGFloat(symbol(chinese, scale: 3).width)
    check(
        abs(small[0].bounds.midX - width / 2) < 4 && abs(small[0].bounds.midY - width / 2) < 4,
        "tight code stays centered after padding")
    let long = sheet(6100, [(qr, 2970), (qr, 4150), (bar, 5600)])
    let split = try await reader.scan(long)
    check(split.map(\.value) == [link, link, serial], "different locations survive overlap merging")
    let blank = sheet(300, [])
    let empty = try await reader.scan(blank)
    check(empty.isEmpty, "blank barcode scan")
    guard !quietTests else { return }

    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("keep", forType: .string)
    let pin = Pin(image: mix, frame: CGRect(x: 300, y: 330, width: 380, height: 320), board: board, engine: .vision)
    defer { pin.close() }
    NSApp.activate()
    pin.makeKeyAndOrderFront(nil)
    func key(_ c: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = .command) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: pin.windowNumber, context: nil, characters: c,
            charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!
    }
    func results(_ stage: String, _ get: @autoclosure () -> ScanLens?, _ count: Int) async throws -> ScanLens {
        guard let lens = get() else {
            print("FAIL", stage, "missing scan lens")
            exit(1)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while lens.isScanning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        check(!lens.isScanning, "\(stage) timed out")
        check(get() === lens, "\(stage) lens dismissed or replaced")
        check(lens.codes.count == count, "\(stage) expected \(count) codes, found \(lens.codes.count)")
        return lens
    }
    let likely = try await reader.likelyCode(mix)
    let unlikely = try await reader.likelyCode(blank)
    let qrCandidate = try await reader.likelyCode(qr)
    let barCandidate = try await reader.likelyCode(bar)
    let textCandidate = try await reader.likelyCode(ordinary)
    check(qrCandidate && barCandidate && !textCandidate, "distinguish individual QR, barcode and text")
    check(likely && !unlikely, "automatic candidate gate")
    let auto = try await results("automatic pin", pin.lens, 2)
    check(!auto.active && auto.hitTest(CGPoint(x: 10, y: 10)) == nil, "automatic hint allows normal gestures")
    await inspect(pin, "lens-auto")
    let badge = auto.subviews.compactMap { $0 as? NSButton }.first!
    let center = badge.convert(CGPoint(x: 13, y: 13), to: nil)
    check(pin.contentView?.hitTest(center) === badge, "pin code badge can be clicked")
    badge.performClick(nil)
    check(auto.active && auto.selected?.value == link, "tap code to focus")
    check(board.string(forType: .string) == "keep", "no automatic copy")
    await inspect(pin, "lens-focus")
    let strip = pin.childWindows!.first { !($0 is PinShadow) && !$0.ignoresMouseEvents }!
    await inspect(strip, "lens-strip")
    func button(_ title: String) -> NSButton? {
        strip.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == title }
    }
    check(button(L10n.openWebsite) != nil, "link offers opening")
    let collapsedHeight = strip.frame.height
    check(collapsedHeight == 36, "compact action strip")
    button(L10n.showCode)?.performClick(nil)
    let details = strip.contentView?.subviews.compactMap { $0 as? NSScrollView }.first
    check(strip.frame.height > collapsedHeight && strip.frame.height < 100 &&
          (details?.documentView as? NSTextView)?.string == link, "short code expands to its selectable text")
    await inspect(strip, "lens-detail")
    button(L10n.hideCode)?.performClick(nil)
    let box = auto.box(0)
    check(abs(box.midX - 190) < 4 && abs(box.midY - (320 - 25 - CGFloat(qr.height) / 4)) < 5, "retina origin")
    pin.setZoom(1.5)
    check(abs(auto.box(0).midX - 285) < 4 && abs(auto.box(0).width / box.width - 1.5) < 0.02, "lens follows zoom")
    check(auto.handle(key("", 48, [])) && auto.selected?.value == serial, "tab selects next code")
    check(button(L10n.openWebsite) == nil, "serial cannot open browser")
    check(badge.superview === auto && !badge.isHidden, "reuse badge when changing codes")
    auto.refreshLanguage()
    check(
        badge.superview === auto && auto.selected?.value == serial,
        "relocalize without recreating markers or changing selection")
    check(pin.performKeyEquivalent(with: key("c", 8)) && board.string(forType: .string) == serial, "copy selected code")
    check(pin.lens == nil && pin.isVisible && strip.parent == nil, "copy keeps pin, dismisses controls")
    UserDefaults.standard.set(true, forKey: "disableAutoScan")
    check(pin.performKeyEquivalent(with: key("b", 11)), "manual scan with automatic suggestions disabled")
    let manual = try await results("manual pin", pin.lens, 2)
    manual.copy(all: true)
    check(board.string(forType: .string) == link + "\n" + serial, "copy all")
    _ = pin.performKeyEquivalent(with: key("b", 11))
    pin.sendEvent(key("", 53, []))
    check(pin.lens == nil && pin.isVisible, "escape cancels in flight without closing pin")
    let recovery = ScanLens(host: pin.picture, area: pin.picture.bounds, automatic: false, board: board)
    var attempts = 0
    recovery.start {
        attempts += 1
        if attempts == 1 { throw WindowSource.Failure.changed }
        return mix
    }
    _ = try await results("failed scan", recovery, 0)
    let recoveryBar = pin.childWindows?.compactMap { $0 as? ScanStrip }.first
    let retry = recoveryBar?.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == L10n.retry }
    check(retry != nil, "manual scan failure offers retry")
    retry?.performClick(nil)
    recovery.retry()
    _ = try await results("retry scan", recovery, 2)
    check(attempts == 2 && recovery.selected != nil, "retry once without replacing the lens")
    recovery.dismiss()
    let frame = CGRect(x: 110, y: 120, width: 380, height: 320)
    UserDefaults.standard.removeObject(forKey: "disableAutoScan")
    let panel = KeyPanel(frame)
    defer { panel.close() }
    var finished = false
    let view = SelectionView(frame, image: mix) { _, _ in finished = true }
    panel.contentView = view
    view.configure(.area, candidates: [], precise: true)
    panel.makeKeyAndOrderFront(nil)
    view.placeSize(CGSize(width: 760, height: 640))
    let hints = try await results("automatic selection", view.lens, 2)
    check(!hints.active, "nonintrusive hints in capture")
    view.keyDown(with: key("b", 11))
    check(view.lens?.active == true && !finished, "scan retains selection")
    await inspect(panel, "lens-capture")
    view.keyDown(with: key("", 53, []))
    check(view.lens == nil && view.selection.size == frame.size && !finished, "escape returns to tools")
    view.keyDown(with: key("b", 11))
    view.cancelDetection()
    try await Task.sleep(for: .milliseconds(100))
    check(view.lens == nil && (panel.childWindows ?? []).isEmpty, "scan cancellation removes UI")
    let tall = Pin(image: long, frame: CGRect(x: 100, y: 100, width: 380, height: 3050), board: board, postpone: true)
    defer { tall.close() }
    tall.makeKeyAndOrderFront(nil)
    _ = tall.performKeyEquivalent(with: key("b", 11))
    let scrolling = try await results("manual long pin", tall.lens, 3)
    for i in [2, 0, 1] {
        scrolling.select(i)
        check(scrolling.bounds.intersects(scrolling.box(i)), "scroll code into view")
        let actual = scrolling.box(i)
        let expected = tall.picture.convert(
            topDown(split[i].bounds, height: 6100).applying(CGAffineTransform(scaleX: 0.5, y: 0.5)), to: scrolling)
        check(abs(actual.midY - expected.midY) < 1, "long pin focus matches original image")
    }
    scrolling.copy(all: true)
    check(board.string(forType: .string) == link + "\n" + serial, "copy all keeps distinct payloads")
    print("Inline QR, Code 128, zoom, copy, escape, automatic hints and capture PASS")
}
