import ProofCore
import ClaudeForFoundationModels
import Foundation
import FoundationModels
import ImageIO

package enum ClaudeMessages {
    package static func model(_ input: LLMRequest, apiKey: String) -> ClaudeLanguageModel {
        // The SDK's custom-header auth mode lets us override its older API version.
        // Keep the SDK's official Anthropic endpoint. No relay or fallback models.
        ClaudeLanguageModel(
            name: ClaudeModel(id: input.model, capabilities: .init(imageInput: true)),
            auth: .proxied(headers: ["Authorization": "Bearer \(apiKey)", "anthropic-version": "2026-10-21"]),
            timeout: 120
        )
    }

    package static func prompt(_ input: LLMRequest) throws -> Prompt {
        guard let image = input.image else { return Prompt(input.prompt) }
        guard let source = CGImageSourceCreateWithData(image.data as CFData, nil),
              let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw LLMError.invalidInput }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:))
        return Prompt {
            Attachment(pixels, orientation: orientation)
            input.prompt
        }
    }

    package static func generate(_ input: LLMRequest, apiKey: String) async throws -> String {
        try await input.validated(apiKey: apiKey, generate: respond)
    }

    private static func respond(_ input: LLMRequest, apiKey: String) async throws -> String {
        let prompt = try prompt(input)
        let session = LanguageModelSession(model: model(input, apiKey: apiKey), instructions: input.instructions)
        let options = GenerationOptions(maximumResponseTokens: input.maxOutputTokens)
        try Task.checkCancellation()
        do {
            let response = try await session.respond(to: prompt, options: options)
            // The Foundation Models bridge reports token usage but does not expose stop_reason.
            guard response.usage.output.totalTokenCount < input.maxOutputTokens else { throw LLMError.incomplete }
            return response.content
        } catch ClaudeError.missingCredential {
            throw LLMError.invalidKey
        } catch LanguageModelError.refusal, LanguageModelError.guardrailViolation {
            throw LLMError.refused
        } catch LanguageModelError.rateLimited {
            throw LLMError.http(429)
        } catch LanguageModelError.timeout {
            throw LLMError.network(.timedOut)
        } catch LanguageModelError.contextSizeExceeded {
            throw LLMError.incomplete
        }
    }
}
