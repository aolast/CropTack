import AppKit

@MainActor
func testOCRSpeed(hasVision: Bool) async throws {
    let config = OCRSpeedTest.Configuration(cpu: 1, mlx: 1)
    let sample = OCRSpeedTest(configuration: config, timings: [
        "vision": .init(first: 120, repeated: 30),
        "paddle": .init(first: 55, repeated: 90),
        "mlx": .init(first: 80, repeated: 15)
    ])
    check(sample.recommended == .mlx, "compare first time plus three repeated times")
    let cold = OCRSpeedTest(configuration: config, timings: [
        "vision": .init(first: 120, repeated: 30), "mlx": .init(first: 400, repeated: 10)
    ])
    check(cold.recommended == .vision, "include startup cost")
    let single = OCRSpeedTest(configuration: .init(cpu: nil, mlx: nil), timings: sample.timings)
    check(single.recommended == nil, "never recommend without a comparison")
    let suite = "OCRSpeedTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("paddle", forKey: "ocrEngine")
    let store = OCRStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
                         app: Bundle.main.bundleURL)
    single.save(in: defaults)
    check(OCRSpeedTest.previous(in: defaults, store: store)?.timings["vision"]?.first == 120, "restore test")
    sample.save(in: defaults)
    check(OCRSpeedTest.previous(in: defaults, store: store) == nil, "ignore obsolete component results")
    check(defaults.string(forKey: "ocrEngine") == "paddle", "test leaves the current choice intact")
    let cancelled = Task {
        try await OCRSpeedTest.run(configuration: config) { _,_ in check(false, "cancel before starting") }
    }
    cancelled.cancel()
    do { _ = try await cancelled.value; check(false, "no cancelled result") } catch is CancellationError {}
    var progress = [Engine]()
    let result = try await OCRSpeedTest.run(configuration: config) { engine,_ in progress.append(engine) }
    check(progress == Engine.allCases, "all installed engines tested once")
    for engine in Engine.allCases where engine != .vision || hasVision {
        check(result.timings[engine.rawValue] != nil, "test sample recognized by \(engine)")
    }
    check(result.recommended != nil, "recommend only successful engines")
    check(await Reader.shared.workerPID == nil, "release test workers")
    print("OCR speed test PASS", result.timings)
}
