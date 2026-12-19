import ProofCore
import AWSBedrockRuntime
import ClientRuntime
import SmithyHTTPAPI
import SmithyHTTPAuth
import SmithyIdentity

@_spi(Testing) public enum Bedrock {
    public static func generate(_ input: LLMRequest, apiKey: String, region: String,
                         httpClient: (any HTTPClient)? = nil) async throws -> String {
        guard region.utf8.count <= 32, region.wholeMatch(of: /[a-z]{2}(-[a-z0-9]+)+-[0-9]+/) != nil else {
            throw LLMError.invalidRegion
        }
        guard input.model.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9._:\/-]*/) != nil,
              !input.model.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw LLMError.invalidModel
        }

        // Only the explicitly supplied token may authorize this call. Ignore endpoint overrides
        // and do not fall back to the user's AWS profiles or instance credentials.
        let config = try await BedrockRuntimeClient.Configuration(
            maxAttempts: 1, ignoreConfiguredEndpointURLs: true, region: region,
            clientLogMode: ClientLogMode.none, httpClientEngine: httpClient,
            authSchemes: [BearerTokenAuthScheme()],
            bearerTokenIdentityResolver: StaticBearerTokenIdentityResolver(token: .init(token: apiKey))
        )
        let client = BedrockRuntimeClient(config: config)
        var blocks: [BedrockRuntimeClientTypes.ContentBlock] = []
        if let image = input.image {
            let format: BedrockRuntimeClientTypes.ImageFormat = image.format == .png ? .png : .jpeg
            blocks.append(.image(.init(format: format, source: .bytes(image.data))))
        }
        blocks.append(.text(input.prompt))
        let request = ConverseInput(
            inferenceConfig: .init(maxTokens: input.maxOutputTokens),
            messages: [.init(content: blocks, role: .user)],
            modelId: input.model,
            system: input.instructions.map { [.text($0)] }
        )
        try Task.checkCancellation()
        do {
            return try text(await client.converse(input: request))
        } catch let error as HTTPError {
            throw LLMError.http(error.httpResponse.statusCode.rawValue)
        }
    }

    public static func text(_ result: ConverseOutput) throws -> String {
        switch result.stopReason {
        case .endTurn, .stopSequence: break
        case .contentFiltered, .guardrailIntervened: throw LLMError.refused
        case nil: throw LLMError.invalidResponse
        default: throw LLMError.incomplete
        }
        guard case .message(let message) = result.output, let blocks = message.content else {
            throw LLMError.invalidResponse
        }
        var text = ""
        for case .text(let part) in blocks { text += part }
        return text
    }
}
