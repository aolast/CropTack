import Foundation
import Security
import zlib

enum OCRPack: String, CaseIterable, Sendable {
    case mlx = "MLX", onnx = "ONNX"

    var filename: String { "CropTack-" + rawValue }
    var executable: String { self == .mlx ? "SnapinOCR" : "SnapinORT" }
    var library: String { self == .mlx ? "libmlx.dylib" : "libonnxruntime.1.22.0.dylib" }
    var engine: Engine { self == .mlx ? .mlx : .paddle }

    // The archive contains lengths and data only. Never accept a path, link,
    // permission or optional executable from a download.
    var files: [String] {
        let shared = ["dict.txt","LICENSE","PaddleOCR-LICENSE.txt"]
        let models = self == .mlx ? ["mlx.metallib","pp-mlx.bin"] : ["det.onnx","rec.onnx","ThirdPartyNotices.txt"]
        return (["Info.plist","MacOS/" + executable,"Frameworks/" + library,"_CodeSignature/CodeResources"] +
                (shared + models).map { "Resources/" + $0 }).sorted()
    }
}

extension Engine {
    var pack: OCRPack? {
        switch self {
        case .vision: nil
        case .mlx: .mlx
        case .paddle, .coreml: .onnx
        }
    }
}

struct OCRStore: Sendable {
    enum Failure: Error { case invalid, incompatible, notNewer, unavailable }
    static let standard = OCRStore(root:LocalUpdate.folder.deletingLastPathComponent().appendingPathComponent("OCR/v1"),
                                   app:Bundle.main.bundleURL)
    let root: URL
    let app: URL
    private let identifier: String?

    init(root: URL, app: URL) {
        self.root = root
        self.app = app
        identifier = Bundle(url: app)?.bundleIdentifier
    }
    static let maxBytes = 256 * 1024 * 1024

    func location(_ pack: OCRPack) -> URL { root.appendingPathComponent(pack.rawValue + ".bundle") }

    private func version(_ pack: OCRPack, at bundle: URL) throws -> Int {
        let data = try Data(contentsOf:bundle.appendingPathComponent("Contents/Info.plist"))
        guard let identifier, !identifier.isEmpty,
              let info = try PropertyListSerialization.propertyList(from:data, format:nil) as? [String:Any],
              info["CFBundleIdentifier"] as? String == identifier + ".ocr." + pack.rawValue.lowercased(),
              info["CFBundleExecutable"] as? String == pack.executable,
              let build = Int(info["CFBundleVersion"] as? String ?? ""), build > 0 else { throw Failure.invalid }
        guard info["SnapinOCRProtocol"] as? Int == 1 else { throw Failure.incompatible }
        return build
    }

    // Lightweight inventory only. Never authorize execution from Info.plist.
    func installed(_ pack: OCRPack) -> Int? { try? version(pack,at:location(pack)) }

    private func signer(_ url: URL) throws -> Data {
        let code = try SignedCode.checked(url)
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue:kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code,flags,&info) == errSecSuccess,
              let chain = (info as? [String:Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = chain.first else { throw Failure.invalid }
        return SecCertificateCopyData(leaf) as Data
    }

    func verify(_ pack: OCRPack, at bundle: URL) throws -> Int {
        let contents = bundle.appendingPathComponent("Contents")
        let expected = try signer(app)
        guard try signer(bundle) == expected,
              try signer(contents.appendingPathComponent("Frameworks/" + pack.library)) == expected
        else { throw Failure.invalid }
        for file in pack.files {
            let values = try contents.appendingPathComponent(file).resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.invalid }
        }
        return try version(pack,at:bundle)
    }

    private func unpack(_ archive: URL, pack: OCRPack, to destination: URL) throws {
        let values = try archive.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= Self.maxBytes,
              let stream = gzopen(archive.path,"rb") else { throw Failure.invalid }
        defer { gzclose(stream) }
        var buffer = [UInt8](repeating:0,count:65536)
        func read(_ count: Int) throws {
            guard gzread(stream,&buffer,UInt32(count)) == count else { throw Failure.invalid }
        }
        try read(8)
        guard buffer.prefix(8).elementsEqual("SNAPOCR1".utf8) else { throw Failure.invalid }
        let fm = FileManager.default
        let contents = destination.appendingPathComponent("Contents")
        var remaining = Self.maxBytes
        for path in pack.files {
            try read(4)
            var count = buffer.prefix(4).reduce(0) { $0*256 + Int($1) }
            guard count > 0, count <= remaining else { throw Failure.invalid }
            remaining -= count
            let file = contents.appendingPathComponent(path)
            try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            let mode = path.hasPrefix("MacOS/") ? 0o700 : 0o600
            guard fm.createFile(atPath:file.path,contents:nil,attributes:[.posixPermissions:mode]) else { throw Failure.invalid }
            let handle = try FileHandle(forWritingTo:file)
            defer { try? handle.close() }
            while count > 0 {
                try Task.checkCancellation()
                let n = min(count,buffer.count)
                try read(n)
                try handle.write(contentsOf:buffer.prefix(n))
                count -= n
            }
        }
        guard gzread(stream,&buffer,1) == 0, gzeof(stream) != 0 else { throw Failure.invalid }
    }

    // Stage on the destination volume. A bad download never replaces a worker.
    func stage(_ archive: URL, pack: OCRPack, expectedBuild: Int? = nil) throws -> URL {
        let fm = FileManager.default
        let candidate = root.appendingPathComponent(".incoming-" + UUID().uuidString + ".bundle")
        try fm.createDirectory(at:candidate,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        do {
            try unpack(archive,pack:pack,to:candidate)
            let build = try verify(pack,at:candidate)
            guard expectedBuild == nil || build == expectedBuild else { throw Failure.invalid }
            try checkUpgrade(build,pack:pack)
            return candidate
        } catch {
            try? fm.removeItem(at:candidate)
            throw error
        }
    }

    // A damaged pack or a certificate change can be repaired at the same version.
    private func checkUpgrade(_ build: Int, pack: OCRPack) throws {
        guard let current = installed(pack) else { return }
        if build < current || (build == current && (try? verify(pack,at:location(pack))) != nil) {
            throw Failure.notNewer
        }
    }

    // Called on Reader, between jobs. Exercise the signed worker with a synthetic
    // frame before committing. The previous installation survives any failure.
    func activate(_ candidate: URL, for engine: Engine) throws {
        guard let pack = engine.pack else { throw Failure.invalid }
        let build = try version(pack,at:candidate)
        try checkUpgrade(build,pack:pack)
        let resources = candidate.appendingPathComponent("Contents/Resources")
        let worker = try Paddle(directory:resources,engine:engine)
        guard let g = rgbaContext(96,96) else { throw Failure.invalid }
        g.setFillColor(gray:1,alpha:1)
        g.fill(CGRect(x:0,y:0,width:96,height:96))
        guard let image = g.makeImage() else { throw Failure.invalid }
        _ = try worker.recognize(image,size:CGSize(width:96,height:96))
        try Task.checkCancellation()
        let target = location(pack)
        if FileManager.default.fileExists(atPath:target.path) {
            try LocalUpdate.swap(candidate,target)
        } else {
            try FileManager.default.moveItem(at:candidate,to:target)
        }
    }
}
