// ClaudeClient.swift
// The Claude client: one streamed request per call, priced at the model that answered. Split from
// LLMSummarizer.swift for size; its web search is in ClaudeWebSearch.swift.

import Foundation

// MARK: - Claude

/// Calls the Claude Messages API directly with URLSession (there is no official Swift SDK).
/// The reply is streamed, so long requests are less likely to time out.
struct ClaudeClient: LLMClient {
    /// Fixed: this client only talks to Anthropic.
    let provider = AIProvider.claude
    /// The user's Anthropic key, from the Keychain. Only ever sent to Anthropic in the `x-api-key` header.
    let apiKey: String
    /// Model ID (Sonnet by default).
    var model = ScanStep.writing.mixedModelID
    /// Price used for cost tracking.
    var price = AIProvider.claude.models[0].price

    // Safe to unwrap: a constant, valid URL.
    /// Anthropic's Messages API.
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    /// Streams one request, with retries. See LLMClient.complete.
    /// - Parameters:
    ///   - system: Instructions.
    ///   - prompt: The user message.
    ///   - schema: JSON Schema the reply must follow.
    ///   - effort: "medium" or "high".
    ///   - feature: Cost-tracker label.
    /// - Returns: The rebuilt reply in Messages API shape.
    /// - Throws: `LLMHTTPError`, `StreamAssembler.StreamError`, network errors or `CancellationError`.
    func complete(system: String, prompt: String, schema: [String: Any], effort: String, feature: String) async throws -> Data {
        var body = Self.requestBody(system: system, prompt: prompt, schema: schema, effort: effort, model: model)
        body["stream"] = true
        let payload = try JSONSerialization.data(withJSONObject: body)
        return try await LLMRetry.run { try await sendOnce(payload, feature: feature) }
    }

    /// One attempt: sends the request, reads the event stream and rebuilds a normal reply.
    /// - Throws: `LLMHTTPError` for non-2xx replies (with up to 300 characters of the body), stream or network errors.
    private func sendOnce(_ payload: Data, feature: String) async throws -> Data {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        // Lets the API retry a declined request on a suitable fallback model.
        if Self.usesServerFallback(model) {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = payload
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var body = Data()
            for try await byte in bytes { body.append(byte); if body.count > 2000 { break } }
            throw LLMHTTPError(provider: provider.shortName, status: http.statusCode,
                               retryAfter: http.value(forHTTPHeaderField: "retry-after").flatMap(Double.init),
                               detail: String(decoding: body.prefix(300), as: UTF8.self))
        }
        var stream = StreamAssembler()
        do {
            for try await line in bytes.lines { try stream.consume(line) }
        } catch {
            // Input tokens are billed even if the reply is lost part-way, so record what we know.
            if let partial = stream.usageOnlyResponse() {
                UsageTracker.record(response: partial, feature: feature,
                                    price: Self.price(servedBy: stream.model, chosen: model, chosenPrice: price))
            }
            throw error
        }
        let data = try stream.response()
        UsageTracker.record(response: data, feature: feature, price: Self.price(servedBy: stream.model, chosen: model, chosenPrice: price))
        return data
    }

    /// Prices of the models Anthropic's server-side fallback can answer with, beyond those in
    /// `AIProvider.claude.models`. Input and output from Anthropic's price table (6 Oct 2026); the table gives
    /// no cache-read price for these, so `ModelPrice`'s usual 10% of input is assumed (no caching is requested).
    static let fallbackPrices: [String: ModelPrice] = [
        "claude-opus-4-8": ModelPrice(input: 5, output: 25),
        "claude-opus-5": ModelPrice(input: 5, output: 25),
    ]

    /// Money: the price to record a call at, for the model that actually answered (a server-side fallback can
    /// answer with another Claude model).
    /// - Parameters:
    ///   - served: The model named in the reply, or `nil` if the stream didn't say.
    ///   - chosen: The model that was requested.
    ///   - chosenPrice: The requested model's price, which may be a typed-in custom price.
    /// - Returns: The served model's list price when it differs from the requested one and is known,
    ///   otherwise `chosenPrice`.
    static func price(servedBy served: String?, chosen: String, chosenPrice: ModelPrice) -> ModelPrice {
        guard let served, served != chosen else { return chosenPrice }
        return AIProvider.claude.models.first { $0.id == served }?.price ?? fallbackPrices[served] ?? chosenPrice
    }

    /// The Messages API request: structured output via `output_config.format`, effort level, a 32,000-token
    /// reply limit (enough for 300-item trend replies), and `fallbacks: "default"` (server-side model fallback:
    /// Anthropic may answer a declined request with another Claude model; never a different provider).
    /// - Parameters:
    ///   - system: Instructions.
    ///   - prompt: The user message.
    ///   - schema: JSON Schema the reply must follow.
    ///   - effort: "medium" or "high".
    ///   - model: API model ID.
    /// - Returns: The JSON body, without `stream` (the caller adds it).
    static func requestBody(system: String, prompt: String, schema: [String: Any], effort: String = "medium",
                            model: String = ScanStep.writing.mixedModelID) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 32000,
            "system": system,
            "output_config": [
                "effort": effort,
                "format": ["type": "json_schema", "schema": schema],
            ],
            "messages": [["role": "user", "content": prompt]],
        ]
        if usesServerFallback(model) { body["fallbacks"] = "default" }
        return body
    }

    /// Whether a model can use server-side fallback. Anthropic's refusals page (checked 13 Nov 2026) says Claude
    /// Haiku 5.5 has no server-side fallback, so Haiku requests don't ask for it.
    /// - Parameter model: API model ID.
    /// - Returns: `false` for Haiku models.
    static func usesServerFallback(_ model: String) -> Bool { !model.hasPrefix("claude-haiku") }
}
