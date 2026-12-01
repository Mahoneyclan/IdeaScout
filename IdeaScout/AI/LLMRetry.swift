// LLMRetry.swift
// Shared by every AI provider: the retry rules, the HTTP error with its plain message and technical detail,
// and the stream decoder. Split from LLMSummarizer.swift for size.

import Foundation

// MARK: - Retries (shared by every provider)

/// Retry rules shared by every provider.
enum LLMRetry {
    /// Waits before the first and second retry.
    static let delays: [Double] = [3, 15]

    /// Runs `operation`, retrying temporary failures up to twice. Cancellation is passed straight through.
    /// - Parameter operation: One attempt; it must be safe to repeat (each repeat is another, billed request).
    /// - Returns: The first successful result.
    /// - Throws: `CancellationError` if cancelled, otherwise the last attempt's error once retries run out
    ///   or the error isn't temporary.
    static func run(_ operation: () async throws -> Data) async throws -> Data {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                guard attempt < delays.count, isRetryable(error) else { throw error }
                let wait = retryDelay(attempt: attempt, retryAfter: (error as? LLMHTTPError)?.retryAfter)
                attempt += 1
                try await Task.sleep(for: .seconds(wait))
            }
        }
    }

    /// Only temporary problems are retried; a bad key or a malformed request fails straight away.
    /// - Parameter error: The failed attempt's error.
    /// - Returns: `true` for timeouts, rate limits (429), overload (529), server errors, stream errors and dropped connections.
    static func isRetryable(_ error: Error) -> Bool {
        if let http = error as? LLMHTTPError { return [408, 429, 529].contains(http.status) || (500...599).contains(http.status) }
        if error is StreamAssembler.StreamError { return true }
        if let url = error as? URLError {
            return [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost,
                    .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed].contains(url.code)
        }
        return false
    }

    /// The server's retry-after if it gave one (capped at 30 s), otherwise 3 s then 15 s, with a little jitter.
    /// - Parameters:
    ///   - attempt: 0 for the first retry.
    ///   - retryAfter: Seconds from the server's `retry-after` header, if any.
    ///   - jitter: Up to 1 s added so many clients don't retry in step; tests pass 0.
    /// - Returns: Seconds to wait.
    static func retryDelay(attempt: Int, retryAfter: Double?, jitter: Double = Double.random(in: 0...1)) -> Double {
        if let retryAfter { return min(max(retryAfter, 1), 30) }
        return delays[min(attempt, delays.count - 1)] + jitter
    }
}

/// A non-success HTTP reply from any provider, with a plain-English description.
struct LLMHTTPError: LocalizedError, Equatable {
    /// Provider name used in the message.
    var provider = "Claude"
    /// HTTP status code.
    let status: Int
    /// Seconds the server asked us to wait, if it said.
    let retryAfter: Double?
    /// Start of the reply body, for diagnosis.
    let detail: String

    /// A plain message for the user. Security/UX: never includes the provider's raw reply, which can
    /// contain internal details (request IDs, organisation names); that goes in `technicalDetail`.
    var errorDescription: String? {
        if needsCredit {
            return "Your \(provider) account is out of credit. Add credit on the provider's billing page, then try again."
        }
        return switch status {
        case 401, 403: "\(provider) rejected the API key (error \(status)). Check it in Settings."
        case 404: "\(provider) doesn't recognise the model (error 404). Check the model name in Settings."
        case 400: "\(provider) couldn't accept the request (error 400). Details below say why; try again later."
        case 402: "\(provider) says the account needs credit or billing set up (error 402)."
        case 429: "\(provider) is limiting requests right now (error 429). Try again in a few minutes."
        case 500...599: "\(provider) is busy or having problems right now (error \(status)). Try again later."
        default: "\(provider) couldn't complete the request (error \(status)). Try again later."
        }
    }

    /// Whether the reply says the account has run out of credit. Anthropic sends this as a plain 400
    /// `invalid_request_error`, so only its message tells it apart (recorded reply, 13 Nov 2026).
    var needsCredit: Bool { detail.lowercased().contains("credit balance is too low") }

    /// The raw status and start of the reply, shown only behind "Details" for diagnosis. This text is
    /// stored with the day's digest, so anything that looks like a key or token is hidden first.
    var technicalDetail: String { "HTTP \(status): \(Self.redacted(detail))" }

    /// Security: some providers echo part of the API key, a bearer token or other secrets in error replies.
    /// Hides `Bearer …`, `sk-…` and `AIza…` keys and any run of 24+ letters, digits, `_` or `-` (which also
    /// hides long request IDs, an acceptable loss for diagnosis).
    /// - Parameter text: The start of a provider's error reply.
    /// - Returns: The text with each such run replaced by "[hidden]".
    static func redacted(_ text: String) -> String {
        [#"(?i)bearer\s+[A-Za-z0-9._~+/=-]+"#, #"sk-[A-Za-z0-9_-]{8,}"#, #"AIza[A-Za-z0-9_-]{10,}"#, #"[A-Za-z0-9_-]{24,}"#]
            .reduce(text) { $0.replacingOccurrences(of: $1, with: "[hidden]", options: .regularExpression) }
    }
}

/// Rebuilds a normal (non-streamed) Messages API reply from server-sent events, so the existing
/// parsers and the cost tracker work unchanged. Text from every text block is joined (a mid-stream
/// model fallback can split the reply into several blocks); thinking and other blocks are skipped.
struct StreamAssembler {
    /// An error event in the stream, or a stream that ended before `message_stop`. Treated as retryable.
    struct StreamError: LocalizedError {
        /// The provider's error message or type, or a description of how the stream ended early.
        let message: String
        /// A plain message for the user.
        var errorDescription: String? { "Claude stream error: \(message)" }
    }

    /// Content block type by index ("text", "thinking", "fallback"…).
    private var blockTypes: [Int: String] = [:]
    /// Text collected per block index.
    private var texts: [Int: String] = [:]
    /// Why the reply ended (e.g. "end_turn", "max_tokens", "refusal").
    private(set) var stopReason: String?
    /// Token counts, largest value seen per field.
    private var usage: [String: Int] = [:]
    /// Set by `message_start`; usage is only known after it.
    private(set) var started = false
    /// The model that answered: named by `message_start`, and replaced by a `fallback` block's target
    /// when Anthropic switches models part-way.
    private(set) var model: String?
    /// Set by `message_stop`; a reply without it is incomplete.
    private(set) var finished = false

    /// Processes one line of the event stream. Non-data lines and unknown events are ignored.
    /// - Throws: `StreamError` if the stream reports an error.
    mutating func consume(_ line: String) throws {
        guard line.hasPrefix("data:") else { return }
        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        // Lines that aren't JSON events (keep-alives, blank data) are skipped.
        guard let data = json.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch type {
        case "message_start":
            started = true
            let message = event["message"] as? [String: Any]
            if let name = message?["model"] as? String { model = name }
            mergeUsage(message?["usage"])
        case "content_block_start":
            if let index = event["index"] as? Int, let block = event["content_block"] as? [String: Any] {
                blockTypes[index] = block["type"] as? String
                if block["type"] as? String == "fallback", let to = (block["to"] as? [String: Any])?["model"] as? String {
                    model = to
                }
                if let text = block["text"] as? String, !text.isEmpty { texts[index, default: ""] += text }
            }
        case "content_block_delta":
            if let index = event["index"] as? Int, let delta = event["delta"] as? [String: Any],
               delta["type"] as? String == "text_delta", let text = delta["text"] as? String {
                texts[index, default: ""] += text
            }
        case "message_delta":
            if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String { stopReason = reason }
            mergeUsage(event["usage"])
        case "message_stop":
            finished = true
        case "error":
            let error = event["error"] as? [String: Any]
            throw StreamError(message: (error?["message"] as? String) ?? (error?["type"] as? String) ?? "unknown")
        default:
            break
        }
    }

    /// Usage counts are cumulative, so keep the largest value seen for each.
    private mutating func mergeUsage(_ value: Any?) {
        guard let dict = value as? [String: Any] else { return }
        for (key, raw) in dict { if let n = raw as? Int { usage[key] = max(usage[key] ?? 0, n) } }
    }

    /// The finished reply in normal Messages API shape.
    /// - Returns: JSON with `content` (one text block), `usage` and, when known, `stop_reason`.
    /// - Throws: `StreamError` if the stream didn't start and finish.
    func response() throws -> Data {
        guard started, finished else { throw StreamError(message: "the reply ended early") }
        let text = blockTypes.keys.sorted().filter { blockTypes[$0] == "text" }.compactMap { texts[$0] }.joined()
        var object: [String: Any] = ["content": [["type": "text", "text": text]], "usage": usage]
        if let stopReason { object["stop_reason"] = stopReason }
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// Just the usage seen so far, so a failed stream's input tokens can still be recorded.
    /// - Returns: JSON with only `usage`, or `nil` if the stream never started.
    func usageOnlyResponse() -> Data? {
        guard started else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["usage": usage])   // numbers only; can't fail in practice
    }
}
