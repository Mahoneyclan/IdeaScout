// RefreshRoutineTests.swift
// The whole refresh, end to end and offline, with stand-ins for sources and AI. Split from IdeaScoutTests.swift for size.

import Foundation
import Testing
import SwiftData
@testable import IdeaScout

// MARK: - Refresh routine (end to end, offline)

/// Tests the refresh rules with fake sources, a scripted AI and an in-memory database.
@MainActor
struct RefreshRoutineTests {
    // Items reach the AI as: 1 = pain point (demand comes first), 2 and 3 = GitHub.
    static let trends = #"{"themes":[{"title":"Invoice automation","summary":"s","opportunities":["o"],"item_numbers":[2,3],"novelty":4,"novelty_reason":"r","viability":4,"viability_reason":"r","opportunity_gap":4,"opportunity_gap_reason":"r"}],"translations":[],"pain_clusters":[{"title":"Chasing invoices","buyer":"Bookkeeper","workaround":"Email","pay_signals":"none seen","summary":"s","item_numbers":[1]}],"noise_numbers":[]}"#
    static let ideas = #"{"ideas":[{"title":"InvoiceChaser","pitch":"p","buyer":"b","pricing":"$49/mo","why_now":"w","one_week_test":"t","replaces":"r","channel":"Xero App Store","evidence_numbers":[1],"same_as":""}]}"#
    static let reviews = #"{"reviews":[{"title":"InvoiceChaser","survives":true,"objection":"o","competitors":"none found","verdict":"v","pain":4,"willing_to_pay":4,"timing":4,"gap":4,"fit":4,"buildability":4,"channel_score":4,"evidence_needed":"e"}]}"#

    struct Harness {
        let service: DigestService
        let context: ModelContext
        /// The area each refresh asked the sources for.
        let areas: AreaLog
    }

    /// Records the areas the sources were asked for.
    final class AreaLog { var list: [String] = [] }

    func harness(llm: ScriptedLLM?, overCap: Bool = false,
                         needsConsent: Bool = false, steps: [ScanStep: ScriptedLLM] = [:],
                         priceChecker: ScriptedPriceChecker? = nil, topics: [String] = ["invoice"],
                         quick: Bool = false) throws -> Harness {
        let container = try ModelContainer(for: Digest.self, Theme.self, Item.self, Idea.self, KillerIdea.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let fetchers: [any ItemFetcher] = [
            StubFetcher(kind: .painPoints, items: [item("p1", .painPoints, title: "I wish there was an invoice chaser")]),
            StubFetcher(kind: .github, items: [item("g1", .github, score: 50, title: "invoice bot"),
                                               item("g2", .github, score: 20, title: "billing agent")]),
        ]
        let areas = AreaLog()
        let deps = DigestService.Dependencies(
            makeFetchers: { area in areas.list.append(area); return fetchers },
            makeSummarizer: { llm.map { LLMSummarizer(client: $0) as any Summarizer } ?? KeywordSummarizer(topics: ["invoice"]) },
            freeSummarizer: { KeywordSummarizer(topics: ["invoice"]) },
            isOverDailyCap: { overCap },
            needsConsent: { needsConsent },
            stepClient: { steps[$0] },
            priceChecker: { priceChecker },
            topics: { topics },
            quickIdeas: { quick })
        let service = DigestService(dependencies: deps)
        service.container = container
        return Harness(service: service, context: container.mainContext, areas: areas)
    }

    func digests(_ h: Harness) throws -> [Digest] { try h.context.fetch(FetchDescriptor<Digest>()) }

    /// The web price check confirms a competitor's price when its link is one the search returned; a failed check
    /// leaves prices unconfirmed and says so, without stopping the refresh.
    @Test func priceCheckConfirmsPricesFromTheWeb() async throws {
        let replies = ["Trends": Result<String, LLMHTTPError>.success(Self.trends), "Killer ideas": .success(Self.ideas),
                       "Devil's advocate": .success(Self.reviews)]
        let found = WebSearchReply(text: "Chaser costs $40 a month.", sources: ["https://chaser.example/pricing"])
        let formatted = #"{"competitors":[{"name":"Chaser","cheapest_plan":"Starter","price_per_month_usd":40,"is_free":false,"url":"https://chaser.example/pricing"}]}"#
        let h = try harness(llm: ScriptedLLM(replies: replies), priceChecker: ScriptedPriceChecker(search: .success(found), formatted: formatted))
        await h.service.refresh(area: "")
        let idea = try #require(try h.context.fetch(FetchDescriptor<KillerIdea>()).first)
        #expect(idea.competitorList.first.map { $0.confirmed && $0.monthlyPrice == 40 && $0.url == "https://chaser.example/pricing" } == true)
        #expect(idea.monthlyPrice == 10, "with no price given, the idea gets the 25% cap of the checked $40 plan")
        // Each step's results are kept for the screen as they arrive (owner, 16 Nov 2026).
        #expect(h.service.live.itemCount > 0 && !h.service.live.sources.isEmpty, "step 1: items read per source")
        #expect(h.service.live.drafts.map(\.title) == ["InvoiceChaser"])
        #expect(h.service.live.drafts.first?.status == .backed, "steps 3-4: the draft shows the devil's advocate's verdict")
        // The checklist (owner, 18 Nov 2026): every step done, kept after the refresh with a summary.
        #expect((1...5).allSatisfy { if case .done = h.service.live.state($0) { true } else { false } })
        #expect(h.service.live.finishedAt != nil && h.service.live.summary().hasPrefix("Finished at"))

        let failing = try harness(llm: ScriptedLLM(replies: replies), priceChecker: ScriptedPriceChecker(
            search: .failure(LLMHTTPError(status: 529, retryAfter: nil, detail: "")), formatted: formatted))
        await failing.service.refresh(area: "")
        let digest = try #require(try digests(failing).first)
        #expect(digest.warnings.contains { $0.contains("weren't checked on the web") })
        #expect(try failing.context.fetch(FetchDescriptor<KillerIdea>()).first?.competitorList.contains(where: \.confirmed) == false)
    }

    /// With "Mixed", each step goes to its own model: a step sent to the wrong one finds no scripted reply and fails.
    @Test func mixedSendsEachStepToItsOwnModel() async throws {
        let h = try harness(llm: ScriptedLLM(replies: [:]), steps: [
            .reading: ScriptedLLM(replies: ["Trends": .success(Self.trends)]),
            .writing: ScriptedLLM(replies: ["Killer ideas": .success(Self.ideas)]),
            .judging: ScriptedLLM(replies: ["Devil's advocate": .success(Self.reviews)]),
        ])
        await h.service.refresh(area: "")
        #expect(try digests(h).first?.themeList.contains { $0.title == "Invoice automation" } == true)
        #expect(try h.context.fetch(FetchDescriptor<KillerIdea>()).map(\.title) == ["InvoiceChaser"])
    }

    @Test func fullRefreshSavesTrendsClustersAndIdeas() async throws {
        let h = try harness(llm: ScriptedLLM(replies: ["Trends": .success(Self.trends), "Killer ideas": .success(Self.ideas),
                                                       "Devil's advocate": .success(Self.reviews)]))
        await h.service.refresh(area: "")
        let digest = try #require(try digests(h).first)
        #expect(digest.summarizer == "Claude")
        #expect(digest.themeList.contains { $0.isPainCluster && $0.title == "Chasing invoices" })
        #expect(digest.themeList.contains { $0.title == "Invoice automation" && $0.itemList.count == 2 })
        let ideas = try h.context.fetch(FetchDescriptor<KillerIdea>())
        #expect(ideas.map(\.title) == ["InvoiceChaser"])
        #expect(ideas.first?.pain == 4)   // pain-point evidence allows a pain score above 3
        #expect(ideas.first?.channel == "Xero App Store" && ideas.first?.buildability == 4 && ideas.first?.channelScore == 4)
        #expect(h.service.lastError == nil && !h.service.isRefreshing)
    }

    /// Each interest area keeps its own scan for the day (owner, 29 Nov 2026): scanning a second area leaves the first
    /// area's scan alone, the sources are asked about the area being scanned, and the area is saved on the scan and its
    /// ideas. Scanning the same area again (any capitals) replaces only that area's scan. (The areas mention invoices,
    /// because the classic scan keeps only items about the area; owner, 1 Dec 2026.)
    @Test func eachAreaKeepsItsOwnScan() async throws {
        let h = try harness(llm: ScriptedLLM(replies: ["Trends": .success(Self.trends), "Killer ideas": .success(Self.ideas),
                                                       "Devil's advocate": .success(Self.reviews)]))
        await h.service.refresh(area: "Invoicing for bookkeepers")
        await h.service.refresh(area: "Invoicing for dog groomers")
        #expect(try digests(h).map(\.area).sorted() == ["Invoicing for bookkeepers", "Invoicing for dog groomers"])
        #expect(try h.context.fetch(FetchDescriptor<KillerIdea>()).first?.area == "Invoicing for dog groomers")
        await h.service.refresh(area: " invoicing for bookkeepers")
        #expect(h.areas.list == ["Invoicing for bookkeepers", "Invoicing for dog groomers", "invoicing for bookkeepers"])
        #expect(try digests(h).map(\.area).sorted() == ["Invoicing for dog groomers", "invoicing for bookkeepers"])
        #expect(try h.context.fetch(FetchDescriptor<KillerIdea>()).first?.area == "invoicing for bookkeepers")
    }

    /// Complaints and trends must be about the searched area (owner, 1 Dec 2026): when the free sources have nothing
    /// about it, the classic scan stops and says so instead of writing ideas from unrelated items, and nothing is saved.
    @Test func classicScanWithNothingAboutTheAreaStops() async throws {
        let h = try harness(llm: ScriptedLLM(replies: ["Trends": .success(Self.trends)]))
        await h.service.refresh(area: "Hobby beekeepers")
        #expect(try digests(h).isEmpty)
        #expect(h.service.lastError?.hasPrefix("Little found about Hobby beekeepers") == true)
    }

    /// Two ideas whose titles give the same key in one batch become one idea: the later updates the earlier and
    /// keeps its evidence, instead of a second insert replacing it.
    @Test func sameTitleTwiceInOneBatchMergesIntoOneIdea() async throws {
        let twice = #"{"ideas":[{"title":"InvoiceChaser","pitch":"p1","buyer":"b","pricing":"$49/mo","why_now":"w","one_week_test":"t","replaces":"r","channel":"Xero App Store","evidence_numbers":[1],"same_as":""},"#
            + #"{"title":"Invoice Chaser","pitch":"p2","buyer":"b","pricing":"$49/mo","why_now":"w","one_week_test":"t","replaces":"r","channel":"Xero App Store","evidence_numbers":[],"same_as":""}]}"#
        let h = try harness(llm: ScriptedLLM(replies: ["Trends": .success(Self.trends), "Killer ideas": .success(twice),
                                                       "Devil's advocate": .success(Self.reviews)]))
        await h.service.refresh(area: "")
        let ideas = try h.context.fetch(FetchDescriptor<KillerIdea>())
        #expect(ideas.count == 1)
        #expect(ideas.first?.pitch == "p2")
        #expect(ideas.first?.evidenceTitles.isEmpty == false)
        #expect(h.service.lastError == nil)
    }

    /// An idea the AI marks as the same as an earlier one (`same_as`) updates that idea, found by key without
    /// loading the rest; unrelated ideas are left alone.
    @Test func returningIdeaUpdatesTheEarlierOneOnly() async throws {
        let h = try harness(llm: ScriptedLLM(replies: ["Trends": .success(Self.trends),
                                                       "Killer ideas": .success(Self.ideas.replacingOccurrences(of: #""same_as":"""#, with: #""same_as":"Chase My Invoices""#)),
                                                       "Devil's advocate": .success(Self.reviews)]))
        let earlier = KillerIdea(key: KillerIdea.key(for: "Chase My Invoices"), title: "Chase My Invoices")
        earlier.lastSeen = .now.addingTimeInterval(-2 * 86400)
        let other = KillerIdea(key: KillerIdea.key(for: "Roster Helper"), title: "Roster Helper")
        other.pitch = "unchanged"
        h.context.insert(earlier); h.context.insert(other)
        try h.context.save()
        await h.service.refresh(area: "")
        let ideas = try h.context.fetch(FetchDescriptor<KillerIdea>())
        #expect(ideas.count == 2)
        #expect(earlier.timesSeen == 2 && earlier.pitch == "p" && earlier.title == "Chase My Invoices")
        #expect(other.pitch == "unchanged")
    }

    /// A dismissed idea proposed again with the same evidence stays dismissed and unchanged; with new evidence it
    /// returns, labelled. The idea step is told which ideas were dismissed.
    @Test func dismissedIdeaReturnsOnlyWithNewEvidence() async throws {
        let llm = ScriptedLLM(replies: ["Trends": .success(Self.trends), "Killer ideas": .success(Self.ideas),
                                        "Devil's advocate": .success(Self.reviews)])
        let h = try harness(llm: llm)
        await h.service.refresh(area: "")
        let idea = try #require(try h.context.fetch(FetchDescriptor<KillerIdea>()).first)
        idea.isDismissed = true; idea.pitch = "kept as dismissed"
        try h.context.save()

        await h.service.refresh(area: "")
        #expect(idea.isDismissed && idea.pitch == "kept as dismissed" && !idea.backWithNewEvidence)
        #expect(DigestService.leaderboardLine(idea).hasSuffix("[dismissed by the user]"))

        idea.evidenceURLs = []
        try h.context.save()
        await h.service.refresh(area: "")
        #expect(!idea.isDismissed && idea.pitch == "p" && idea.backWithNewEvidence)
    }

    @Test func aiFailureFallsBackToKeywordsWithAPlainWarning() async throws {
        let h = try harness(llm: ScriptedLLM(replies: ["Trends": .failure(LLMHTTPError(provider: "Claude", status: 503,
                                                                                         retryAfter: nil, detail: "req_123"))]))
        await h.service.refresh(area: "")
        let digest = try #require(try digests(h).first)
        #expect(digest.summarizer == "Keywords")
        let parts = digest.warnings.map(DigestWarning.parts)
        #expect(parts.contains { $0.message.contains("busy") && $0.details?.contains("req_123") == true })
        #expect(digest.warnings.contains { $0.contains("Killer ideas skipped") })
        // The checklist says what happened: keywords used, the idea steps skipped with the reason.
        guard case .done(let line) = h.service.live.state(2) else { Issue.record("step 2 should be done"); return }
        #expect(line.contains("grouped by keyword"))
        #expect(h.service.live.state(3) == .skipped("the Claude summary failed") && h.service.live.state(5) == .skipped("the Claude summary failed"))
    }

    @Test func aiFailureSaysPlainlyWhenNoItemMatchesTheTopics() async throws {
        let h = try harness(llm: ScriptedLLM(replies: ["Trends": .failure(LLMHTTPError(provider: "Claude", status: 503,
                                                                                         retryAfter: nil, detail: ""))]),
                            topics: ["cat photos"])
        await h.service.refresh(area: "")
        let digest = try #require(try digests(h).first)
        let message = try #require(digest.warnings.map { DigestWarning.parts($0).message }.first { $0.contains("summary failed") })
        #expect(!message.contains("Grouped by"))
        #expect(message.contains("no trends today"))
        guard case .done(let line) = h.service.live.state(2) else { Issue.record("step 2 should be done"); return }
        #expect(!line.contains("grouped by keyword"))
    }

    @Test func aWeakerResultNeverReplacesTodaysBetterDigest() async throws {
        let h = try harness(llm: ScriptedLLM(replies: ["Trends": .failure(LLMHTTPError(status: 500, retryAfter: nil, detail: ""))]))
        h.context.insert(Digest(day: Calendar.current.startOfDay(for: .now), summarizer: "Claude"))
        try h.context.save()
        await h.service.refresh(area: "")
        let all = try digests(h)
        #expect(all.count == 1 && all.first?.summarizer == "Claude")
        #expect(all.first?.warnings.contains { $0.contains("Kept the earlier Claude scan") } == true)
        #expect(h.service.lastError?.contains("Kept the earlier") == true)
    }

    @Test func spendingLimitSwitchesToTheFreeOptionAndSkipsIdeas() async throws {
        let h = try harness(llm: ScriptedLLM(replies: ["Trends": .success(Self.trends)]), overCap: true)
        await h.service.refresh(area: "")
        let digest = try #require(try digests(h).first)
        #expect(digest.summarizer == "Keywords")
        #expect(digest.warnings.contains { $0.contains("spending limit") })
        #expect(try h.context.fetch(FetchDescriptor<KillerIdea>()).isEmpty)
    }

    @Test func missingConsentIsReported() async throws {
        let h = try harness(llm: nil, needsConsent: true)
        await h.service.refresh(area: "")
        let digest = try #require(try digests(h).first)
        #expect(digest.warnings.contains { $0.contains("haven't agreed to share data") })
        #expect(digest.warnings.contains { $0.contains("Killer ideas need a cloud AI") })
    }
}
