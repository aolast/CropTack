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

public enum LLMProvider: Sendable {
    case openAI
    case anthropic
    case bedrock(region: String)

    public func generate(_ input: LLMRequest, apiKey: String) async throws -> String {
        try Task.checkCancellation()
        guard !apiKey.isEmpty, apiKey.utf8.allSatisfy({ (33...126).contains($0) }) else { throw LLMError.invalidKey }
        guard !input.model.isEmpty, !input.model.contains(where: \.isWhitespace) else { throw LLMError.invalidModel }
        guard input.maxOutputTokens > 0, !input.prompt.allSatisfy(\.isWhitespace),
              input.image?.data.isEmpty != true else { throw LLMError.invalidInput }
        do {
            let text: String
            switch self {
            case .openAI: text = try await OpenAIResponses.generate(input, apiKey: apiKey)
            case .anthropic: text = try await ClaudeMessages.generate(input, apiKey: apiKey)
            case .bedrock(let region): text = try await Bedrock.generate(input, apiKey: apiKey, region: region)
            }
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
