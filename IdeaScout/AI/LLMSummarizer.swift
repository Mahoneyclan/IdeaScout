// LLMSummarizer.swift
// Cloud AI support. Defines LLMClient (one request → structured JSON reply) and LLMSummarizer (trends,
// pain clusters, translations and variant suggestions using any LLMClient), with its schemas and parsers.
// The Claude client is in ClaudeClient.swift; retries, HTTP errors and the stream decoder in LLMRetry.swift;
// every other provider's client in OpenAICompatibleClient.swift.

import Foundation

// MARK: - Client protocol and summariser

/// A cloud AI that returns structured JSON. Every client returns its reply in the same shape
/// (a Claude-style message with `content`, `stop_reason` and `usage`), so the parsers and the
/// cost tracker work the same for every provider. API keys come from the Keychain, never from source.
/// Threading: clients are `Sendable` value types and are called from the refresh task, off the main actor;
/// `complete` suspends while the network call runs.
protocol LLMClient: Sendable {
    /// Which provider this client talks to.
    var provider: AIProvider { get }
    /// The API model ID used for requests.
    var model: String { get }
    /// Sends one request and returns the reply. Records the call's cost in UsageTracker. Retries temporary failures
    /// (see `LLMRetry`); `OpenAICompatibleClient` also re-sends once without optional settings after an HTTP 400.
    /// Each attempt that reaches the provider may be billed.
    /// - Parameters:
    ///   - system: Instructions.
    ///   - prompt: The user message (usually the numbered item list).
    ///   - schema: JSON Schema the reply must follow.
    ///   - effort: "medium" or "high": how hard the model should think, where supported.
    ///   - feature: Cost-tracker label, e.g. "Trends".
    /// - Returns: The reply in Claude's message format (`content`, `stop_reason`, `usage`).
    /// - Throws: `LLMHTTPError`, network errors, `StreamAssembler.StreamError`, `SummarizerError` (`.unavailable`
    ///   when the provider has no chat address, `.badResponse` for an empty reply), `DecodingError`, or `CancellationError`.
    func complete(system: String, prompt: String, schema: [String: Any], effort: String, feature: String) async throws -> Data
}

/// Trends, pain clusters, translations and variant suggestions from whichever cloud AI is chosen.
struct LLMSummarizer: Summarizer {
    /// The chosen provider's client (from AppSettings.makeClient).
    let client: any LLMClient
    /// Stored on the digest, e.g. "Claude" or "Gemini".
    var name: String { client.provider.shortName }
    /// The user's "Items the AI reads" setting (the key name predates other providers).
    var maxItems: Int { AppSettings.claudeMaxItems }

    /// Trends and clusters only (drops translations and noise).
    /// - Parameter items: The items to group, in prompt order.
    /// - Returns: Trend and pain-cluster drafts with 1-based item numbers.
    /// - Throws: Errors from `complete` or the parsers.
    func themes(for items: [FetchedItem]) async throws -> [ThemeDraft] {
        try await analyse(items).drafts
    }

    /// Asks for English translations of non-English items in the same call, so no separate request is needed.
    static let translationInstruction = "\nSome projects are not in English. For every project whose title or description "
        + "is not in English, add an entry to translations with its number and an English title and description. "
        + "Leave English projects out of translations."

    /// Asks for pain clusters from Demand items and a list of noise items, alongside the trends.
    static let clusterInstruction = """

    Items are tagged Demand (complaints, requests, spending), Supply (things being built) or Timing (new startups \
    and capabilities). Build the themes above from Supply and Timing items. Separately, group Demand items into 3 to 6 \
    pain_clusters: each is one problem felt by one type of buyer. Give: title (the problem in the buyer's words), \
    buyer (a specific role and type of business, or a specific type of consumer), workaround (what they do today), pay_signals (any sign they pay or \
    would pay, e.g. prices mentioned, paid tools they're leaving, or "none seen"), summary (one sentence), and item \
    numbers. A cluster needs at least 2 items unless one item is from "My pain points". Those are the user's own \
    problems: treat them as strong evidence. List in noise_numbers any items that are spam, \
    off-topic or useless as product evidence.
    """

    /// One call that returns trends, pain clusters, translations and noise (feature "Trends").
    /// - Parameter items: The items to analyse; numbered from 1 in this order in the prompt.
    /// - Returns: Drafts (trends then pain clusters), translations and noise, all keyed by item number.
    /// - Throws: Errors from `complete` or the parsers.
    func analyse(_ items: [FetchedItem]) async throws -> Analysis {
        let prompt = "Window: the last \(AppSettings.trendWindowDays) days (pain points: \(AppSettings.painWindowDays) days).\n\n"
            + "Projects:\n" + Prompts.itemList(items, detailLimit: 200)
        let data = try await client.complete(system: Prompts.themeInstructions + Self.translationInstruction + Self.clusterInstruction,
                                             prompt: prompt, schema: Self.themeSchema, effort: "medium", feature: "Trends")
        return Analysis(drafts: try Self.parseThemes(data) + (try Self.parseClusters(data)),
                        translations: try Self.parseTranslations(data), noise: try Self.parseNoise(data))
    }

    /// Money-making variants for a saved project (feature "Variant suggestions"). One paid call.
    /// - Parameter idea: The saved project, including the user's notes.
    /// - Returns: The suggestions as plain sentences.
    /// - Throws: Errors from `complete` or the parser.
    func extensions(for idea: IdeaBrief) async throws -> [String] {
        let data = try await client.complete(system: Prompts.extensionInstructions, prompt: Prompts.ideaText(idea),
                                             schema: Self.extensionSchema, effort: "medium", feature: "Variant suggestions")
        /// The reply's JSON shape (field names match the schema).
        struct Out: Decodable { let suggestions: [String] }
        return try JSONDecoder().decode(Out.self, from: try Self.extractJSON(data)).suggestions
    }

    // MARK: - Schemas and parsing (static so they can be unit tested)

    /// JSON Schema for the trend step. Every property is required and extra properties are forbidden, as
    /// strict structured outputs require. Keep in sync with the parsers below and the prompt wording.
    static var themeSchema: [String: Any] { [
        "type": "object",
        "properties": [
            "themes": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "title": ["type": "string"],
                        "summary": ["type": "string"],
                        "opportunities": ["type": "array", "items": ["type": "string"]],
                        "item_numbers": ["type": "array", "items": ["type": "integer"]],
                        "novelty": ["type": "integer"],
                        "novelty_reason": ["type": "string"],
                        "viability": ["type": "integer"],
                        "viability_reason": ["type": "string"],
                        "opportunity_gap": ["type": "integer"],
                        "opportunity_gap_reason": ["type": "string"],
                    ],
                    "required": ["title", "summary", "opportunities", "item_numbers", "novelty", "novelty_reason",
                                 "viability", "viability_reason", "opportunity_gap", "opportunity_gap_reason"],
                    "additionalProperties": false,
                ],
            ],
            "translations": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "number": ["type": "integer"], "title": ["type": "string"], "description": ["type": "string"],
                    ],
                    "required": ["number", "title", "description"],
                    "additionalProperties": false,
                ],
            ],
            "pain_clusters": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "title": ["type": "string"], "buyer": ["type": "string"], "workaround": ["type": "string"],
                        "pay_signals": ["type": "string"], "summary": ["type": "string"],
                        "item_numbers": ["type": "array", "items": ["type": "integer"]],
                    ],
                    "required": ["title", "buyer", "workaround", "pay_signals", "summary", "item_numbers"],
                    "additionalProperties": false,
                ],
            ],
            "noise_numbers": ["type": "array", "items": ["type": "integer"]],
        ],
        "required": ["themes", "translations", "pain_clusters", "noise_numbers"],
        "additionalProperties": false,
    ] }

    /// JSON Schema for "Suggest variants".
    static var extensionSchema: [String: Any] { [
        "type": "object",
        "properties": ["suggestions": ["type": "array", "items": ["type": "string"]]],
        "required": ["suggestions"],
        "additionalProperties": false,
    ] }

    /// Returns the JSON text the AI produced, after checking it wasn't refused or cut off.
    /// - Parameter data: A reply in Claude's message format.
    /// - Returns: The text of the first text block, as UTF-8 data.
    /// - Throws: `SummarizerError.refused`, or `.badResponse` if cut off at the length limit or empty.
    static func extractJSON(_ data: Data) throws -> Data {
        /// The parts of a Claude-format reply needed here.
        struct Response: Decodable {
            struct Block: Decodable { let type: String; let text: String? }
            let content: [Block]
            let stop_reason: String?
        }
        let response = try JSONDecoder().decode(Response.self, from: data)
        if response.stop_reason == "refusal" { throw SummarizerError.refused }
        if response.stop_reason == "max_tokens" { throw SummarizerError.badResponse("reply was cut off") }
        guard let text = response.content.first(where: { $0.type == "text" })?.text else {
            throw SummarizerError.badResponse("no text in reply")
        }
        return Data(text.utf8)
    }

    /// Reads one part of the trend-step reply.
    /// - Parameter data: The raw reply body.
    /// - Returns: English title and description by 1-based item number (first entry wins on duplicates).
    /// - Throws: `DecodingError` or `SummarizerError` if the reply is refused, cut off or malformed.
    static func parseTranslations(_ data: Data) throws -> [Int: Translation] {
        /// The reply's JSON shape (field names match the schema).
        struct Out: Decodable {
            struct T: Decodable { let number: Int; let title: String; let description: String }
            let translations: [T]?
        }
        let out = try JSONDecoder().decode(Out.self, from: try extractJSON(data))
        return Dictionary((out.translations ?? []).map { ($0.number, Translation(title: $0.title, detail: $0.description)) },
                          uniquingKeysWith: { first, _ in first })
    }

    /// Reads one part of the trend-step reply.
    /// - Parameter data: The raw reply body.
    /// - Returns: Pain clusters as drafts with `isPainCluster` set (empty if the reply has none).
    /// - Throws: `DecodingError` or `SummarizerError` if the reply is refused, cut off or malformed.
    static func parseClusters(_ data: Data) throws -> [ThemeDraft] {
        /// The reply's JSON shape (field names match the schema).
        struct Out: Decodable {
            struct C: Decodable {
                let title, buyer, workaround, pay_signals, summary: String
                let item_numbers: [Int]
            }
            let pain_clusters: [C]?
        }
        return (try JSONDecoder().decode(Out.self, from: try extractJSON(data)).pain_clusters ?? []).map {
            ThemeDraft(title: $0.title, summary: $0.summary, opportunities: [], itemNumbers: $0.item_numbers,
                       isPainCluster: true, buyer: $0.buyer, workaround: $0.workaround, paySignals: $0.pay_signals)
        }
    }

    /// Reads one part of the trend-step reply.
    /// - Parameter data: The raw reply body.
    /// - Returns: 1-based numbers of items the AI marked as noise.
    /// - Throws: `DecodingError` or `SummarizerError` if the reply is refused, cut off or malformed.
    static func parseNoise(_ data: Data) throws -> Set<Int> {
        /// The reply's JSON shape (field names match the schema).
        struct Out: Decodable { let noise_numbers: [Int]? }
        return Set(try JSONDecoder().decode(Out.self, from: try extractJSON(data)).noise_numbers ?? [])
    }

    /// Reads one part of the trend-step reply.
    /// - Parameter data: The raw reply body.
    /// - Returns: Trend drafts with the AI's scores (clamped later by ThemeBuilder).
    /// - Throws: `DecodingError` or `SummarizerError` if the reply is refused, cut off or malformed.
    static func parseThemes(_ data: Data) throws -> [ThemeDraft] {
        /// The reply's JSON shape (field names match the schema).
        struct Out: Decodable {
            struct T: Decodable {
                let title: String; let summary: String; let opportunities: [String]; let item_numbers: [Int]
                let novelty: Int; let novelty_reason: String
                let viability: Int; let viability_reason: String
                let opportunity_gap: Int; let opportunity_gap_reason: String
            }
            let themes: [T]
        }
        return try JSONDecoder().decode(Out.self, from: try extractJSON(data)).themes.map {
            ThemeDraft(title: $0.title, summary: $0.summary, opportunities: $0.opportunities, itemNumbers: $0.item_numbers,
                       novelty: $0.novelty, viability: $0.viability, gap: $0.opportunity_gap,
                       reasons: ScoreReasons(novelty: $0.novelty_reason, viability: $0.viability_reason, gap: $0.opportunity_gap_reason))
        }
    }
}
