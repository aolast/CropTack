import ProofCore
import StandardProviders

await ProofWorker.run { service, region, request, key in
    let provider: StandardProvider
    switch service {
    case .openAI: provider = .openAI
    case .bedrock: provider = .bedrock(region: region)
    case .anthropic: throw LLMError.providerFailure
    }
    return try await provider.generate(request, apiKey: key)
}
