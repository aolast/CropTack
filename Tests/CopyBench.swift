// One process per case. Use a private pasteboard and synthetic images only.
import AppKit
import ImageIO
import UniformTypeIdentifiers

private enum Writer: String {
    case appkit, imageio, reserved

    @MainActor func copy(_ image: CGImage, to board: NSPasteboard) {
        if self == .reserved { copyImage(image, to: board); return }
        board.clearContents()
        if self == .appkit {
            // Mirror copyImage in Sources/Transfer.swift at 140475a.
            precondition(board.writeObjects([NSImage(cgImage: image, size: .zero)]))
            return
        }
        let bytes = NSMutableData()
        let target = CGImageDestinationCreateWithData(bytes, UTType.tiff.identifier as CFString, 1, nil)!
        let options = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]]
        CGImageDestinationAddImage(target, image, options as CFDictionary)
        precondition(CGImageDestinationFinalize(target))
        precondition(board.setData(bytes as Data, forType: .tiff))
    }
}

private let frame = CGRect(x: 0, y: 0, width: 3840, height: 2160)
private func context(opaque: Bool = false) -> CGContext {
    let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
    return CGContext(data: nil, width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8,
                     bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)!
}

@MainActor private func sample() -> CGImage {
    let g = context()
    g.setFillColor(gray: 1, alpha: 1)
    g.fill(frame)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
    let line = String(repeating: "Snapin 文字识别测试 0123456789 · Select and copy text in screenshots.   ", count: 3)
    for i in 0..<42 {
        (line as NSString).draw(at: CGPoint(x: 24, y: 20 + i * 50),
                               withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black])
    }
    return g.makeImage()!
}

private func memory(_ label: String) {
    var usage = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
    }
    precondition(status == 0)
    print(label, "footprint / peak MiB", usage.ri_phys_footprint >> 20, usage.ri_lifetime_max_phys_footprint >> 20)
}

@MainActor private func measure(_ writer: Writer, opaque: Bool) async {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let source = sample()
    print(writer.rawValue, opaque ? "opaque" : "alpha")
    memory("start")
    var walls = [Double](), cpus = [Double]()
    func input(_ index: Int) -> CGImage {
        let g = context(opaque: opaque)
        g.draw(source, in: frame)
        if !opaque {
            g.clear(CGRect(x: 0, y: 0, width: 128, height: 128))
            g.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
            g.fillEllipse(in: CGRect(x: 20, y: 20, width: 80, height: 80))
        }
        g.setFillColor(gray: 0, alpha: 1)
        g.fill(CGRect(x: 0, y: 0, width: index, height: 20))
        return g.makeImage()!
    }
    for i in 1...21 {
        autoreleasepool {
            let image = input(i)
            let start = CACurrentMediaTime(), ticks = clock()
            writer.copy(image, to: board)
            walls.append((CACurrentMediaTime() - start) * 1000)
            cpus.append(Double(clock() - ticks) * 1000 / Double(CLOCKS_PER_SEC))
        }
        try? await Task.sleep(for: .milliseconds(30))
        if [1, 10, 21].contains(i) { memory(String(i)) }
    }
    for (name, values) in [("wall", walls), ("CPU", cpus)] {
        let warm = values.dropFirst().sorted()
        print(name, String(format: "first / p50 / p95 ms %.2f %.2f %.2f", values[0], warm[9], warm[18]))
    }
    // Decode only after collecting the last memory sample.
    let data = board.data(forType: .tiff)!
    let result = NSBitmapImageRep(data: data)!.cgImage!
    let a = context(), b = context()
    precondition(result.width == a.width && result.height == a.height)
    a.draw(input(21), in: frame)
    b.draw(result, in: frame)
    precondition(memcmp(a.data!, b.data!, a.bytesPerRow * a.height) == 0, "TIFF pixels changed")
    print("TIFF bytes", data.count, "pixel check PASS")
}

@MainActor func measureClipboard() async {
    let args = CommandLine.arguments
    guard args.count == 4, let writer = Writer(rawValue: args[2]), ["opaque", "alpha"].contains(args[3]) else {
        print("Usage: check copy-perf appkit|imageio|reserved opaque|alpha")
        exit(2)
    }
    await measure(writer, opaque: args[3] == "opaque")
}

@MainActor func testClipboardImages() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    for (space, alpha, expected) in [(CGColorSpace.sRGB, CGImageAlphaInfo.noneSkipLast, true),
                                     (CGColorSpace.sRGB, .premultipliedLast, true),
                                     (CGColorSpace.displayP3, .premultipliedLast, false)] {
        let g = CGContext(data: nil, width: 57, height: 91, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: space)!, bitmapInfo: alpha.rawValue)!
        g.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        g.fill(CGRect(x: 0, y: 0, width: 57, height: 91))
        if alpha == .premultipliedLast { g.clear(CGRect(x: 1, y: 2, width: 40, height: 70)) }
        g.setFillColor(red: 0, green: 0, blue: 1, alpha: 0.5)
        g.fill(CGRect(x: 10, y: 10, width: 16, height: 32))
        let image = g.makeImage()!
        check((clipboardTIFF(image) != nil) == expected, "TIFF fast path for 8-bit sRGB only")
        board.clearContents()
        board.setString("previous", forType: .string)
        copyImage(image, to: board)
        guard let pasted = NSImage(pasteboard: board),
              let result = pasted.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { check(false, "read copied image with AppKit"); return }
        check(board.string(forType: .string) == nil && pasted.size == CGSize(width: 57, height: 91),
              "replace clipboard contents and preserve logical dimensions")
        check(pixelsEqual(result, image), "paste preserves colors, transparency and dimensions")
    }
}
