import Foundation

/// One independent turn. The caller supplies all content and credentials.
public struct LLMRequest: Sendable {
    public struct Image: Sendable {
        public enum Format: String, Sendable { case png, jpeg }
        public let format: Format
        public let data: Data

        public init(format: Format, data: Data) {
            self.format = format
            self.data = data
        }
    }

    public let model: String
    public let prompt: String
    public let instructions: String?
    public let image: Image?
    public let maxOutputTokens: Int

    public init(model: String, prompt: String, instructions: String? = nil, image: Image? = nil,
                maxOutputTokens: Int = 2048) {
        self.model = model
        self.prompt = prompt
        self.instructions = instructions
        self.image = image
        self.maxOutputTokens = maxOutputTokens
    }
}

/// Avoid exposing credentials, prompts and raw SDK diagnostics to callers.
public enum LLMError: Error, Equatable {
    case invalidKey, invalidRegion, invalidModel, invalidInput
    case network(URLError.Code)
    case http(Int)
    case refused, incomplete, invalidResponse, providerFailure
}

extension LLMRequest {
    public func validated(apiKey: String, generate: (LLMRequest, String) async throws -> String) async throws -> String {
        try Task.checkCancellation()
        guard !apiKey.isEmpty, apiKey.utf8.allSatisfy({ (33...126).contains($0) }) else { throw LLMError.invalidKey }
        guard !self.model.isEmpty, !self.model.contains(where: \.isWhitespace) else { throw LLMError.invalidModel }
        guard self.maxOutputTokens > 0, !self.prompt.allSatisfy(\.isWhitespace),
              self.image?.data.isEmpty != true else { throw LLMError.invalidInput }
        do {
            let text = try await generate(self, apiKey)
            try Task.checkCancellation()
            guard !text.allSatisfy(\.isWhitespace) else { throw LLMError.invalidResponse }
            return text
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            if let failure = error as? LLMError { throw failure }
            if let urlError = error as? URLError { throw LLMError.network(urlError.code) }
            throw LLMError.providerFailure
        }
    }
}
