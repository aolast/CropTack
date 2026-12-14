import AppKit
import ImageIO

private func usageOf(_ pid: pid_t) -> rusage_info_v4 {
    var usage = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
        }
    }
    precondition(status == 0)
    return usage
}

private func memoryMiB(_ pid: pid_t? = nil) -> (current: Int, peak: Int) {
    let parent = usageOf(getpid())
    let worker = pid.map(usageOf)
    // Sum of process peaks is an upper bound, not a simultaneous physical peak.
    return (Int((parent.ri_phys_footprint + (worker?.ri_phys_footprint ?? 0)) >> 20),
            Int((parent.ri_lifetime_max_phys_footprint + (worker?.ri_lifetime_max_phys_footprint ?? 0)) >> 20))
}

private func cpuMs(_ pid: pid_t?) -> Double {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    let processes = [getpid()] + (pid.map { [$0] } ?? [])
    return processes.reduce(0.0) { sum, process in
        let stats = usageOf(process)
        return sum + Double(stats.ri_user_time + stats.ri_system_time) * Double(info.numer) / Double(info.denom) / 1e6
    }
}

// Invoke in separate processes for each engine. Uses Reader directly so a
// silent fallback to Vision cannot turn a broken MLX build into a passing run.
@MainActor
func nativeBenchmark(engine: Engine, image: CGImage, dense: Bool) async throws {
    let args = CommandLine.arguments
    let varied = args.contains("vary")
    var samples = [image]
    let line = "Snapin 文字识别测试 0123456789 · Select and copy text in screenshots."
    var expected = dense ? Array(repeating: line, count: 12).joined(separator: "\n") : "Snapin Hello World\n截图文字测试"
    if let index = args.firstIndex(of: "--image") {
        let path = URL(fileURLWithPath: args[index + 1])
        let source = CGImageSourceCreateWithURL(path as CFURL, nil)!
        samples = [CGImageSourceCreateImageAtIndex(source, 0, nil)!]
        expected = args[index + 2]
    } else if varied {
        // Vary both dimensions and glyph scale without reading the desktop.
        samples = (0..<24).map { i in
            let w = 640 + 32 * (i % 11), h = 288 + 32 * (i % 7)
            let g = rgbaContext(w, h)!
            g.setFillColor(gray: 1, alpha: 1)
            g.fill(CGRect(x: 0, y: 0, width: w, height: h))
            let target = w - 12 * (i % 4)
            g.draw(image, in: CGRect(x: 0, y: 0, width: target, height: target * image.height / image.width))
            return g.makeImage()!
        }
    }
    let baseline = memoryMiB()
    var pid: pid_t?
    for pass in 0..<(varied ? 3 : 1) {
        var walls = [Double](), cpu = [Double]()
        for i in 0..<(varied ? samples.count : 23) {
            let sample = samples[i % samples.count]
            let size = CGSize(width: sample.width / 2, height: sample.height / 2)
            let startCPU = cpuMs(pid), begin = CACurrentMediaTime()
            let result = try await Reader.shared.recognize(sample, size: size, engine: engine)
            let elapsed = (CACurrentMediaTime() - begin) * 1000
            if pid == nil && engine != .vision {
                pid = await Reader.shared.workerPID
                check(pid != nil, "OCR worker must be active")
            }
            let used = cpuMs(pid) - startCPU
            check(result.all == expected, "native OCR mismatch at sample \(i) | \(result.all.prefix(90))")
            if i == 0 { print(engine.rawValue, "first ms", elapsed, "baseline MiB", baseline.current) }
            if i >= 2 || varied { walls.append(elapsed); cpu.append(used) }
        }
        let sorted = walls.sorted()
        print("pass", pass, "count", sorted.count, "p50 p95 max CPU ms",
              sorted[sorted.count/2], sorted[Int(0.95*Double(sorted.count-1))], sorted.last!,
              cpu.sorted()[cpu.count/2], "MiB", memoryMiB(pid))
    }
    await Reader.shared.unload()
    try await Task.sleep(for: .milliseconds(250))
    if let pid { check(kill(pid, 0) == -1 && errno == ESRCH, "worker released on idle") }
    print("unloaded MiB", memoryMiB())
}

@MainActor
func testMLXRows() async throws {
    let g = rgbaContext(900, 460)!
    g.setFillColor(gray: 1, alpha: 1)
    g.fill(CGRect(x: 0, y: 0, width: g.width, height: g.height))
    let blank = g.makeImage()!
    let size = CGSize(width: 450, height: 230)
    let rows = ["Snapin 123456", "Select and copy text", "Snapin 654321", "文字识别测试",
                "Snapin 456789", "Snapin 987654", "Snapin 345678"]
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
    for (i, text) in rows.enumerated() {
        (text as NSString).draw(at: CGPoint(x: 24, y: 385 - i * 60),
                                withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 34, weight: .regular),
                                                 .foregroundColor: NSColor.black])
    }
    NSGraphicsContext.restoreGraphicsState()
    let result = try await Reader.shared.recognize(g.makeImage()!, size: size, engine: .mlx)
    check(result.all == rows.joined(separator: "\n"), "MLX mixed width order: \(result.all)")
    let worker = await Reader.shared.workerPID
    let empty = try await Reader.shared.recognize(blank, size: size, engine: .mlx)
    let reused = await Reader.shared.workerPID
    check(worker != nil && reused == worker && empty.lines.isEmpty, "reuse worker without stale text")
    await Reader.shared.unload()
    print("Native MLX mixed widths, batching, order and blank frame PASS")
}

@MainActor
func testMLXIdle(_ image: CGImage, size: CGSize) async throws {
    let initial = memoryMiB()
    let first = try await Reader.shared.recognize(image, size: size, engine: .mlx)
    guard let pid = await Reader.shared.workerPID else { throw Paddle.Failure.model }
    print("MLX before", initial, "active", memoryMiB(pid))
    try await Task.sleep(for: .seconds(2))
    print("MLX cache trimmed", memoryMiB(pid))
    try await Task.sleep(for: .seconds(11))
    check(await Reader.shared.workerPID == nil, "MLX idle unload")
    check(kill(pid, 0) == -1 && errno == ESRCH, "idle helper exited")
    print("MLX idle", memoryMiB())
    let next = try await Reader.shared.recognize(image, size: size, engine: .mlx)
    check(first.all == next.all && next.lines.count == 2, "restart after eviction")
    await Reader.shared.unload()
    print("Native MLX idle eviction and restart PASS")
}
