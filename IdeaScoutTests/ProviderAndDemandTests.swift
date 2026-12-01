// ProviderAndDemandTests.swift
// Demand sources, AI provider choice, saved ideas, purchases and consent. Split from IdeaScoutTests.swift for size.

import Foundation
import Testing
import SwiftData
@testable import IdeaScout

/// Demand sources, signal-based selection, pain clusters and noise.
struct DemandSourceTests {
    @Test func fieldNotesBecomeDemandItems() {
        let items = FieldNotesFetcher.items(from: "Timesheets re-keyed into SAP\n\n  Meter data chased by email  ", postedAt: .now)
        #expect(items.map(\.title) == ["Timesheets re-keyed into SAP", "Meter data chased by email"])
        #expect(items.allSatisfy { $0.source == .fieldNotes && $0.source.signal == .demand })
        #expect(Set(items.map(\.key)).count == 2)
    }

    @Test func parsesTopGrossingChartAndRotatesApps() throws {
        let chart = """
        {"feed":{"entry":[{"im:name":{"label":"LinkedIn"},"id":{"label":"x","attributes":{"im:id":"1"}}},
                          {"im:name":{"label":"Xero"},"id":{"label":"x","attributes":{"im:id":"2"}}}]}}
        """
        let apps = try AppReviewsFetcher.parseChart(Data(chart.utf8), country: "au", genre: "Business")
        #expect(apps.map(\.name) == ["LinkedIn", "Xero"])
        #expect(apps[1].rank == 2)
    }

    @Test func keepsOnlyRecentLowStarReviews() throws {
        let json = """
        {"feed":{"entry":[
          {"id":{"label":"1"},"title":{"label":"Too expensive now"},"content":{"label":"Price doubled, moving to a spreadsheet"},"im:rating":{"label":"1"},"updated":{"label":"2026-10-20T10:00:00-07:00"}},
          {"id":{"label":"2"},"title":{"label":"Great"},"content":{"label":"Love it"},"im:rating":{"label":"5"},"updated":{"label":"2026-10-20T10:00:00-07:00"}},
          {"id":{"label":"3"},"title":{"label":"Old moan"},"content":{"label":"Bad"},"im:rating":{"label":"2"},"updated":{"label":"2025-01-01T10:00:00-07:00"}}]}}
        """
        let app = AppReviewsFetcher.App(id: "9", name: "Xero", country: "au", genre: "Business", rank: 7)
        let since = ISO8601DateFormatter().date(from: "2026-10-01T00:00:00Z")!
        let items = try AppReviewsFetcher.parseReviews(Data(json.utf8), app: app, since: since)
        #expect(items.count == 1)
        #expect(items[0].title == "Xero: Too expensive now")
        #expect(items[0].detail.hasPrefix("★1 review (#7 top-grossing Business, AU): Price doubled"))
    }

    @Test func parsesAtlassianAddons() throws {
        let json = """
        {"_embedded":{"addons":[{"id":"5","name":"Daily Worklog","tagLine":"Log time fast","_links":{"alternate":{"href":"/apps/5/daily-worklog"}},
          "_embedded":{"categories":[{"name":"Time tracking"}],"distribution":{"totalInstalls":12}}}]}}
        """
        let items = try AtlassianFetcher.parse(Data(json.utf8), label: "new", postedAt: .now)
        #expect(items.first?.title == "Daily Worklog")
        #expect(items.first?.detail == "Log time fast (new Jira/Confluence app, 12 installs; Time tracking)")
        #expect(items.first?.url.absoluteString == "https://marketplace.atlassian.com/apps/5/daily-worklog")
    }

    @Test func keepsOnlyITContractsFromAusTender() throws {
        let json = """
        {"releases":[
          {"parties":[{"name":"Hays","roles":["supplier"]},{"name":"MDBA","roles":["procuringEntity"]}],
           "contracts":[{"id":"CN1","description":"Temporary personnel","items":[{"classification":{"id":"80111600"}}],"value":{"amount":"473917.25"}}]},
          {"parties":[{"name":"Acme IT","roles":["supplier"]},{"name":"Dept of Energy","roles":["procuringEntity"]}],
           "contracts":[{"id":"CN2","description":"Asset management software licences","dateSigned":"2026-10-21T23:23:09Z","items":[{"classification":{"id":"43231500"}}],"value":{"amount":"250000"}}]}],
         "links":{"next":"https://api.tenders.gov.au/next"}}
        """
        let page = try AusTenderFetcher.parse(Data(json.utf8))
        #expect(page.items.map(\.title) == ["Asset management software licences"])
        #expect(page.items[0].detail == "Dept of Energy paid AUD \(250000.formatted()) to Acme IT")
        #expect(page.items[0].score == 250)
        #expect(page.next?.absoluteString == "https://api.tenders.gov.au/next")
    }

    @Test func selectionReservesSharesBySignal() {
        let supply = (0..<200).map { item("s\($0)", .github) }
        let demand = (0..<50).map { item("d\($0)", .painPoints) }
        let timing = (0..<10).map { item("t\($0)", .ycombinator) }
        let notes = [item("n1", .fieldNotes)]
        let out = DigestService.selectBySignal(supply + demand + timing + notes, maxItems: 101)
        #expect(out.count == 101)
        #expect(out.first?.source == .fieldNotes)
        let bySignal = Dictionary(grouping: out.dropFirst(), by: \.source.signal).mapValues(\.count)
        // 100 slots: demand 40, supply 40, timing 20; timing has only 10, so the spare goes to demand first.
        #expect(bySignal[.demand] == 50)
        #expect(bySignal[.timing] == 10)
        #expect(bySignal[.supply] == 40)
    }

    @Test func clustersAndNoiseAreAssembled() throws {
        let inner = #"{"themes":[],"translations":[],"pain_clusters":[{"title":"Re-keying timesheets","buyer":"Payroll officer at a contractor firm","workaround":"Excel every Friday","pay_signals":"none seen","summary":"s","item_numbers":[1,2]}],"noise_numbers":[3]}"#
        let data = try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": inner]], "stop_reason": "end_turn"])
        let clusters = try LLMSummarizer.parseClusters(data)
        #expect(clusters.first?.isPainCluster == true)
        let built = ThemeBuilder.assemble(clusters, items: [item("a", .painPoints), item("b", .fieldNotes), item("c"), item("d")],
                                          noise: try LLMSummarizer.parseNoise(data))
        #expect(built.first?.isPainCluster == true && built.first?.buyer == "Payroll officer at a contractor firm")
        #expect(built.first?.scores == ThemeScores())
        #expect(built.last?.isCatchAll == true && built.last?.items.map(\.key) == ["d"])
        let required = LLMSummarizer.themeSchema["required"] as? [String]
        #expect(required == ["themes", "translations", "pain_clusters", "noise_numbers"])
    }

    @Test func complaintsUnlockPainAndPayScores() {
        let review = KillerEngine.Review(title: "A", survives: true, objection: "", competitors: "", verdict: "",
                                         pain: 5, willingToPay: 5, timing: 4, gap: 4, fit: 4,
                                         buildability: 4, channelScore: 4)
        let capped = KillerEngine.capped(review, evidence: [item("r", .appReviews), item("r2", .appReviews)])
        #expect(capped.pain == 5 && capped.willingToPay == 5)
        let tender = KillerEngine.capped(review, evidence: [item("t", .ausTender)])
        #expect(tender.pain == 3 && tender.willingToPay == 4)
    }

    @Test func demandItemsKeepMoreText() {
        let long = String(repeating: "x", count: 400)
        let d = FetchedItem(key: "d", source: .appReviews, title: "T", detail: long, url: URL(string: "https://x.dev")!, score: 0, postedAt: .distantPast)
        let s = FetchedItem(key: "s", source: .github, title: "T", detail: long, url: URL(string: "https://y.dev")!, score: 0, postedAt: .distantPast)
        let lines = Prompts.itemList([d, s], detailLimit: 200).split(separator: "\n")
        #expect(lines[0].hasPrefix("1. [Demand · App Store complaints] T"))
        #expect(lines[0].filter { $0 == "x" }.count == 300)
        #expect(lines[1].filter { $0 == "x" }.count == 140)
    }
}

/// Provider catalogue, OpenAI-style requests per model, reply conversion and costs.
struct ProviderChoiceTests {
    private let schema: [String: Any] = ["type": "object", "properties": ["a": ["type": "string"]], "required": ["a"],
                                         "additionalProperties": false]

    @Test func everyCloudProviderHasARecommendedModelKeyAndAddress() {
        for provider in AIProvider.allCases where provider.isCloud {
            #expect(!provider.recommendedModel.isEmpty)
            #expect(provider.keychainKey != nil)
            if provider != .claude { #expect(provider.chatURL != nil) }
        }
        #expect(AIProvider.claude.recommendedModel == ScanStep.mixedModel, "Mixed is the default (owner, 13 Nov 2026)")
        #expect(AIProvider.claude.models.map(\.id)
                == [ScanStep.mixedModel, "claude-sonnet-5-5", "claude-haiku-5-5", "claude-opus-5-5", "claude-fable-5-2"])
        #expect(AIProvider.openai.recommendedModel == "gpt-6.1-sol")
        #expect(Set(AIProvider.allCases.compactMap(\.keychainKey)).count == 9)
        #expect(AIProvider.grok.recommendedModel == "grok-4.3")
        #expect(AIProvider.deepseek.recommendedModel == "deepseek-flash")
        #expect(AIProvider.gemini.models.map(\.id).contains("gemma-4-31b-it"))
        #expect(AIProvider.kimi.country == "China" && AIProvider.claude.country == "USA")
    }

    @Test func strictSchemaRequestForOpenAIStyleProviders() throws {
        let body = OpenAICompatibleClient.requestBody(provider: .openai, model: "gpt-6.1-sol", system: "sys", prompt: "hi",
                                                      schema: schema, effort: "high")
        let format = try #require(body["response_format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect((format["json_schema"] as? [String: Any])?["strict"] as? Bool == true)
        #expect(body["max_completion_tokens"] as? Int == 32000)
        #expect(body["reasoning_effort"] as? String == "high")
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.map { $0["role"] } == ["system", "user"])

        let grok = OpenAICompatibleClient.requestBody(provider: .grok, model: "grok-4.3", system: "s", prompt: "p", schema: schema, effort: "high")
        #expect(grok["max_tokens"] as? Int == 32000)
        #expect(grok["reasoning_effort"] == nil)
        let minimal = OpenAICompatibleClient.requestBody(provider: .openai, model: "m", system: "s", prompt: "p", schema: schema,
                                                         effort: "high", optionalSettings: false)
        #expect(minimal["reasoning_effort"] == nil && minimal["max_completion_tokens"] == nil)
    }

    @Test func deepSeekGetsJSONModeWithSchemaInInstructions() throws {
        let body = OpenAICompatibleClient.requestBody(provider: .deepseek, model: "deepseek-flash", system: "sys", prompt: "hi",
                                                      schema: schema, effort: "medium")
        #expect((body["response_format"] as? [String: Any])?["type"] as? String == "json_object")
        let system = try #require((body["messages"] as? [[String: String]])?.first?["content"])
        #expect(system.contains("JSON schema"))
        #expect(system.contains("\"additionalProperties\":false"))
    }

    @Test func gemmaGetsInstructionsInTheUserMessageAndNoJSONSetting() throws {
        let body = OpenAICompatibleClient.requestBody(provider: .gemini, model: "gemma-4-31b-it", system: "sys", prompt: "hi",
                                                      schema: schema, effort: "high")
        #expect(body["response_format"] == nil && body["reasoning_effort"] == nil)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.count == 1 && messages[0]["role"] == "user")
        #expect(messages[0]["content"]?.hasPrefix("sys") == true && messages[0]["content"]?.hasSuffix("hi") == true)
        let argon = OpenAICompatibleClient.requestBody(provider: .gemini, model: "gemini-4-argon", system: "s", prompt: "p",
                                                       schema: schema, effort: "high")
        #expect((argon["response_format"] as? [String: Any])?["type"] as? String == "json_schema")
        let kimi = OpenAICompatibleClient.requestBody(provider: .kimi, model: "kimi-k3", system: "s", prompt: "p", schema: schema, effort: "high")
        #expect((kimi["response_format"] as? [String: Any])?["type"] as? String == "json_object")
        #expect(kimi["reasoning_effort"] == nil)
    }

    @Test func convertsOpenAIStyleRepliesForTheParsers() throws {
        let reply = #"{"choices":[{"message":{"content":"```json\n{\"suggestions\":[\"a\"]}\n```"},"finish_reason":"stop"}],"usage":{"prompt_tokens":1000,"completion_tokens":200,"prompt_tokens_details":{"cached_tokens":400}}}"#
        let data = try OpenAICompatibleClient.convert(Data(reply.utf8))
        #expect(String(decoding: try LLMSummarizer.extractJSON(data), as: UTF8.self) == #"{"suggestions":["a"]}"#)
        let usage = try #require(UsageTracker.parseUsage(data))
        #expect(usage.input == 600 && usage.cacheRead == 400 && usage.output == 200)

        let cut = #"{"choices":[{"message":{"content":"{"},"finish_reason":"length"}]}"#
        #expect(throws: SummarizerError.self) { try LLMSummarizer.extractJSON(try OpenAICompatibleClient.convert(Data(cut.utf8))) }
        let refused = #"{"choices":[{"message":{"content":null,"refusal":"no"},"finish_reason":"stop"}]}"#
        #expect(throws: SummarizerError.self) { try LLMSummarizer.extractJSON(try OpenAICompatibleClient.convert(Data(refused.utf8))) }
    }

    @Test func costsUseTheChosenModelsPriceAndOldEntriesStillWork() throws {
        let price = ModelPrice(input: 2, output: 10)
        #expect(abs(price.cost(input: 1_000_000, output: 100_000) - 3.0) < 0.0001)
        let old = #"{"input":1000000,"output":0,"cacheWrite":0,"cacheRead":0,"calls":1}"#
        let decoded = try JSONDecoder().decode(UsageTracker.Usage.self, from: Data(old.utf8))
        #expect(abs(decoded.cost - 4.0) < 0.0001)   // Claude price for entries without stored dollars
        let mixed = decoded + UsageTracker.Usage(input: 1_000_000, calls: 1, dollars: 2.0)
        #expect(abs(mixed.cost - 6.0) < 0.0001)
    }

    @Test func geminiIntroductoryPriceEnds() {
        let nov = ISO8601DateFormatter().date(from: "2026-11-15T00:00:00Z")!
        let dec = ISO8601DateFormatter().date(from: "2026-12-02T00:00:00Z")!
        #expect(AIProvider.geminiArgonPrice(on: nov).input == 2)
        #expect(AIProvider.geminiArgonPrice(on: dec).input == 4)
    }

    @Test func digestQualityTreatsEveryCloudAIAlike() {
        #expect(DigestService.quality("Grok") == DigestService.quality("Claude"))
        #expect(!DigestService.shouldReplace(existing: "ChatGPT", with: "Keywords"))
        #expect(DigestService.shouldReplace(existing: "Apple on-device", with: "Gemini"))
    }
}

/// Saving and dismissing ideas.
struct SavedIdeaTests {
    @Test func savingAndDismissing() {
        let idea = KillerIdea(key: "a", title: "A")
        idea.toggleSaved()
        #expect(idea.isSaved && idea.savedAt != nil)
        idea.isDismissed = true
        #expect(idea.isSaved)   // dismissing keeps it in Saved
        idea.toggleSaved()
        #expect(!idea.isSaved && idea.savedAt == nil)
    }
}

/// Consent defaults, and the tips (owner, 17 Nov 2026): IDs match the StoreKit test file, smallest first.
struct StoreAndConsentTests {
    @Test func appleNeverNeedsConsent() {
        #expect(AppSettings.hasConsent(.apple))
        #expect(AppSettings.Keys.consent(.kimi) != AppSettings.Keys.consent(.claude))
    }

    @Test func tipIDsMatchTheTestFile() throws {
        // The StoreKit test file (bundled into the test target) must offer the same product IDs the app asks for,
        // and those must match App Store Connect (store/LISTING.md). They're permanent.
        #expect(TipStore.catalogue.map(\.id) == ["com.mahoney.IdeaScout.tip.small", "com.mahoney.IdeaScout.tip.medium",
                                                   "com.mahoney.IdeaScout.tip.large"])
        let bundle = try #require(Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") })
        let url = try #require(bundle.url(forResource: "IdeaScout", withExtension: "storekit"))
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(TipStore.catalogue.allSatisfy { text.contains($0.id) } && !text.contains("trial7"))
    }
}
