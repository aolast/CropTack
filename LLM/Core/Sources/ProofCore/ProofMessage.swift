import Foundation

// Shared by the signed helper and the app. This payload lives in a pipe only.
public struct ProofMessage: Codable, Sendable {
    public enum Service: String, Codable, CaseIterable, Sendable { case openAI, anthropic, bedrock }
    let service: Service
    let model: String
    let region: String
    let key: String
    let prompt: String
    let png: Data?
}

enum ProofReply: Codable, Sendable {
    case result(String)
    case failure(Failure)

    enum Failure: String, Error, Codable, Sendable {
        case credentials, model, unavailable, incomplete, network, invalid
    }
}
