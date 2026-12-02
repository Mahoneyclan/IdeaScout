// TargetFinderTests.swift
// The two-layer scan (plan `docs/plans/two-layer-scan.md`, stage 2): step 1's candidates, the checks after step 2
// that keep a target (a price on a page a search returned, a user's complaint from another site), picking at most 5
// across areas, and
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
    /// Step 1 keeps any named app; its price and complaints are kept only with links the search returned, and only
    /// users' words count.
    @Test func stepOneKeepsEveryNamedAppAndOnlyRealEvidence() throws {
        let json = #"{"targets":["# + [
            target("Gingr", evidence: evidence("complaint", "https://reddit.example/r/groomers/1")),
            target("MadeUpLink", priceURL: "https://invented.example/pricing", evidence: evidence("complaint", "https://forum.example/t/2")),
            target("OnlyArticle", evidence: evidence("complaint", "https://listicle.example/best-apps", speaker: "article")),
            target("", evidence: evidence("complaint", "https://forum.example/t/2")),
        ].joined(separator: ",") + "]}"
        let checked = try TargetFinder.check(reply(json), sources: sources, area: "Dog groomers")
        #expect(checked.targets.map(\.tool.name) == ["Gingr", "MadeUpLink", "OnlyArticle"])
        #expect(checked.rejected == ["A candidate with no app named"])
        #expect(checked.targets.map(\.tool.monthlyPrice) == [100, 0, 100], "no price without its page")
        #expect(checked.targets.map { $0.evidence.map(\.source) } == [[.webPaying, .webComplaints], [.webComplaints], [.webPaying]])
    }

    /// After step 2: a price on a returned page and a user's complaint from another site, from either step.
    @Test func confirmNeedsAPriceAndAUsersComplaintFromAnotherSite() {
        let url = URL(string: "https://forum.example/t/2")!
        func complaint(_ link: String) -> FetchedItem {
            FetchedItem(key: "web-" + link, source: .webComplaints, title: "Too dear", detail: "", url: URL(string: link)!,
                        score: 0, postedAt: .now)
        }
        func candidate(price: Double, evidence: [FetchedItem]) -> TargetFinder.Target {
            TargetFinder.Target(job: "j", who: "w", area: "a",
                                tool: Undercut.Target(name: "Gingr", monthlyPrice: price,
                                                      priceURL: price > 0 ? "https://gingr.example/pricing" : ""),
                                evidence: evidence, gathering: [])
        }
        let researchedPrice = Undercut.Research(target: Undercut.Target(name: "Gingr", plan: "Pro", monthlyPrice: 60,
                                                                        priceURL: "https://gingr.example/pricing"),
                                                items: [complaint(url.absoluteString)])
        let confirmed = try? TargetFinder.confirm(candidate(price: 0, evidence: []), research: researchedPrice).get()
        #expect(confirmed?.tool.monthlyPrice == 60 && confirmed?.evidence.map(\.source) == [.webPaying, .webComplaints],
                "step 2 found both")
        #expect(TargetFinder.confirm(candidate(price: 0, evidence: [complaint(url.absoluteString)]), research: nil)
                == .failure(.init("Gingr: no price found on the pages searched")))
        #expect(TargetFinder.confirm(candidate(price: 100, evidence: [complaint("https://gingr.example/blog")]), research: nil)
                == .failure(.init("Gingr: no complaint in users' own words found")), "the seller's own site doesn't count")
        #expect((try? TargetFinder.confirm(candidate(price: 100, evidence: [complaint(url.absoluteString)]), research: nil).get()) != nil,
                "a failed step 2 keeps step 1's evidence")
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
    @Test func reportNamesThePagesSitesAndReasons() {
        let report = TargetFinder.report(sources: sources, checked: ([], ["Gingr: no price found"]))
        #expect(report == "6 pages from 5 sites (gingr.example, forum.example, listicle.example, other.example, reddit.example). "
                + "Claude named 1 app.\n• Gingr: no price found")
    }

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
        let byDefault = DigestService(dependencies: .init(
            makeFetchers: { _ in [] }, makeSummarizer: { LLMSummarizer(client: ScriptedLLM(replies: [:])) },
            freeSummarizer: { KeywordSummarizer(topics: []) }, isOverDailyCap: { false }, needsConsent: { false },
            priceChecker: { searcher }))
        #expect(byDefault.twoLayerClients(area: "Dog groomers") != nil, "with Claude, every scan is the two-layer scan")
        #expect(service(searcher).twoLayerClients(area: "Dog groomers") != nil)
        #expect(service(searcher, on: false).twoLayerClients(area: "Dog groomers") == nil)
        #expect(service(searcher).twoLayerClients(area: " ") == nil, "any area has nothing to search for")
    }

    @Test func researchesEachTargetAndAFailureKeepsItsLayerOneEvidence() async throws {
        let research = #"{"app_plan":"Pro","price_per_month_usd":100,"price_url":"","summary":"s","findings":[{"kind":"complaint","title":"Too pricey","detail":"d","url":"https://forum.example/t/2","speaker":"user"}]}"#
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

    /// Candidates the research can't confirm stop the scan after step 2, before the idea step, saying why.
    @Test func unconfirmedAppsStopAfterResearch() async throws {
        let noComplaints = #"{"targets":["# + [target("Gingr", evidence: ""), target("PetExec", evidence: "")].joined(separator: ",") + "]}"
        let article = #"{"app_plan":"","price_per_month_usd":0,"price_url":"","summary":"s","findings":[{"kind":"complaint","title":"Best apps","detail":"d","url":"https://listicle.example/best-apps","speaker":"article"}]}"#
        let s = service(ScriptedSearch(formatted: ["Find targets": .success(noComplaints), "Dig into targets": .success(article)]))
        let clients = try #require(s.twoLayerClients(area: "Dog groomers"))
        #expect(await s.findAndResearchTargets(area: "Dog groomers", writer: clients.writer, searcher: clients.searcher) == nil)
        #expect(s.lastError?.contains("• Gingr: no complaint in users' own words found") == true)
        #expect(s.live.state(3) == .skipped("an earlier step didn't work"))
    }

    /// Money: too few candidates stops before layer 2's paid research, with a plain reason.
    @Test func tooLittleFoundStopsBeforeLayerTwo() async throws {
        let one = #"{"targets":["# + target("Gingr", evidence: evidence("complaint", "https://reddit.example/r/groomers/1")) + "]}"
        let s = service(ScriptedSearch(formatted: ["Find targets": .success(one)]))
        let clients = try #require(s.twoLayerClients(area: "Dog groomers"))
        #expect(await s.findAndResearchTargets(area: "Dog groomers", writer: clients.writer, searcher: clients.searcher) == nil)
        #expect(s.lastError?.hasPrefix("Too little found") == true)
        #expect(s.lastError?.contains("What the search found:") == true, "says what the search found, so the cause can be seen")
        #expect(s.live.state(2) == .skipped("an earlier step didn't work"))
    }
}
