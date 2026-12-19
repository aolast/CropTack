import ClaudeProvider
@_spi(Testing) import StandardProviders
import AWSBedrockRuntime
import Foundation
import SmithyHTTPAPI
import CropTackLLM

// Like the app's quiet suite, this runs with Command Line Tools alone.
@main
enum ProviderTests {
    static func main() async throws {
        try openAIResponses()
        try claudeFoundationModels()
        try await bedrockConverse()
        try await rejectBeforeSending()
        print("Offline OpenAI Responses, Claude Foundation Models and Bedrock Converse PASS")
    }
}

private func expectFailure<T>(_ expected: LLMError, _ run: () throws -> T) throws {
    do {
        _ = try run()
        fatalError("Expected \(expected)")
    } catch let error as LLMError {
        precondition(error == expected)
    }
}

private func expectAsyncFailure(_ expected: LLMError, _ run: () async throws -> String) async throws {
    do {
        _ = try await run()
        fatalError("Expected \(expected)")
    } catch let error as LLMError {
        precondition(error == expected)
    }
}

private let input = LLMRequest(model: "sample:0", prompt: "测试", instructions: "Translate",
                               image: .init(format: .png, data: Data([0, 1, 2])), maxOutputTokens: 256)

private func openAIResponses() throws {
    let request = try OpenAIResponses.request(input, apiKey: "fixture")
    precondition(request.httpMethod == "POST")
    precondition(request.url?.absoluteString == "https://api.openai.com/v1/responses")
    precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
    let expected = """
        {"model":"sample:0","instructions":"Translate","store":false,"max_output_tokens":256,
         "input":[{"role":"user","content":[
            {"type":"input_image","image_url":"data:image/png;base64,AAEC"},
            {"type":"input_text","text":"测试"}]}]}
        """
    let body = request.httpBody!
    let actual = try JSONSerialization.jsonObject(with: body) as? NSDictionary
    let target = try JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary
    precondition(actual == target)

    let completed = """
        {"status":"completed","output":[
          {"type":"reasoning","content":[{"type":"reasoning_text","text":"ignored"}]},
          {"type":"message","content":[{"type":"output_text","text":"Test "}]},
          {"type":"message","content":[{"type":"output_text","text":"passed"}]}]}
        """
    let text = try OpenAIResponses.text(Data(completed.utf8), status: 200)
    precondition(text == "Test passed")
    try expectFailure(LLMError.incomplete) {
        try OpenAIResponses.text(Data(completed.replacingOccurrences(of: "completed", with: "incomplete").utf8), status: 200)
    }
    try expectFailure(LLMError.refused) {
        try OpenAIResponses.text(Data(completed.replacingOccurrences(of: "output_text", with: "refusal").utf8), status: 200)
    }
    try expectFailure(LLMError.http(429)) { try OpenAIResponses.text(Data("private".utf8), status: 429) }
    try expectFailure(LLMError.invalidResponse) { try OpenAIResponses.text(Data(), status: 200) }
}

private func claudeFoundationModels() throws {
    let model = ClaudeMessages.model(input, apiKey: "fixture")
    precondition(model.baseURL.absoluteString == "https://api.anthropic.com")
    precondition(model.executorConfiguration.authMode == .proxied(headers: [
        "Authorization": "Bearer fixture", "anthropic-version": "2026-10-21"
    ]))
    precondition(model.model.id == input.model)
    precondition(model.model.capabilities.imageInput)
    precondition(model.serverTools.isEmpty)
    _ = try ClaudeMessages.prompt(.init(model: "sample", prompt: "Text"))
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    _ = try ClaudeMessages.prompt(.init(model: "sample", prompt: "Image", image: .init(format: .png, data: png)))
    try expectFailure(LLMError.invalidInput) { try ClaudeMessages.prompt(input) }
}

// The SDK resolves the endpoint, serializes the input and authenticates before calling this stub.
private struct BedrockFixture: HTTPClient {
    func send(request: HTTPRequest) async throws -> HTTPResponse {
        precondition(request.host == "bedrock-runtime.us-west-2.amazonaws.com")
        precondition(request.path.removingPercentEncoding == "/model/sample:0/converse")
        precondition(request.headers.value(for: "Authorization") == "Bearer fixture")
        let data = try await request.body.readData()
        let body = data!
        let actual = try JSONSerialization.jsonObject(with: body) as? NSDictionary
        let expected = """
            {"system":[{"text":"Translate"}],"inferenceConfig":{"maxTokens":256},
             "messages":[{"role":"user","content":[
                {"image":{"format":"png","source":{"bytes":"AAEC"}}},{"text":"测试"}]}]}
            """
        let target = try JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary
        precondition(actual == target)
        let response = """
            {"stopReason":"end_turn","output":{"message":{"role":"assistant","content":[
              {"text":"Test "},{"text":"passed"}]}}}
            """
        return HTTPResponse(statusCode: .ok, body: .data(Data(response.utf8)))
    }
}

private func bedrockConverse() async throws {
    let text = try await Bedrock.generate(input, apiKey: "fixture", region: "us-west-2", httpClient: BedrockFixture())
    precondition(text == "Test passed")
    try expectFailure(LLMError.refused) { try Bedrock.text(.init(stopReason: .guardrailIntervened)) }
    try expectFailure(LLMError.incomplete) { try Bedrock.text(.init(stopReason: .maxTokens)) }
    try expectFailure(LLMError.invalidResponse) { try Bedrock.text(.init(stopReason: .endTurn)) }
}

private func rejectBeforeSending() async throws {
    for provider in [LLMProvider.openAI, .anthropic, .bedrock(region: "us-west-2")] {
        try await expectAsyncFailure(LLMError.invalidKey) {
            try await provider.generate(input, apiKey: "bad\r\nheader")
        }
        try await expectAsyncFailure(LLMError.invalidInput) {
            try await provider.generate(.init(model: "model", prompt: " "), apiKey: "fixture")
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await provider.generate(input, apiKey: "")
        }
        do {
            _ = try await cancelled.value
            fatalError("Expected cancellation")
        } catch is CancellationError {}
    }
    try await expectAsyncFailure(LLMError.invalidRegion) {
        try await Bedrock.generate(input, apiKey: "fixture", region: "x@host", httpClient: BedrockFixture())
    }
    try await expectAsyncFailure(LLMError.invalidModel) {
        try await Bedrock.generate(.init(model: "../x", prompt: "hi"), apiKey: "fixture",
                                   region: "us-west-2", httpClient: BedrockFixture())
    }
}
