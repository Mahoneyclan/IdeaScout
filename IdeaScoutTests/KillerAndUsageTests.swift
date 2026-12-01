// KillerAndUsageTests.swift
// Killer ideas, cost tracking, English-only, the quality bar and more sources. Split from IdeaScoutTests.swift for size.

import Foundation
import Testing
import SwiftData
@testable import IdeaScout

/// Idea and review parsing, survivor selection, prompts and the leaderboard bonus.
struct KillerEngineTests {
    private func wrap(_ json: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": json]], "stop_reason": "end_turn"])
    }

    @Test func parsesCandidatesAndReviews() throws {
        let c = try KillerEngine.parseCandidates(wrap(#"{"ideas":[{"title":"Shift Meals","pitch":"p","buyer":"nurses","pricing":"$5/mo","why_now":"w","one_week_test":"t","evidence_numbers":[1],"same_as":""}]}"#))
        #expect(c.first?.title == "Shift Meals")
        let r = try KillerEngine.parseReviews(wrap(#"{"reviews":[{"title":"Shift Meals","survives":true,"objection":"o","competitors":"none found","verdict":"v","pain":4,"willing_to_pay":9,"timing":3,"gap":4,"fit":0}]}"#))
        #expect(r.first?.willingToPay == 5)
        #expect(r.first?.fit == 0)
        // An older-shaped reply has no buildability or channel score: they become 0, a weak spot.
        #expect(r.first?.buildability == 0 && r.first?.channelScore == 0)
        let full = try KillerEngine.parseReviews(wrap(#"{"reviews":[{"title":"A","survives":true,"objection":"o","competitors":"c","verdict":"v","pain":4,"willing_to_pay":4,"timing":3,"gap":4,"fit":3,"buildability":7,"channel_score":4,"evidence_needed":"e"}]}"#))
        #expect(full.first?.buildability == 5 && full.first?.channelScore == 4)
        let withChannel = try KillerEngine.parseCandidates(wrap(#"{"ideas":[{"title":"T","pitch":"p","buyer":"b","pricing":"$9","why_now":"w","one_week_test":"t","replaces":"r","channel":"Shopify App Store","evidence_numbers":[],"same_as":""}]}"#))
        #expect(withChannel.first?.channel == "Shopify App Store")
        #expect(c.first?.channel == "")
    }

    @Test func keepsSurvivorsBestFirstMaxThree() {
        func cand(_ t: String) -> KillerEngine.Candidate {
            .init(title: t, pitch: "", buyer: "", pricing: "", whyNow: "", oneWeekTest: "", evidenceNumbers: [], sameAs: "")
        }
        func rev(_ t: String, _ s: Bool, _ score: Int) -> KillerEngine.Review {
            .init(title: t, survives: s, objection: "", competitors: "", verdict: "", pain: score, willingToPay: score,
                  timing: score, gap: score, fit: score, buildability: score, channelScore: score)
        }
        let out = KillerEngine.survivors(candidates: [cand("A"), cand("B"), cand("C"), cand("D"), cand("E"), cand("F")],
                                         reviews: [rev("a", true, 3), rev("B", false, 5), rev("C", true, 3), rev("D", true, 2),
                                                   rev("E", true, 3), rev("F", true, 1)])
        // The devil's advocate rejected B, so it ranks below the ideas it backed; F isn't vibe-codable. At most three.
        #expect(Set(out.map(\.candidate.title)) == ["A", "C", "E"])
        // When few ideas are left, a rejected idea is kept, last, whatever its score.
        let few = KillerEngine.survivors(candidates: [cand("B"), cand("D"), cand("F")],
                                         reviews: [rev("B", false, 5), rev("D", true, 3), rev("F", true, 1)])
        #expect(few.map(\.candidate.title) == ["D", "B"])
    }

    @Test func promptIncludesProfileAndLeaderboard() {
        let p = KillerEngine.generatePrompt(.init(themes: [], items: [], aboutMe: "iOS dev", leaderboard: ["Shift Meals: p"]))
        #expect(p.contains("About me: iOS dev"))
        #expect(p.contains("- Shift Meals: p"))
    }

    /// Returning on more days earns no ranking bonus (owner, 13 Nov 2026): a stronger new idea stays on top.
    @Test func returningIdeasGetNoRankingBonus() {
        let old = KillerIdea(key: "old", title: "Old"), new = KillerIdea(key: "new", title: "New")
        old.engineVersion = 1; new.engineVersion = 1
        old.pain = 3; old.willingToPay = 3; old.timing = 3; old.gap = 3; old.fit = 3; old.buildability = 3; old.channelScore = 3
        new.pain = 4; new.willingToPay = 4; new.timing = 4; new.gap = 4; new.fit = 4; new.buildability = 4; new.channelScore = 4
        old.timesSeen = 20
        #expect(KillerIdea.ranksAbove(new, old) == (new.killerScore > old.killerScore))
        #expect(!KillerIdea.ranksAbove(old, new) || old.killerScore > new.killerScore)
        #expect(KillerIdea.key(for: "Shift Meals!") == KillerIdea.key(for: "shift meals"))
    }

    /// A dismissed idea comes back only with evidence it didn't have before.
    @Test(arguments: [([String](), ["a"], true), (["a"], ["a"], false), (["a"], [String](), false), (["a"], ["a", "b"], true)])
    func dismissedIdeasNeedNewEvidence(saved: [String], cited: [String], returns: Bool) {
        #expect(KillerIdea.returnsFromDismissal(saved: saved, cited: cited) == returns)
    }

    /// The Improve screen marks the version in use: the original until one is kept, then the kept round.
    @Test func versionInUseFollowsWhatWasKept() {
        let idea = KillerIdea(key: "k", title: "T")
        idea.pitch = "old pitch"; idea.buyer = "b"; idea.pricing = "$2"
        let original = IdeaVersion(idea)
        var round = original
        round.pitch = "new pitch"
        #expect(original.isInUse(by: idea, isOriginal: true) && !round.isInUse(by: idea, isOriginal: false))
        round.apply(to: idea); idea.improvedAt = .now
        #expect(!original.isInUse(by: idea, isOriginal: true) && round.isInUse(by: idea, isOriginal: false))
    }

    /// iPad comparison: a row counts as changed only if the words differ (not spacing or case); empty fields are left
    /// out; the round shown first is the kept one, otherwise the best-scoring.
    @Test func comparisonMarksRealChangesAndStartsOnTheRightRound() {
        let idea = KillerIdea(key: "k", title: "T")
        idea.pitch = "Chases  unpaid invoices"; idea.buyer = "Trades"; idea.pricing = "$9 a month"
        let original = IdeaVersion(idea)
        var better = original, worse = original
        better.pitch = "chases unpaid invoices"; better.buyer = "Sole traders"; better.pain = 5; better.gap = 5
        worse.pricing = "$4 once"
        let rows = ComparisonRow.rows(original: original, round: better)
        #expect(rows.first { $0.label == "Pitch" }?.changed == false && rows.first { $0.label == "Who pays" }?.changed == true)
        #expect(!rows.contains { $0.label == "Where to find buyers" })
        let run = IdeaImprover.Run(versions: [original, better, worse], stop: nil)
        #expect(ComparisonRow.initialRound(run, inUse: { _, _ in false }) == (better.score >= worse.score ? 1 : 2))
        #expect(ComparisonRow.initialRound(run, inUse: { _, index in index == 2 }) == 2)
    }

    @Test func parsesPainPointComment() throws {
        let json = #"{"hits":[{"objectID":"9","title":null,"url":null,"points":null,"created_at_i":1760000000,"comment_text":"I wish there was a tool for rosters","story_title":"Ask HN: Nurses"}]}"#
        let items = try HackerNewsFetcher.parse(Data(json.utf8), as: .painPoints)
        #expect(items.first?.title == "I wish there was a tool for rosters")
        #expect(items.first?.detail == "In thread: Ask HN: Nurses")
    }
}

/// Token costs and spending summaries.
struct UsageTrackerTests {
    @Test func parsesUsageAndCost() throws {
        let data = try JSONSerialization.data(withJSONObject: ["usage": ["input_tokens": 1_000_000, "output_tokens": 100_000,
                                                                         "cache_read_input_tokens": 0]])
        let usage = try #require(UsageTracker.parseUsage(data))
        #expect(usage.calls == 1)
        #expect(abs(usage.cost - 6.0) < 0.0001)   // $4 in + $2 out
    }

    @Test func summarisesTodayMonthAndFeatures() {
        let now = ISO8601DateFormatter().date(from: "2026-10-19T12:00:00Z")!
        let ledger: UsageTracker.Ledger = [
            UsageTracker.dayKey(now): ["Trends": .init(input: 1_000_000, calls: 1)],
            "2026-10-01": ["Killer ideas": .init(output: 100_000, calls: 1)],
            "2026-09-30": ["Trends": .init(input: 1_000_000, calls: 1)],
        ]
        let s = UsageTracker.summary(ledger, now: now)
        #expect(abs(s.today.cost - 4) < 0.0001)
        #expect(abs(s.thisMonth.cost - 6) < 0.0001)
        #expect(abs(s.allTime.cost - 10) < 0.0001)
        #expect(s.byFeatureThisMonth.map(\.feature) == ["Trends", "Killer ideas"])
    }
}

/// Translations and the English-language filter.
struct EnglishOnlyTests {
    @Test func appliesClaudeTranslations() throws {
        let inner = #"{"themes":[],"translations":[{"number":2,"title":"Video generator","description":"Makes short videos"}]}"#
        let data = try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": inner]], "stop_reason": "end_turn"])
        let translations = try LLMSummarizer.parseTranslations(data)
        let items = Translations.apply(translations, to: [item("a", title: "English tool"), item("b", title: "视频生成器")])
        #expect(items.map(\.title) == ["English tool", "Video generator"])
        #expect(items[1].detail == "Makes short videos")
    }

    @Test func languageFilterDropsClearlyForeignAndKeepsEnglishOrShortNames() {
        func make(_ title: String, _ detail: String) -> FetchedItem {
            FetchedItem(key: title, source: .huggingFace, title: title, detail: detail, url: URL(string: "https://x.dev")!,
                        score: 0, postedAt: .now)
        }
        #expect(!LanguageFilter.isEnglishOrUnclear(make("视频生成", "这是一个可以根据文字描述自动生成短视频的人工智能工具")))
        #expect(LanguageFilter.isEnglishOrUnclear(make("Invoice agent", "Automatically chases unpaid invoices for freelancers")))
        #expect(LanguageFilter.isEnglishOrUnclear(make("CellZ", "")))
    }

    @Test func schemaRequiresTranslations() {
        let required = LLMSummarizer.themeSchema["required"] as? [String]
        #expect(required?.contains("translations") == true)
    }
}

/// Near-misses are kept, the principles rank rather than drop (only vibe-codable is a must), and trends hidden below the bar.
struct QualityBarTests {
    private func cand(_ t: String) -> KillerEngine.Candidate {
        .init(title: t, pitch: "", buyer: "", pricing: "", whyNow: "", oneWeekTest: "", evidenceNumbers: [], sameAs: "")
    }

    /// Owner's decision (11 Nov 2026): the five principles score and rank; only "vibe-codable" drops an idea.
    @Test func principlesRankButOnlyVibeCodableDrops() {
        let strong = KillerEngine.Review(title: "Strong", survives: true, objection: "", competitors: "", verdict: "",
                                         pain: 4, willingToPay: 4, timing: 4, gap: 4, fit: 4,
                                         buildability: 4, channelScore: 4)
        let average = KillerEngine.Review(title: "Average", survives: true, objection: "", competitors: "", verdict: "",
                                          pain: 3, willingToPay: 3, timing: 3, gap: 3, fit: 3,
                                          buildability: 3, channelScore: 3)
        let weakSpot = KillerEngine.Review(title: "Weak spot", survives: true, objection: "", competitors: "", verdict: "",
                                           pain: 5, willingToPay: 1, timing: 5, gap: 5, fit: 5,
                                           buildability: 5, channelScore: 5)
        var hard = strong
        hard.title = "Hard to build"
        hard.buildability = 2
        let out = KillerEngine.survivors(candidates: [cand("Strong"), cand("Average"), cand("Weak spot"), cand("Hard to build")],
                                         reviews: [strong, average, weakSpot, hard])
        #expect(Set(out.map(\.candidate.title)) == ["Strong", "Average", "Weak spot"], "a weak spot no longer drops an idea")
        #expect(out.first?.candidate.title == "Strong")
        // Without pain-point evidence, pain and willingness to pay are capped at 3.
        #expect(out[0].review.pain == 3 && out[0].review.willingToPay == 3)
    }

    @Test func themeClearsBar() {
        let good = Theme(title: "Good", summary: "", order: 0, opportunities: [])
        good.apply(ThemeScores(novelty: 4, momentum: 4, viability: 4, gap: 4), ScoreReasons())
        let weak = Theme(title: "Weak", summary: "", order: 1, opportunities: [])
        weak.apply(ThemeScores(novelty: 2, momentum: 3, viability: 3, gap: 2), ScoreReasons())
        let unscored = Theme(title: "Keyword", summary: "", order: 2, opportunities: [])
        let other = Theme(title: "Other", summary: "", order: 3, opportunities: [])
        other.isCatchAll = true
        #expect(good.clears(3.5, weights: RankWeights()))
        #expect(!weak.clears(3.5, weights: RankWeights()))
        #expect(unscored.clears(3.5, weights: RankWeights()))
        #expect(!other.clears(3.5, weights: RankWeights()))
        #expect(other.clears(0, weights: RankWeights()))
    }
}

/// App Store top paid, research papers and Lobsters.
struct MoreSourcesTests {
    @Test func parsesAppStoreTopPaid() throws {
        let json = """
        {"feed":{"results":[{"id":"932747118","name":"Shadowrocket","artistName":"Shadow Launch","url":"https://apps.apple.com/us/app/id932747118","genres":[]},
                            {"id":"2","name":"AnkiMobile","url":"https://apps.apple.com/us/app/id2","genres":[{"name":"Education"}]}]}}
        """
        let items = try AppStoreFetcher.parse(Data(json.utf8), postedAt: .now)
        #expect(items.map(\.score) == [2, 1])
        #expect(items[0].detail == "#1 top paid iPhone app, by Shadow Launch")
        #expect(items[1].detail == "#2 top paid iPhone app in Education")
    }

    @Test func parsesDailyPapers() throws {
        let json = """
        [{"paper":{"id":"2610.22697","title":"Securing Agentic Browsing","summary":"Long abstract","ai_summary":"Short summary","upvotes":12},
          "publishedAt":"2026-10-14T20:00:00.000Z"}]
        """
        let items = try ResearchFetcher.parse(Data(json.utf8))
        #expect(items.first?.detail == "Short summary")
        #expect(items.first?.url.absoluteString == "https://huggingface.co/papers/2610.22697")
        #expect(items.first?.score == 12)
    }

    @Test func parsesLobstersWithOffsetDates() throws {
        let json = """
        [{"short_id":"ireiaf","title":"DelightQL","url":"","comments_url":"https://lobste.rs/s/ireiaf","score":7,
          "created_at":"2026-10-14T13:41:38.972-05:00","description_plain":"A query language"}]
        """
        let items = try LobstersFetcher.parse(Data(json.utf8))
        #expect(items.first?.url.absoluteString == "https://lobste.rs/s/ireiaf")
        let expected = ISO8601DateFormatter().date(from: "2026-10-14T18:41:38Z")!.addingTimeInterval(0.972)
        #expect(abs((items.first?.postedAt ?? .distantPast).timeIntervalSince(expected)) < 0.001)
    }
}
