import AppKit

// Exercise the actual download code with fixture responses only. No network.
private final class PackFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.host == "example.invalid", url.scheme == "https",
              url.path.hasPrefix("/ocr/CropTack-") else {
            client?.urlProtocol(self,didFailWithError:URLError(.badURL))
            return
        }
        do {
            let path = URL(fileURLWithPath:CommandLine.arguments[4]).appendingPathComponent(url.lastPathComponent)
            let data = try Data(contentsOf:path,options:.mappedIfSafe)
            let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,
                                           headerFields:["Content-Length":String(data.count)])!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self,didFailWithError:error) }
    }
}

@MainActor
func testOCRPacks(_ sample: CGImage, size: CGSize, install: Bool) async throws {
    let app = URL(fileURLWithPath:CommandLine.arguments[2])
    let packages = URL(fileURLWithPath:CommandLine.arguments[3])
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("snapin-ocr-" + UUID().uuidString)
    let updates = LocalUpdate.folder(for: Bundle(url: app)?.bundleIdentifier)
    let components = updates.deletingLastPathComponent().appendingPathComponent("OCR/v1")
    let store = OCRStore(root:install ? components : temporary,app:app)
    defer { if !install { try? FileManager.default.removeItem(at:temporary) } }
    let reader = Reader(store:store)
    func recognize(_ engine: Engine) async throws {
        let start = CACurrentMediaTime()
        let result = try await reader.recognize(sample,size:size,engine:engine)
        check(result.all.contains("Snapin") && result.all.contains("截图"), "signed worker bilingual recognition")
        print("isolated",engine.rawValue,"first ms",(CACurrentMediaTime()-start)*1000)
    }
    if install {
        let path = packages.appendingPathComponent("CropTack-MLX.snapocr")
        try await reader.install(path,for:.mlx)
        try await recognize(.mlx)
        await reader.unload()
        print("Installed and verified MLX",store.location(.mlx).path)
        return
    }
    check(OCRDownload("http://example.invalid") == nil && OCRDownload("https://example.invalid/ocr") != nil,
          "HTTPS-only component source")
    let origin = URL(string:"https://github.com/aolast/CropTack/releases/download/v1.2.3/CropTack-MLX.json")!
    let cdn = "https://release-assets.githubusercontent.com/github-production-release-asset/1495987929/" + UUID().uuidString
    let asset = URL(string:cdn+"?token=example")!
    check(OCRDownload.allowsRedirect(from:origin,to:asset), "GitHub release asset")
    for other in [asset, URL(string:"https://example.invalid/ocr/CropTack-MLX.json")!,
                  URL(string:"https://github.com/other/CropTack/releases/download/v1.2.3/CropTack-MLX.json")!] {
        check(!OCRDownload.allowsRedirect(from:other,to:asset), "reject other sources and second redirects")
    }
    for (match,replacement) in [("https:", "http:"), (".com/", ".com.example.org/"), (".com/", ".com:8443/"),
                                ("1495987929", "14959879290"), ("https://", "https://test@"), ("https://", "file://")] {
        let invalid = URL(string:cdn.replacingOccurrences(of:match,with:replacement))!
        check(!OCRDownload.allowsRedirect(from:origin,to:invalid), "reject unrelated asset")
    }
    let suite = "OCRPackTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    func checkMigration(to expected: Engine) {
        defaults.set("coreml", forKey: "ocrEngine")
        check(Engine.preferred(in: defaults, store: store) == expected, "migrate retired OCR engine")
        check(defaults.string(forKey: "ocrEngine") == expected.rawValue, "persist replacement")
    }
    checkMigration(to: .vision)
    let hasVision = try supportsVisionText(sample)
    if hasVision { try await recognize(.vision) }
    check(await reader.workerPID == nil,"Vision starts without a worker")
    do { try await recognize(.mlx); check(false,"missing worker") } catch {}
    for pack in OCRPack.allCases {
        let archive = packages.appendingPathComponent(pack.filename+".snapocr")
        let index = try Data(contentsOf:packages.appendingPathComponent(pack.filename+".json"))
        let manifest = try JSONDecoder().decode(OCRDownload.Manifest.self,from:index)
        try OCRDownload.check(archive,against:manifest)
        try await reader.install(archive,for:pack.engine,expectedBuild:manifest.build)
        try await recognize(pack.engine)
        check(await reader.workerPID != nil, "real subprocess ran")
        if pack == .onnx { checkMigration(to: .paddle) }
        defaults.set(pack.engine.rawValue, forKey: "ocrEngine")
        check(Engine.preferred(in: defaults, store: store) == pack.engine, "preserve installed engine")
        let before = await reader.workerPID
        do { try await reader.install(archive,for:pack.engine); check(false,"reject replay") }
        catch OCRStore.Failure.notNewer {}
        let bad = temporary.appendingPathComponent("invalid.snapocr")
        try Data("broken".utf8).write(to:bad)
        do { try await reader.install(bad,for:pack.engine); check(false,"reject truncation") } catch {}
        check(await reader.workerPID == before, "failed install leaves live worker intact")
        if CommandLine.arguments.count > 4 {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [PackFixture.self]
            let source = OCRDownload("https://example.invalid/ocr")!
            let url = source.base.appendingPathComponent(pack.filename+".json")
            do {
                let file = try await OCRDownload.fetch(url,configuration:config,limit:10)
                try? FileManager.default.removeItem(at:file)
                check(false,"reject oversized response")
            } catch {}
            let received = Progress(totalUnitCount:4096)
            let indexFile = try await OCRDownload.fetch(url,configuration:config,limit:4096,progress:received)
            defer { try? FileManager.default.removeItem(at:indexFile) }
            let size = try indexFile.resourceValues(forKeys:[.fileSizeKey]).fileSize!
            check(received.completedUnitCount == size,"download delegate reports actual bytes")
            let progress = Progress(totalUnitCount:-1)
            let first = Reader(store:OCRStore(root:temporary.appendingPathComponent("fresh"),app:app))
            try await source.install(pack.engine,reader:first,configuration:config,progress:progress)
            check(progress.totalUnitCount > 0 && progress.isFinished, "downloaded on first selection")
            check(await first.verifiedBuild(pack) != nil, "fresh downloaded component verified")
            await first.unload()
            do { try await source.install(pack.engine,reader:first,configuration:config); check(false,"no redownload") }
            catch OCRStore.Failure.notNewer {}
            try await source.install(pack.engine,reader:reader,configuration:config)
            print("Mock HTTPS download and signed activation",pack,"PASS")
            check(await reader.workerPID == nil, "release prior generation")
            try await recognize(pack.engine)
            check(await reader.workerPID != before,"hot worker replacement")
            do { try await reader.install(archive,for:pack.engine); check(false,"reject downgrade") }
            catch OCRStore.Failure.notNewer {}
        }
        await reader.unload()
        let dict = store.location(pack).appendingPathComponent("Contents/Resources/dict.txt")
        try Data("tampered".utf8).write(to:dict)
        do { _ = try store.verify(pack,at:store.location(pack)); check(false,"reject tampered dictionary") } catch {}
        let latest = CommandLine.arguments.count > 4 ? URL(fileURLWithPath:CommandLine.arguments[4]) : packages
        try await reader.install(latest.appendingPathComponent(pack.filename+".snapocr"),for:pack.engine)
        check(await reader.verifiedBuild(pack) != nil,"repair a damaged component")
        if hasVision { try await recognize(.vision) }
    }
    let speed = try await OCRSpeedTest.run(configuration: .init(store: store), reader: reader) { _,_ in }
    check(speed.timings["mlx"] != nil && speed.timings["paddle"] != nil, "signed OCR speed test")
    speed.save(in: defaults)
    check(OCRSpeedTest.previous(in: defaults, store: store)?.recommended != nil, "recommend installed engine")
    print("Signed speed test PASS", speed.timings)
    if hasVision { print("Vision without OCR components PASS") }
    print("Signed packs, hot reload, failed install, version and tamper checks PASS")
}
