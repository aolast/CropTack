import ProofCore
import Foundation

@_spi(Testing) public enum OpenAIResponses {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 600
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func generate(_ input: LLMRequest, apiKey: String) async throws -> String {
        let request = try request(input, apiKey: apiKey)
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LLMError.invalidResponse }
        return try text(data, status: http.statusCode)
    }

    public static func request(_ input: LLMRequest, apiKey: String) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        var content: [[String: String]] = []
        if let image = input.image {
            let url = "data:image/\(image.format.rawValue);base64,\(image.data.base64EncodedString())"
            content.append(["type": "input_image", "image_url": url])
        }
        content.append(["type": "input_text", "text": input.prompt])
        var body: [String: Any] = ["model": input.model, "input": [["role": "user", "content": content]],
                                   "max_output_tokens": input.maxOutputTokens, "store": false]
        body["instructions"] = input.instructions
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private struct Response: Decodable {
        struct Block: Decodable {
            let type: String
            let text: String?
        }
        struct Item: Decodable {
            let type: String
            let content: [Block]?
        }
        struct Details: Decodable { let reason: String }
        let status: String
        let incomplete_details: Details?
        let output: [Item]
    }

    public static func text(_ data: Data, status: Int) throws -> String {
        guard status == 200 else { throw LLMError.http(status) }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw LLMError.invalidResponse }
        if response.incomplete_details?.reason == "content_filter" { throw LLMError.refused }
        guard response.status == "completed" else { throw LLMError.incomplete }
        let content = response.output.filter { $0.type == "message" }.flatMap { $0.content ?? [] }
        if content.contains(where: { $0.type == "refusal" }) { throw LLMError.refused }
        let blocks = content.filter { $0.type == "output_text" }
        let parts = blocks.compactMap(\.text)
        guard !parts.isEmpty, parts.count == blocks.count else { throw LLMError.invalidResponse }
        return parts.joined()
    }
}
