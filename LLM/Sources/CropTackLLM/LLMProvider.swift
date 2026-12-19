import ClaudeProvider
import ProofCore
import StandardProviders

public typealias LLMRequest = ProofCore.LLMRequest
public typealias LLMError = ProofCore.LLMError

public enum LLMProvider: Sendable {
    case openAI
    case anthropic
    case bedrock(region: String)

    public func generate(_ input: LLMRequest, apiKey: String) async throws -> String {
        switch self {
        case .openAI: try await StandardProvider.openAI.generate(input, apiKey: apiKey)
        case .bedrock(let region): try await StandardProvider.bedrock(region: region).generate(input, apiKey: apiKey)
        case .anthropic: try await ClaudeMessages.generate(input, apiKey: apiKey)
        }
    }
}
