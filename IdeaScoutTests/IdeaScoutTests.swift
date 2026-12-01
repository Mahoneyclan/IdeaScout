// IdeaScoutTests.swift
// Unit tests (Swift Testing): source parsing, theme building, selection, Claude, Keychain, ranking and games.
// The other suites are in the files beside this one, split by subject. They run inside the app on a real iPhone (the simulator on the development
// Mac hangs) and make no network calls: every source parser and AI reply is tested against small
// hand-written samples of the real formats. Keychain tests use a separate test service so they never
// touch the user's saved keys.

import Foundation
import Testing
import SwiftData
@testable import IdeaScout

/// Hacker News, GitHub parsing.
struct SourceParsingTests {
    @Test func parsesShowHN() throws {
        let json = """
        {"hits":[
          {"objectID":"1","title":"Show HN: My agent","url":"https://a.dev","points":42,"created_at_i":1760000000,"story_text":"<p>Hello &amp; welcome</p>"},
          {"objectID":"2","title":"Show HN: No link","url":null,"points":null,"created_at_i":1760000000,"story_text":null},
          {"objectID":"3","title":null,"url":null,"points":1,"created_at_i":1760000000}
        ]}
        """
        let items = try HackerNewsFetcher.parse(Data(json.utf8), as: .hackerNews)
        #expect(items.count == 2)
        #expect(items[0].title == "My agent")
        #expect(items[0].detail == "Hello & welcome")
        #expect(items[0].score == 42)
        #expect(items[1].url.absoluteString == "https://news.ycombinator.com/item?id=2")
    }

    @Test func parsesGitHub() throws {
        let json = """
        {"items":[{"id":9,"full_name":"me/tool","html_url":"https://github.com/me/tool","description":"A tool",
                   "stargazers_count":120,"created_at":"2026-10-15T08:00:00Z"}]}
        """
        let items = try GitHubFetcher.parse(Data(json.utf8), as: .vibeCode)
        #expect(items == [FetchedItem(key: "gh-9", source: .vibeCode, title: "me/tool", detail: "A tool",
                                      url: URL(string: "https://github.com/me/tool")!, score: 120,
                                      postedAt: ISO8601DateFormatter().date(from: "2026-10-15T08:00:00Z")!)])
    }

}

/// Matching AI drafts to items, the catch-all, and keyword grouping.
struct ThemeBuilderTests {
    @Test func dropsBadNumbersAndDuplicatesAndCollectsLeftovers() {
        let items = [item("a"), item("b"), item("c"), item("d")]
        let drafts = [
            ThemeDraft(title: "One", summary: "s", opportunities: ["x"], itemNumbers: [1, 2, 99, 0]),
            ThemeDraft(title: "Two", summary: "s", opportunities: [], itemNumbers: [2, 3]),
            ThemeDraft(title: "Empty", summary: "s", opportunities: [], itemNumbers: [1]),
        ]
        let built = ThemeBuilder.assemble(drafts, items: items)
        #expect(built.map(\.title) == ["One", "Two", "Other projects"])
        #expect(built[0].items.map(\.key) == ["a", "b"])
        #expect(built[0].opportunities == ["x"])
        #expect(built[1].items.map(\.key) == ["c"])
        #expect(built[2].items.map(\.key) == ["d"])
    }

    @Test func keywordFallbackGroupsByTopic() async throws {
        let items = [item("a", title: "An MCP server"), item("b", title: "LLM router"), item("c", title: "Cat photos")]
        let drafts = try await KeywordSummarizer(topics: ["llm", "mcp"]).themes(for: items)
        #expect(drafts.map(\.title) == ["Llm", "Mcp"])
        #expect(drafts.map(\.itemNumbers) == [[2], [1]])
    }

    @Test(arguments: [
        (2, true, 0, "Grouped by your topics instead."),
        (0, true, 0, "None of today's items mention your topics, so there are no trends today."),
        (0, false, 1, "You haven't set any topics, so there are no trends today. 1 item that isn't in English was left out."),
        (1, true, 3, "Grouped by your topics instead. 3 items that aren't in English were left out."),
    ])
    func keywordFallbackNoteSaysWhatHappened(groups: Int, hasTopics: Bool, leftOut: Int, expected: String) {
        #expect(DigestWarning.keywordFallbackNote(groups: groups, hasTopics: hasTopics, leftOut: leftOut) == expected)
    }
}

/// De-duplication, per-source selection and background-refresh timing.
struct DigestSelectionTests {
    @Test func dedupesByKeyAndLink() {
        let items = [item("a"), item("a"), item("b", url: "https://x.com"), item("c", url: "https://X.com")]
        #expect(DigestService.dedupe(items).map(\.key) == ["a", "b"])
    }

    @Test func selectsTopItemsPerSourceInterleaved() {
        let items = [item("g1", .github, score: 1), item("g2", .github, score: 5), item("g3", .github, score: 3),
                     item("h1", .hackerNews, score: 10)]
        #expect(DigestService.select(items, perSource: 2).map(\.key) == ["g2", "h1", "g3"])
    }

    /// Within a source, items mentioning the interest area come first, then by score.
    @Test func itemsAboutTheInterestAreaAreReadFirst() {
        let items = [item("g1", .github, score: 9, title: "A chat bot"), item("g2", .github, score: 1, title: "Quote builder for electricians"),
                     item("g3", .github, score: 5, title: "Another bot")]
        let words = AreaFocus.words(in: "Electrician quoting")
        #expect(DigestService.select(items, perSource: 2, areaWords: words).map(\.key) == ["g2", "g1"])
        #expect(DigestService.select(items, perSource: 2).map(\.key) == ["g1", "g3"])
    }

    @Test(arguments: [("Electrician quoting", ["electrician", "quot"]), ("", []), ("Apps for small business", []),
                      ("Home cooks, home cooks!", ["home", "cook"])])
    func interestAreaWords(area: String, words: [String]) {
        #expect(AreaFocus.words(in: area) == words)
    }
}

/// Claude request shape and parsing of trend replies, including refusals.
struct ClaudeTests {
    @Test func requestUsesModelSchemaAndFallback() throws {
        let body = ClaudeClient.requestBody(system: "sys", prompt: "hi", schema: LLMSummarizer.themeSchema)
        #expect(body["model"] as? String == "claude-sonnet-5-5")
        #expect(body["fallbacks"] as? String == "default")
        let config = try #require(body["output_config"] as? [String: Any])
        let format = try #require(config["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect(JSONSerialization.isValidJSONObject(body))
    }

    @Test func parsesThemesFromTextBlock() throws {
        let inner = #"{"themes":[{"title":"Agents","summary":"S","opportunities":["Do X"],"item_numbers":[1,3],"novelty":0,"novelty_reason":"","viability":0,"viability_reason":"","opportunity_gap":0,"opportunity_gap_reason":""}]}"#
        let response: [String: Any] = [
            "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": inner]],
            "stop_reason": "end_turn",
        ]
        let drafts = try LLMSummarizer.parseThemes(JSONSerialization.data(withJSONObject: response))
        #expect(drafts == [ThemeDraft(title: "Agents", summary: "S", opportunities: ["Do X"], itemNumbers: [1, 3])])
    }

    @Test func refusalThrows() throws {
        let response: [String: Any] = ["content": [], "stop_reason": "refusal"]
        let data = try JSONSerialization.data(withJSONObject: response)
        #expect(throws: SummarizerError.self) { try LLMSummarizer.parseThemes(data) }
    }

    @Test func promptIncludesNotes() {
        let text = Prompts.ideaText(IdeaBrief(title: "Tool", detail: "Does things", note: "For nurses"))
        #expect(text.contains("For nurses"))
    }
}

/// Saving and removing a secret (in a test-only Keychain service).
struct KeychainTests {
    /// Uses a separate test-only Keychain area so running tests never touches the user's real keys.
    static let testService = "com.mahoney.IdeaScout.tests"

    @Test func roundTrip() {
        Keychain.set("test-value", for: .openaiAPIKey, service: Self.testService)
        #expect(Keychain.get(.openaiAPIKey, service: Self.testService) == "test-value")
        // Saving again replaces the entry in place.
        #expect(Keychain.set("newer-value", for: .openaiAPIKey, service: Self.testService))
        #expect(Keychain.get(.openaiAPIKey, service: Self.testService) == "newer-value")
        Keychain.set(nil, for: .openaiAPIKey, service: Self.testService)
        #expect(Keychain.get(.openaiAPIKey, service: Self.testService) == nil)
    }
}

/// Weighted overall scores, momentum and score clamping.
struct RankingTests {
    @Test func overallIsWeightedAndSkipsMissingScores() {
        let scores = ThemeScores(novelty: 5, momentum: 1, viability: 0, gap: 3)
        #expect(scores.overall(RankWeights()) == 3.0)                                  // (5+1+3)/3, viability unscored
        #expect(scores.overall(RankWeights(novelty: 2, momentum: 0, viability: 1, gap: 1)) == 13.0 / 3.0)
        #expect(ThemeScores().overall(RankWeights()) == nil)
    }

    @Test func momentumRewardsTopItemsWithinTheirSource() {
        let all = [item("a", .github, score: 100), item("b", .github, score: 10), item("c", .github, score: 1),
                   item("h", .hackerNews, score: 3)]
        let strong = Ranking.momentum(of: [all[0]], among: all)
        let weak = Ranking.momentum(of: [all[2]], among: all)
        #expect(strong.score > weak.score)
        #expect((1...5).contains(strong.score) && (1...5).contains(weak.score))
        #expect(strong.reason.contains("1 project"))
    }

    @Test func builderAddsScoresClampsAndMarksCatchAll() {
        let items = [item("a"), item("b")]
        let draft = ThemeDraft(title: "T", summary: "s", opportunities: [], itemNumbers: [1],
                               novelty: 9, viability: 3, gap: -1, reasons: ScoreReasons(novelty: "new"))
        let built = ThemeBuilder.assemble([draft], items: items)
        #expect(built[0].scores.novelty == 5)
        #expect(built[0].scores.gap == 0)
        #expect(built[0].scores.momentum > 0)
        #expect(!built[0].reasons.momentum.isEmpty)
        #expect(built[1].isCatchAll)
    }

    @Test func claudeParsesScores() throws {
        let inner = #"{"themes":[{"title":"A","summary":"S","opportunities":[],"item_numbers":[1],"novelty":4,"novelty_reason":"n","viability":2,"viability_reason":"v","opportunity_gap":5,"opportunity_gap_reason":"g"}]}"#
        let response: [String: Any] = ["content": [["type": "text", "text": inner]], "stop_reason": "end_turn"]
        let draft = try #require(try LLMSummarizer.parseThemes(JSONSerialization.data(withJSONObject: response)).first)
        #expect((draft.novelty, draft.viability, draft.gap) == (4, 2, 5))
        #expect(draft.reasons.gap == "g")
    }
}

/// The "flesh out" prompt for saved projects.
struct FleshOutPromptTests {
    @Test func includesIdeaNotesScoresAndExtensions() {
        let stored = Item(item("gh-1", .github, title: "me/mealbot"))
        let idea = Idea(from: stored)
        idea.note = "For nurses on night shifts"
        idea.novelty = 4
        idea.opportunityGap = 5
        idea.extensions = ["Sync with rosters"]
        let prompt = Prompts.fleshOut(idea)
        #expect(prompt.contains("Idea: me/mealbot"))
        #expect(prompt.contains("My angle / notes: For nurses on night shifts"))
        #expect(prompt.contains("Novelty 4/5, Opportunity gap 5/5"))
        #expect(prompt.contains("- Sync with rosters"))
        #expect(prompt.hasSuffix(Prompts.pastedPromptNotice))
        #expect(prompt.contains("7. The next three concrete steps"))
    }
}

/// Hugging Face, DEV, the product filter and item-list formatting.
struct NewSourceTests {
    @Test func parsesHuggingFaceSpaces() throws {
        let json = """
        [{"id":"me/talkbot","likes":50,"trendingScore":221,"createdAt":"2026-10-14T23:23:19.000Z",
          "cardData":{"title":"Talk Bot","short_description":"Voice agent demo"}},
         {"id":"you/plain","likes":3,"createdAt":"2026-10-10T01:00:00.000Z"},
         {"id":"they/half","likes":9,"trendingScore":78.5,"createdAt":"2026-11-09T01:00:00.000Z"}]
        """
        let items = try HuggingFaceFetcher.parse(Data(json.utf8))
        #expect(items.count == 3)
        #expect(items[0].title == "Talk Bot")
        #expect(items[0].score == 221)
        #expect(items[0].url.absoluteString == "https://huggingface.co/spaces/me/talkbot")
        #expect(items[1].title == "you/plain")
        #expect(items[1].score == 3)
        #expect(items[2].score == 79, "a decimal trending score (seen 10 Nov 2026) must not break the source")
    }

    @Test func parsesDevTo() throws {
        let json = """
        [{"id":5,"title":"I built a CRM for plumbers","description":"Side project","url":"https://dev.to/a/crm",
          "positive_reactions_count":131,"published_at":"2026-10-18T10:55:38Z"}]
        """
        let items = try DevToFetcher.parse(Data(json.utf8))
        #expect(items.map(\.key) == ["dev-5"])
        #expect(items[0].score == 131)
    }

    @Test func productFilterDropsNoise() {
        #expect(!ProductFilter.isProductShaped(item("a", title: "me/awesome-llm-list")))
        #expect(!ProductFilter.isProductShaped(item("b", title: "my dotfiles")))
        #expect(ProductFilter.isProductShaped(item("c", title: "Invoice agent for freelancers")))
    }

    @Test func promptMarksNewItemsAndScores() {
        let fresh = FetchedItem(key: "n", source: .devTo, title: "Fresh", detail: "", url: URL(string: "https://x.dev")!,
                                score: 12, postedAt: .now)
        let list = Prompts.itemList([fresh], detailLimit: 50)
        #expect(list == "1. [Supply · DEV #showdev, score 12, new] Fresh")
    }

    @Test func momentumRewardsFreshness() {
        let old = Date.now.addingTimeInterval(-6 * 86_400)
        func make(_ k: String, _ date: Date) -> FetchedItem {
            FetchedItem(key: k, source: .github, title: k, detail: "", url: URL(string: "https://x/\(k)")!, score: 10, postedAt: date)
        }
        let all = [make("a", .now), make("b", .now), make("c", old), make("d", old)]
        #expect(Ranking.momentum(of: [all[0], all[1]], among: all).score
                >= Ranking.momentum(of: [all[2], all[3]], among: all).score)
    }
}

/// itch.io and Steam parsing.
struct GamesSourceTests {
    @Test func parsesItchFeed() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel><title>itch</title>
        <item><title>CellZ [Free]</title><plainTitle>CellZ</plainTitle><link>https://dev.itch.io/cellz</link>
        <description><![CDATA[<p>Eat molecules &amp; evolve.</p>]]></description>
        <createDate>Mon, 19 Oct 2026 11:39:19 GMT</createDate></item>
        </channel></rss>
        """
        let items = try ItchFeed.parse(Data(xml.utf8))
        #expect(items.count == 1)
        #expect(items[0].title == "CellZ")
        #expect(items[0].detail == "Eat molecules & evolve.")
        #expect(items[0].key == "itch-dev.itch.io/cellz")
        #expect(items[0].source == .games)
    }

    @Test func parsesSteamFeaturedAndSkipsDuplicatesAndNonGames() throws {
        let json = """
        {"coming_soon":{"items":[{"id":1,"name":"Reshine","type":0},{"id":2,"name":"Soundtrack","type":1}]},
         "new_releases":{"items":[{"id":1,"name":"Reshine","type":0},{"id":3,"name":"Sky Farm","type":0}]}}
        """
        #expect(try SteamStore.parseFeatured(Data(json.utf8)).map(\.name) == ["Reshine", "Sky Farm"])
    }
}
