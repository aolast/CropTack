import AppKit

struct OCRSpeedTest: Codable {
    struct Timing: Codable {
        let first: Double
        let repeated: Double

        // Estimate a short run of four screenshots, smoothing out individual delays.
        var cost: Double { first + 3 * repeated }
        var description: String {
            let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
            return L10n.ocrTimes(first.formatted(format), repeated.formatted(format))
        }
    }

    struct Configuration: Codable, Equatable {
        let system: String
        let app: String?
        let cpu: Int?
        let mlx: Int?

        init(store: OCRStore = .standard) {
            self.init(cpu: store.installed(.onnx), mlx: store.installed(.mlx))
        }

        init(cpu: Int?, mlx: Int?) {
            let version = ProcessInfo.processInfo.operatingSystemVersion
            system = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
            app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
            self.cpu = cpu
            self.mlx = mlx
        }

        func includes(_ engine: Engine) -> Bool {
            switch engine {
            case .vision: true
            case .paddle: cpu != nil
            case .mlx: mlx != nil
            }
        }
    }

    let configuration: Configuration
    let timings: [String: Timing]
    var recommended: Engine? {
        let candidates = Engine.allCases.compactMap { engine -> (Engine, Double)? in
            guard configuration.includes(engine), let timing = timings[engine.rawValue] else { return nil }
            return (engine, timing.cost)
        }
        guard candidates.count >= 2 else { return nil }
        return candidates.min { $0.1 < $1.1 }?.0
    }

    private static let key = "ocrSpeedTest"
    static func previous(in defaults: UserDefaults = .standard, store: OCRStore = .standard) -> Self? {
        guard let data = defaults.data(forKey: key),
              let result = try? JSONDecoder().decode(Self.self, from: data),
              result.configuration == Configuration(store: store) else { return nil }
        return result
    }

    func save(in defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    @MainActor
    static func run(configuration: Configuration, reader: Reader = .shared,
                    progress: (Engine, [String: Timing]) -> Void) async throws -> Self {
        var timings = [String: Timing]()
        let lines = [L10n.ocrSampleEnglish, L10n.ocrSampleChinese]
        guard let g = rgbaContext(960, 280) else { throw Paddle.Failure.image }
        g.setFillColor(gray: 1, alpha: 1)
        g.fill(CGRect(x: 0, y: 0, width: 960, height: 280))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: 40, y: 156 - i * 120),
                withAttributes: [.font: NSFont.systemFont(ofSize: 68), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = g.makeImage() else { throw Paddle.Failure.image }
        let expected = lines.joined().filter { !$0.isWhitespace }
        for engine in Engine.allCases where configuration.includes(engine) {
            try Task.checkCancellation()
            progress(engine, timings)
            timings[engine.rawValue] = try? await reader.measure(engine, image: image, expected: expected)
        }
        try Task.checkCancellation()
        return Self(configuration: configuration, timings: timings)
    }
}

extension Reader {
    // Keep each engine's four passes together on the normal serial OCR queue.
    // Calling recognize directly prevents a Vision fallback from winning for another engine.
    fileprivate func measure(_ engine: Engine, image: CGImage, expected: String) throws -> OCRSpeedTest.Timing {
        try Task.checkCancellation()
        unload()
        defer { unload() }
        var times = [Double]()
        for _ in 0..<4 {
            try Task.checkCancellation()
            let start = CACurrentMediaTime()
            let result = try recognize(image, size: CGSize(width: 480, height: 140), engine: engine)
            times.append((CACurrentMediaTime() - start) * 1000)
            guard result.all.filter({ !$0.isWhitespace }) == expected else { throw Paddle.Failure.prediction }
        }
        return .init(first: times[0], repeated: times.dropFirst().sorted()[1])
    }
}
