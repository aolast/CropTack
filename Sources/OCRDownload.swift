import Foundation
import CryptoKit

/// Only used on an explicit install/update action. No screen or clipboard data.
struct OCRDownload: Sendable {
    struct Manifest: Decodable {
        let build: Int
        let bytes: Int
        let sha256: String
    }

    let base: URL
    init?(_ address: String?) {
        guard let address, let url = URL(string:address), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        base = url
    }

    static var configured: Self? { Self(Bundle.main.object(forInfoDictionaryKey:"CropTackOCRBaseURL") as? String) }

    private final class Limit: NSObject, URLSessionDownloadDelegate {
        let bytes: Int64
        init(_ count: Int) { bytes = Int64(count) }
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > bytes || totalBytesExpectedToWrite > bytes { downloadTask.cancel() }
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}
    }

    func install(_ engine: Engine, reader: Reader = .shared, configuration: URLSessionConfiguration = .ephemeral) async throws {
        guard let pack = engine.pack else { throw OCRStore.Failure.invalid }
        let session = URLSession(configuration:configuration)
        defer { session.invalidateAndCancel() }
        func fetch(_ ext: String, limit: Int) async throws -> URL {
            let url = base.appendingPathComponent(pack.filename + ext)
            let (file,response) = try await session.download(for:URLRequest(url:url),delegate:Limit(limit))
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == url,
                  let count = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, count <= limit else {
                try? FileManager.default.removeItem(at:file)
                throw OCRStore.Failure.invalid
            }
            return file
        }
        let index = try await fetch(".json",limit:4096)
        defer { try? FileManager.default.removeItem(at:index) }
        let manifest = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:index))
        guard manifest.build > (await reader.verifiedBuild(pack) ?? 0) else { throw OCRStore.Failure.notNewer }
        guard (1...OCRStore.maxBytes).contains(manifest.bytes), manifest.sha256.count == 64 else { throw OCRStore.Failure.invalid }
        let archive = try await fetch(".snapocr",limit:manifest.bytes)
        defer { try? FileManager.default.removeItem(at:archive) }
        try Self.check(archive,against:manifest)
        try await reader.install(archive,for:engine,expectedBuild:manifest.build)
    }

    static func check(_ file: URL, against manifest: Manifest) throws {
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        var digest = SHA256(), size = 0
        while let block = try handle.read(upToCount:256*1024), !block.isEmpty {
            size += block.count
            guard size <= manifest.bytes else { throw OCRStore.Failure.invalid }
            digest.update(data:block)
        }
        let hex = digest.finalize().map { String(format:"%02x",$0) }.joined()
        guard size == manifest.bytes, hex == manifest.sha256 else { throw OCRStore.Failure.invalid }
    }
}
