// ReliabilityTests.swift
// Reliability, best-idea choice, business focus, scan settings and readable width. Split from IdeaScoutTests.swift for size.

import Foundation
import Testing
import SwiftData
@testable import IdeaScout

/// Streaming, retries, digest replacement rules, the spending limit and reply length.
struct ReliabilityTests {
    @Test func rebuildsStreamedReplyAcrossBlocks() throws {
        let lines = [
            "event: message_start",
            #"data: {"type":"message_start","message":{"usage":{"input_tokens":1000,"output_tokens":1}}}"#,
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}"#,
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"{\"suggestions\":"}}"#,
            #"data: {"type":"content_block_start","index":2,"content_block":{"type":"fallback"}}"#,
            #"data: {"type":"content_block_start","index":3,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":3,"delta":{"type":"text_delta","text":"[\"a\"]}"}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":500}}"#,
            #"data: {"type":"message_stop"}"#,
        ]
        var stream = StreamAssembler()
        for line in lines { try stream.consume(line) }
        let data = try stream.response()
        #expect(String(decoding: try LLMSummarizer.extractJSON(data), as: UTF8.self) == #"{"suggestions":["a"]}"#)
        let usage = try #require(UsageTracker.parseUsage(data))
        #expect(usage.input == 1000 && usage.output == 500)
    }

    @Test func streamErrorsAndEarlyEndsAreRetryable() throws {
        var stream = StreamAssembler()
        #expect(throws: StreamAssembler.StreamError.self) {
            try stream.consume(#"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#)
        }
        #expect(throws: StreamAssembler.StreamError.self) { try StreamAssembler().response() }
        #expect(LLMRetry.isRetryable(StreamAssembler.StreamError(message: "x")))
    }

    /// Money: a server-side fallback is charged at the price of the model that actually answered.
    @Test func fallbackIsPricedAtTheServingModel() throws {
        var stream = StreamAssembler()
        for line in [#"data: {"type":"message_start","message":{"model":"claude-sonnet-5-5","usage":{"input_tokens":10}}}"#,
                     #"data: {"type":"content_block_start","index":0,"content_block":{"type":"fallback","from":{"model":"claude-sonnet-5-5"},"to":{"model":"claude-opus-4-8"}}}"#,
                     #"data: {"type":"message_stop"}"#] {
            try stream.consume(line)
        }
        #expect(stream.model == "claude-opus-4-8")
        let chosen = ModelPrice(input: 2, output: 10, cachedInput: 0.2)
        #expect(ClaudeClient.price(servedBy: stream.model, chosen: "claude-sonnet-5-5", chosenPrice: chosen) == ModelPrice(input: 5, output: 25))
        #expect(ClaudeClient.price(servedBy: "claude-sonnet-5-5", chosen: "claude-sonnet-5-5", chosenPrice: chosen) == chosen)
        #expect(ClaudeClient.price(servedBy: nil, chosen: "claude-sonnet-5-5", chosenPrice: chosen) == chosen)
        #expect(ClaudeClient.price(servedBy: "claude-unknown-9", chosen: "claude-sonnet-5-5", chosenPrice: chosen) == chosen)
    }

    /// Security: stored error details never keep key-like text.
    @Test func errorDetailsHideKeys() {
        let raw = #"{"error":{"message":"Incorrect API key provided: sk-proj-abc123XYZ789secret. Header Bearer eyJhbGciOiJIUzI1NiJ9.payload","code":"invalid_api_key"}}"#
        let shown = LLMHTTPError(status: 401, retryAfter: nil, detail: raw).technicalDetail
        #expect(!shown.contains("abc123XYZ789secret"))
        #expect(!shown.contains("eyJhbGciOiJIUzI1NiJ9"))
        #expect(shown.contains("HTTP 401"))
        #expect(shown.contains("invalid_api_key"))
        #expect(LLMHTTPError.redacted("key AIzaSyA1234567890abcdefXYZ here").contains("[hidden]"))
        #expect(LLMHTTPError.redacted("plain message") == "plain message")
    }

    @Test func retriesOnlyTemporaryProblems() {
        #expect(LLMRetry.isRetryable(URLError(.networkConnectionLost)))
        #expect(LLMRetry.isRetryable(URLError(.timedOut)))
        #expect(LLMRetry.isRetryable(LLMHTTPError(status: 529, retryAfter: nil, detail: "")))
        #expect(LLMRetry.isRetryable(LLMHTTPError(status: 503, retryAfter: nil, detail: "")))
        #expect(!LLMRetry.isRetryable(LLMHTTPError(status: 401, retryAfter: nil, detail: "")))
        #expect(!LLMRetry.isRetryable(LLMHTTPError(status: 400, retryAfter: nil, detail: "")))
        #expect(!LLMRetry.isRetryable(SummarizerError.refused))
        #expect(LLMRetry.retryDelay(attempt: 0, retryAfter: nil, jitter: 0) == 3)
        #expect(LLMRetry.retryDelay(attempt: 1, retryAfter: nil, jitter: 0) == 15)
        #expect(LLMRetry.retryDelay(attempt: 0, retryAfter: 120, jitter: 0) == 30)
    }

    /// An empty Anthropic account is a plain 400; the message must say "out of credit", not blame the model name.
    @Test func outOfCreditSaysSo() {
        let reply = #"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing to upgrade or purchase credits."},"request_id":"req_x"}"#
        let message = LLMHTTPError(status: 400, retryAfter: nil, detail: reply).errorDescription ?? ""
        #expect(message.contains("out of credit"))
        #expect(!message.contains("model name"))
        #expect(LLMHTTPError(status: 400, retryAfter: nil, detail: "bad field").errorDescription?.contains("out of credit") == false)
    }

    @Test func neverReplacesABetterDigest() {
        #expect(!DigestService.shouldReplace(existing: "Claude", with: "Keywords"))
        #expect(!DigestService.shouldReplace(existing: "Claude", with: "Apple on-device"))
        #expect(DigestService.shouldReplace(existing: "Keywords", with: "Claude"))
        #expect(DigestService.shouldReplace(existing: "Claude", with: "Claude"))
        #expect(DigestService.isCancellation(URLError(.cancelled)))
        #expect(!DigestService.isCancellation(URLError(.networkConnectionLost)))
    }

    @Test func dailySpendingCap() {
        #expect(AppSettings.overCap(spent: 0.41, cap: 0.40))
        #expect(!AppSettings.overCap(spent: 0.39, cap: 0.40))
        #expect(!AppSettings.overCap(spent: 5, cap: 0))   // 0 = no limit
        #expect(AppSettings.overCap(spent: 0, cap: 0.40, unreadable: true), "unknown spending counts as reached")
        #expect(!AppSettings.overCap(spent: 0, cap: 0, unreadable: true), "but only when a limit is set")
    }

    /// Money: limits saved from the older $0.20–$2 choices move up onto $1–$10; "No limit" stays.
    @Test(arguments: [(0.0, 0.0), (0.2, 1.0), (0.6, 1.0), (1.0, 1.0), (2.0, 2.0), (4.0, 5.0), (25.0, 10.0)])
    func oldDailyLimitsMoveToCurrentChoices(saved: Double, expected: Double) {
        #expect(AppSettings.currentCapChoice(saved) == expected)
    }

    /// Money: "Suggest variants" shows an honest price before the paid request.
    @Test func suggestionCostEstimate() {
        // Claude Sonnet 5.5 ($2 in / $10 out per million): 1,500 × 2 + 1,500 × 10 = $0.018.
        let sonnet = AppSettings.estimatedSuggestionCost(price: ModelPrice(input: 2, output: 10))
        #expect(abs(sonnet - 0.018) < 0.000_001)
        #expect(AppSettings.approximateCostText(sonnet).contains("0.02"))
        #expect(AppSettings.approximateCostText(sonnet).hasPrefix("~"))
        // Very cheap models don't show a misleading "$0.00".
        #expect(AppSettings.approximateCostText(AppSettings.estimatedSuggestionCost(price: ModelPrice(input: 0.3, output: 1.2))) == "<$0.01")
        #expect(AppSettings.estimatedSuggestionCost(price: ModelPrice(input: 0, output: 0)) == 0)
    }

    /// Money: typed-in prices can't switch off the daily limit by going negative.
    @Test func customPricesCannotBeNegative() {
        #expect(AppSettings.sanitizedPrice(-3) == 0)
        #expect(AppSettings.sanitizedPrice(.nan) == 0)
        #expect(AppSettings.sanitizedPrice(.infinity) == 0)
        #expect(AppSettings.sanitizedPrice(1.25) == 1.25)
    }

    /// Accuracy: Claude prices match Anthropic's list (rechecked 11 Nov 2026: Sonnet 5.5's cache reads are $0.10), and
    /// labels compare with the default (Sonnet).
    @Test func claudePricesMatchAnthropicList() throws {
        let models = AIProvider.claude.models
        let sonnet = try #require(models.first { $0.id == "claude-sonnet-5-5" })
        let opus = try #require(models.first { $0.id == "claude-opus-5-5" })
        let fable = try #require(models.first { $0.id == "claude-fable-5-2" })
        #expect(sonnet.price == ModelPrice(input: 2, output: 10, cachedInput: 0.1))
        #expect(opus.price == ModelPrice(input: 4, output: 20, cachedInput: 0.2))
        #expect(fable.price == ModelPrice(input: 8, output: 40, cachedInput: 0.2))
        #expect(opus.label.contains("\(Int(opus.price.input / sonnet.price.input))× cost"))
        #expect(fable.label.contains("\(Int(fable.price.input / sonnet.price.input))× cost"))
    }

    @Test func requestsAllowLongReplies() {
        let body = ClaudeClient.requestBody(system: "s", prompt: "p", schema: [:])
        #expect(body["max_tokens"] as? Int == 32000)
    }
}

/// Evidence caps, the devil's-advocate prompt, days seen and complaint snippets.
struct BestIdeaTests {
    private func cand(_ t: String, evidence: [Int]) -> KillerEngine.Candidate {
        .init(title: t, pitch: "", buyer: "", pricing: "", whyNow: "", oneWeekTest: "check", evidenceNumbers: evidence, sameAs: "")
    }

    @Test func evidenceUnlocksHighPainAndPayScores() {
        let review = KillerEngine.Review(title: "A", survives: true, objection: "", competitors: "", verdict: "",
                                         pain: 5, willingToPay: 5, timing: 4, gap: 4, fit: 4,
                                         buildability: 4, channelScore: 4)
        let items = [item("p", .painPoints), item("y", .ycombinator), item("g", .github)]
        // One supporting item allows a 4; a 5 needs two different ones.
        let withPain = KillerEngine.survivors(candidates: [cand("A", evidence: [1])], reviews: [review], items: items)
        #expect(withPain.first?.review.pain == 4 && withPain.first?.review.willingToPay == 4)
        let twoItems = items + [item("p2", .appReviews)]
        let withTwo = KillerEngine.survivors(candidates: [cand("A", evidence: [1, 4])], reviews: [review], items: twoItems)
        #expect(withTwo.first?.review.pain == 5 && withTwo.first?.review.willingToPay == 5)
        let withYC = KillerEngine.survivors(candidates: [cand("A", evidence: [2])], reviews: [review], items: items)
        #expect(withYC.first?.review.pain == 3 && withYC.first?.review.willingToPay == 4)
        let supplyOnly = KillerEngine.survivors(candidates: [cand("A", evidence: [3, 99])], reviews: [review], items: items)
        #expect(supplyOnly.first?.review.pain == 3 && supplyOnly.first?.review.willingToPay == 3)
    }

    @Test func critiqueSeesEvidenceAndTest() {
        let items = [FetchedItem(key: "p", source: .painPoints, title: "Our rostering is a spreadsheet nightmare",
                                 detail: "In thread: Ask HN", url: URL(string: "https://x.dev")!, score: 0, postedAt: .now)]
        var c = cand("Roster AI", evidence: [1])
        c.replaces = "Weekly spreadsheet rostering"
        let prompt = KillerEngine.critiquePrompt([c], items: items, aboutMe: "")
        #expect(prompt.contains("- [Pain points] Our rostering is a spreadsheet nightmare"))
        #expect(prompt.contains("One-week test: check"))
        #expect(prompt.contains("Replaces: Weekly spreadsheet rostering"))
        #expect(KillerEngine.critiqueInstructions.contains("Give a price only if you are sure of it, otherwise 0"))
    }

    @Test func ideasAreListedOnEveryDayTheyWereSeen() {
        let cal = Calendar.current
        let monday = cal.date(from: DateComponents(year: 2026, month: 10, day: 19, hour: 9))!
        let wednesday = cal.date(byAdding: .day, value: 2, to: monday)!
        let tuesday = cal.date(byAdding: .day, value: 1, to: monday)!
        let idea = KillerIdea(key: "a", title: "A")
        idea.firstSeen = monday; idea.lastSeen = monday
        // Before days were recorded: first and last day only.
        #expect(idea.wasSeen(on: monday) && !idea.wasSeen(on: wednesday))
        idea.recordSeen(on: wednesday)
        idea.lastSeen = wednesday
        idea.recordSeen(on: wednesday)   // same day twice is stored once
        #expect(idea.daysSeen.count == 2)
        #expect(idea.wasSeen(on: monday) && idea.wasSeen(on: wednesday) && !idea.wasSeen(on: tuesday))

        let strong = KillerIdea(key: "b", title: "B"); strong.firstSeen = wednesday; strong.lastSeen = wednesday; strong.pain = 5
        #expect(KillerIdea.seen(on: wednesday, in: [idea, strong]).map(\.key) == ["b", "a"])
        #expect(KillerIdea.seen(on: tuesday, in: [idea, strong]).isEmpty)
    }

    @Test func painCommentTitleKeepsTheComplaint() throws {
        let long = String(repeating: "Some unrelated context about my week. ", count: 10)
            + "Honestly QuickBooks is too expensive for what it does and I'd switch tomorrow."
        let json = try JSONSerialization.data(withJSONObject: ["hits": [["objectID": "1", "created_at_i": 1760000000,
                                                                         "comment_text": long, "story_title": "Ask HN"]]])
        let items = try HackerNewsFetcher.parse(json, as: .painPoints, around: PainPointsFetcher.plainPhrases)
        let title = try #require(items.first?.title)
        #expect(title.contains("too expensive"))
        #expect(title.count <= 220)
        #expect(!PainPointsFetcher.phrases.contains("\"is there a tool\""))
    }
}

/// Developer sources off by default and the money-making rules in the prompts.
struct BusinessFocusTests {
    @Test func developerSourcesOffByDefault() {
        #expect(!SourceKind.games.enabledByDefault)
        #expect(!SourceKind.devTo.enabledByDefault)
        #expect(!SourceKind.lobsters.enabledByDefault)
        #expect(!SourceKind.huggingFace.enabledByDefault)
        #expect(SourceKind.painPoints.enabledByDefault && SourceKind.wordpressReviews.enabledByDefault)
        // Builder-side sources and out-of-reach government contracts start off for a solo builder.
        #expect(!SourceKind.github.enabledByDefault && !SourceKind.hackerNews.enabledByDefault)
        #expect(!SourceKind.research.enabledByDefault && !SourceKind.ausTender.enabledByDefault)
        #expect(SourceKind.appReviews.enabledByDefault && !SourceKind.atlassian.enabledByDefault)
        #expect(SourceKind.consumerReviews.enabledByDefault && SourceKind.consumerReviews.signal == .demand)
        #expect(SourceKind.consumerReviews.rawValue == "consumerReviews", "stored in the database: never rename")
        #expect(SourceKind.vibeCode.enabledByDefault && SourceKind.fieldNotes.enabledByDefault)
    }

    /// Owner's decision (10 Nov 2026): buyers can be businesses or consumers, but the idea must make money.
    @Test func promptsAimAtBuyersWhoPay() {
        #expect(KillerEngine.generateInstructions.contains("At most 1 of the 5 may be a tool for software developers"))
        #expect(KillerEngine.generateInstructions.contains("Someone must pay for it"))
        #expect(KillerEngine.generateInstructions.contains("or a consumer"))
        #expect(KillerEngine.critiqueInstructions.contains("no clear buyer who would pay"))
        // Source labels in prompts must match SourceKind.label.
        for text in [KillerEngine.generateInstructions, Prompts.themeInstructions] {
            #expect(text.contains("\"\(SourceKind.consumerReviews.label)\"") && text.contains("\"\(SourceKind.wordpressReviews.label)\""))
            #expect(!text.contains("\"\(SourceKind.ycombinator.label)\""), "no longer read")
        }
        for text in [KillerEngine.generateInstructions, KillerEngine.critiqueInstructions, Prompts.themeInstructions] {
            #expect(!text.contains("Never hobbyists or consumers") && !text.contains("consumer novelties"))
        }
        let required = (((KillerEngine.candidateSchema["properties"] as? [String: Any])?["ideas"] as? [String: Any])?["items"] as? [String: Any])?["required"] as? [String]
        #expect(required?.contains("replaces") == true)
    }
}

/// Look-back windows and scan defaults.
struct ScanSettingsTests {
    @Test func windowsAndDefaults() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(DigestService.windowStart(days: 14, now: now) == now.addingTimeInterval(-14 * 86400))
        #expect(AppSettings.defaultTrendWindowDays == 7)
        #expect(AppSettings.defaultPainWindowDays == 14)
        #expect(AppSettings.defaultClaudeMaxItems == 300)
        let opus = AppSettings.refreshReferencePrice
        #expect(AppSettings.estimatedRefreshCost(items: 300, price: opus).lowerBound
                < AppSettings.estimatedRefreshCost(items: 500, price: opus).lowerBound)
    }

    /// The refresh estimate follows the chosen model's price, and a free refresh says so. Compares dollars,
    /// because the currency text depends on the device's region ("$0.45" or "USD 0.45").
    @Test(arguments: [
        (ModelPrice(input: 4, output: 20), 0.453),    // Claude Opus: the measured reference
        (ModelPrice(input: 2, output: 10), 0.2265),   // Claude Sonnet, GPT-6.1 Sol
        (ModelPrice(input: 10, output: 50), 1.1325),  // GPT-6 Astra
        (ModelPrice(input: 0, output: 0), 0),         // free-within-limits models
    ] as [(ModelPrice, Double)])
    func refreshEstimateFollowsModelPrice(price: ModelPrice, dollars: Double) {
        let high = AppSettings.estimatedRefreshCost(items: 300, price: price).upperBound
        #expect(abs(high - dollars) < 0.001)
        #expect(AppSettings.refreshCostText(items: 300, price: price) == AppSettings.approximateCostText(high))
    }

    @Test func refreshWithoutPaidModelIsFree() {
        #expect(AppSettings.refreshCostText(items: 300, price: nil) == "Free")
    }
}

/// iPad layout: lists keep the system margins until the window is wider than the readable column.
struct ReadableWidthTests {
    @Test(arguments: [(CGFloat(390), CGFloat(0)), (700, 0), (1032, 166), (1366, 333)])
    func listMarginCentresAReadableColumn(width: CGFloat, margin: CGFloat) {
        #expect(abs(ReadableListMargins.margin(for: width) - margin) < 0.001)
    }
}
