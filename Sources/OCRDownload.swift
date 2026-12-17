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

    // A versioned GitHub release redirects once to a time-limited asset URL.
    // Other HTTPS sources must still serve their own files directly.
    static func allowsRedirect(from source: URL, to asset: URL) -> Bool {
        guard source.absoluteString.hasPrefix("https://github.com/aolast/CropTack/releases/download/v"),
              source.query == nil, source.fragment == nil,
              asset.fragment == nil,
              asset.absoluteString.hasPrefix("https://release-assets.githubusercontent.com/github-production-release-asset/1495987929/")
        else { return false }
        let path = asset.pathComponents
        return path.count == 4 && UUID(uuidString:path[3]) != nil
    }

    private final class Limit: NSObject, URLSessionDownloadDelegate {
        let result = AsyncThrowingStream<URL, Error>.makeStream()
        let bytes: Int64
        let source: URL
        let progress: Progress?
        init(_ count: Int, source: URL, progress: Progress?) {
            bytes = Int64(count)
            self.source = source
            self.progress = progress
        }
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard response.statusCode == 302, response.url == source, let asset = request.url,
                  OCRDownload.allowsRedirect(from:source,to:asset) else { completionHandler(nil); return }
            completionHandler(URLRequest(url:asset))
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > bytes || totalBytesExpectedToWrite > bytes { downloadTask.cancel(); return }
            progress?.completedUnitCount = totalBytesWritten
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200,
                  let final = response.url, final == source || OCRDownload.allowsRedirect(from:source,to:final),
                  let count = try? location.resourceValues(forKeys:[.fileSizeKey]).fileSize, count <= bytes else {
                result.continuation.finish(throwing:OCRStore.Failure.invalid)
                return
            }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                try FileManager.default.moveItem(at:location,to:file)
                if case .terminated = result.continuation.yield(file) {
                    try? FileManager.default.removeItem(at:file)
                }
            } catch { result.continuation.finish(throwing:error) }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            result.continuation.finish(throwing:error)
        }
    }

    // Completion-handler downloads bypass the delegate's incremental byte limit.
    static func fetch(_ url: URL, configuration: URLSessionConfiguration, limit: Int, progress: Progress? = nil) async throws -> URL {
        let delegate = Limit(limit,source:url,progress:progress)
        let session = URLSession(configuration:configuration,delegate:delegate,delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        session.downloadTask(with:url).resume()
        for try await file in delegate.result.stream { return file }
        throw OCRStore.Failure.invalid
    }

    func install(_ engine: Engine, reader: Reader = .shared, configuration: URLSessionConfiguration = .ephemeral,
                 progress: Progress? = nil) async throws {
        guard let pack = engine.pack else { throw OCRStore.Failure.invalid }
        let index = try await Self.fetch(base.appendingPathComponent(pack.filename + ".json"),configuration:configuration,limit:4096)
        defer { try? FileManager.default.removeItem(at:index) }
        let manifest = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:index))
        guard manifest.build > (await reader.verifiedBuild(pack) ?? 0) else { throw OCRStore.Failure.notNewer }
        guard (1...OCRStore.maxBytes).contains(manifest.bytes), manifest.sha256.count == 64 else { throw OCRStore.Failure.invalid }
        progress?.totalUnitCount = Int64(manifest.bytes)
        let archive = try await Self.fetch(base.appendingPathComponent(pack.filename + ".snapocr"),
                                           configuration:configuration,limit:manifest.bytes,progress:progress)
        progress?.completedUnitCount = Int64(manifest.bytes)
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
