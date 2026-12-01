// TargetFinderTests.swift
// The two-layer scan (plan `docs/plans/two-layer-scan.md`, stage 2): the checks that keep a target (a named product,
// a price on a page the search returned, a user's complaint from another site), picking at most 5 across areas, and
// the service steps with a scripted web search (stopping before the paid layer 2 when too little is found, a failed
// target keeping its layer-1 evidence). Offline: recorded sample replies, no network.

import Foundation
import Testing
@testable import IdeaScout

private func reply(_ json: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": json]], "stop_reason": "end_turn"])
}

/// One target in the format call's shape.
private func target(_ tool: String, price: Double = 100, priceURL: String = "https://gingr.example/pricing",
                    evidence: String) -> String {
    #"{"job":"Groomers book appointments daily","who":"Dog groomers","tool":"\#(tool)","plan":"Pro","price_per_month_usd":\#(price),"price_url":"\#(priceURL)","evidence":[\#(evidence)]}"#
}

private func evidence(_ kind: String, _ url: String, speaker: String = "user") -> String {
    #"{"kind":"\#(kind)","text":"No-shows cost us","url":"\#(url)","speaker":"\#(speaker)"}"#
}

private let sources: Set<String> = ["https://gingr.example/pricing", "https://gingr.example/blog", "https://reddit.example/r/groomers/1",
                                    "https://forum.example/t/2", "https://listicle.example/best-apps", "https://other.example/pricing"]

struct TargetFinderRuleTests {
    @Test func onlyRealTargetsAreKept() throws {
        let json = #"{"targets":["# + [
            target("Gingr", evidence: evidence("complaint", "https://reddit.example/r/groomers/1")),                 // kept
            target("NoPrice", price: 0, evidence: evidence("complaint", "https://forum.example/t/2")),              // no price
            target("MadeUpLink", priceURL: "https://invented.example/pricing", evidence: evidence("complaint", "https://forum.example/t/2")),
            target("OnlyVendor", evidence: evidence("complaint", "https://gingr.example/blog")),                     // seller's own site
            target("OnlyArticle", priceURL: "https://other.example/pricing",
                   evidence: evidence("complaint", "https://listicle.example/best-apps", speaker: "article")),       // not users
            target("", evidence: evidence("complaint", "https://forum.example/t/2")),                                 // no name
        ].joined(separator: ",") + "]}"
        let found = try TargetFinder.parse(reply(json), sources: sources, area: "Dog groomers")
        #expect(found.map(\.tool.name) == ["Gingr"])
        let kept = try #require(found.first)
        #expect(kept.tool.monthlyPrice == 100 && kept.tool.priceURL == "https://gingr.example/pricing")
        #expect(kept.evidence.map(\.source) == [.webPaying, .webComplaints], "the price page and the user's complaint")
    }

    @Test func workaroundsCountAndGatheringPlacesAreKeptForTheChannel() throws {
        let json = #"{"targets":["# + target("Gingr", evidence: [
            evidence("workaround", "https://forum.example/t/2"), evidence("gathering", "https://reddit.example/r/groomers/1"),
        ].joined(separator: ",")) + "]}"
        let kept = try #require(try TargetFinder.parse(reply(json), sources: sources, area: "Dog groomers").first)
        #expect(kept.evidence.last?.detail == "Workaround" && kept.gathering == ["No-shows cost us"])
        let theme = TargetFinder.theme(kept, items: kept.evidence)
        #expect(theme.isTarget && theme.isPainCluster && theme.workaround == "No-shows cost us")
        #expect(theme.paySignals == "Pay Gingr $100/mo (Pro)")
    }

    private func make(_ tool: String, area: String) -> TargetFinder.Target {
        TargetFinder.Target(job: "j", who: "w", area: area, tool: Undercut.Target(name: tool), evidence: [], gathering: [])
    }

    /// "Scan all": round-robin across areas, so each area gets at least one target while there's room; at most 5.
    @Test func pickSharesTargetsAcrossAreasAndSkipsRepeatedTools() {
        let groomers = ["A", "B", "C", "D"].map { make($0, area: "Groomers") }
        let cafes = ["a", "E"].map { make($0, area: "Cafés") }
        #expect(TargetFinder.pick([groomers, cafes]).map(\.tool.name) == ["A", "B", "E", "C", "D"], "Cafés' \"a\" is the same tool as \"A\"")
        #expect(TargetFinder.pick([groomers + groomers]).count == 4, "the same tool is researched once")
    }
}

/// A web search stand-in: one search reply for every search, and a format reply per feature.
private struct ScriptedSearch: WebSearchClient, LLMClient {
    let provider = AIProvider.claude
    let model = "test-haiku"
    var formatted: [String: Result<String, LLMHTTPError>]

    func searchWeb(system: String, prompt: String, maxSearches: Int, blockedDomains: [String], feature: String) async throws -> WebSearchReply {
        WebSearchReply(text: "research", sources: sources)
    }

    func complete(system: String, prompt: String, schema: [String: Any], effort: String, feature: String) async throws -> Data {
        switch formatted[feature] {
        case .success(let json)?: return try reply(json)
        case .failure(let error)?: throw error
        case nil: throw SummarizerError.unavailable
        }
    }
}

@MainActor
struct TwoLayerServiceTests {
    private func service(_ searcher: ScriptedSearch, on: Bool = true) -> DigestService {
        DigestService(dependencies: .init(
            makeFetchers: { _ in [] },
            makeSummarizer: { LLMSummarizer(client: ScriptedLLM(replies: [:])) },
            freeSummarizer: { KeywordSummarizer(topics: []) },
            isOverDailyCap: { false }, needsConsent: { false },
            priceChecker: { searcher }, twoLayer: { on }))
    }

    private let twoTargets = #"{"targets":["# + [
        target("Gingr", evidence: evidence("complaint", "https://reddit.example/r/groomers/1")),
        target("PetExec", priceURL: "https://other.example/pricing", evidence: evidence("complaint", "https://forum.example/t/2")),
    ].joined(separator: ",") + "]}"

    @Test func usedOnlyWithTheSwitchOnAndAnArea() {
        let searcher = ScriptedSearch(formatted: [:])
        #expect(service(searcher).twoLayerClients(area: "Dog groomers") != nil)
        #expect(service(searcher, on: false).twoLayerClients(area: "Dog groomers") == nil)
        #expect(service(searcher).twoLayerClients(area: " ") == nil, "any area has nothing to search for")
    }

    @Test func researchesEachTargetAndAFailureKeepsItsLayerOneEvidence() async throws {
        let research = #"{"app_plan":"Pro","price_per_month_usd":100,"price_url":"","summary":"s","findings":[{"kind":"complaint","title":"Too pricey","detail":"d","url":"https://forum.example/t/2"}]}"#
        let s = service(ScriptedSearch(formatted: ["Find targets": .success(twoTargets), "Dig into targets": .success(research)]))
        let clients = try #require(s.twoLayerClients(area: "Dog groomers"))
        let found = try #require(await s.findAndResearchTargets(area: "Dog groomers", writer: clients.writer, searcher: clients.searcher))
        #expect(found.themes.count == 2 && found.themes.allSatisfy(\.isTarget))
        #expect(Set(found.trends.batch.map(\.key)).count == found.trends.batch.count, "one item per page across targets")
        #expect(s.live.twoLayer && s.live.targets.count == 2)

        let failing = service(ScriptedSearch(formatted: ["Find targets": .success(twoTargets),
                                                         "Dig into targets": .failure(LLMHTTPError(status: 529, retryAfter: nil, detail: ""))]))
        let failingClients = try #require(failing.twoLayerClients(area: "Dog groomers"))
        let kept = try #require(await failing.findAndResearchTargets(area: "Dog groomers", writer: failingClients.writer,
                                                                     searcher: failingClients.searcher))
        #expect(kept.themes.count == 2 && kept.trends.warnings.count == 2)
    }

    /// Money: too few real targets stops before layer 2's paid research, with a plain reason.
    @Test func tooLittleFoundStopsBeforeLayerTwo() async throws {
        let one = #"{"targets":["# + target("Gingr", evidence: evidence("complaint", "https://reddit.example/r/groomers/1")) + "]}"
        let s = service(ScriptedSearch(formatted: ["Find targets": .success(one)]))
        let clients = try #require(s.twoLayerClients(area: "Dog groomers"))
        #expect(await s.findAndResearchTargets(area: "Dog groomers", writer: clients.writer, searcher: clients.searcher) == nil)
        #expect(s.lastError?.hasPrefix("Too little found") == true)
        #expect(s.live.state(2) == .skipped("an earlier step didn't work"))
    }
}
