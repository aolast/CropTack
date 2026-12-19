import ProofCore

public enum StandardProvider: Sendable {
    case openAI
    case bedrock(region: String)

    public func generate(_ input: LLMRequest, apiKey: String) async throws -> String {
        try await input.validated(apiKey: apiKey) { input, key in
            switch self {
            case .openAI: try await OpenAIResponses.generate(input, apiKey: key)
            case .bedrock(let region): try await Bedrock.generate(input, apiKey: key, region: region)
            }
        }
    }
}
