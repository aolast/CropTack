import ClaudeProvider
import ProofCore

await ProofWorker.run { service, _, request, key in
    guard service == .anthropic else { throw LLMError.providerFailure }
    return try await ClaudeMessages.generate(request, apiKey: key)
}
