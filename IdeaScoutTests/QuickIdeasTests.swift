// QuickIdeasTests.swift
// Quick ideas (plan `docs/plans/quick-ideas.md`, "Q1 now"; owner, 2 Dec 2026): reading the 5 ideas, the web look-up's
// one check (a link must be a page the search returned, matched by site and path), the card's lines, the order, and
// the quick scan end to end: ideas are saved even when the look-up finds nothing or fails. Offline: scripted replies.

import Foundation
import SwiftData
import Testing
@testable import IdeaScout

private func reply(_ json: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": json]], "stop_reason": "end_turn"])
}

private func idea(_ title: String, size: String = "Small", tool: String = "Cursor", features: String = #"["a","b"]"#) -> String {
    #"{"title":"\#(title)","pitch":"p","problem":"pr","who":"w","features":\#(features),"money":"m","why":"y","size":"\#(size)","tool":"\#(tool)"}"#
}

struct QuickIdeasTests {
    /// AI output is untrusted: at most 5 ideas and 6 features, no repeats or ideas already shown, unknown sizes and
    /// tools dropped, links removed from text.
    @Test func parseCleansAndLimits() throws {
        let many = (1...7).map { "\"f\($0)\"" }.joined(separator: ",")
        let json = #"{"ideas":["# + [
            idea("GroomBook https://spam.example", features: "[\(many)]"), idea("Groom Book"), idea("Shown"),
            idea("", size: "Huge"), idea("A", size: "Huge", tool: "Xcode"), idea("B"), idea("C"), idea("D"), idea("E"),
        ].joined(separator: ",") + "]}"
        let ideas = try QuickIdeas.parse(reply(json), avoid: [KillerIdea.key(for: "Shown")])
        #expect(ideas.map(\.title) == ["GroomBook", "A", "B", "C", "D"], "repeat, shown and untitled ideas dropped; 5 at most")
        #expect(ideas[0].features.count == 6)
        #expect(ideas[1].size == "" && ideas[1].tool == "")
        #expect(ideas.map(\.rank) == [0, 1, 2, 3, 4] && ideas.allSatisfy { !$0.looked })
    }

    @Test(arguments: [
        ("https://www.Reddit.com/r/dogs/1/?utm_source=x&id=3#top", "reddit.com/r/dogs/1?id=3"),
        ("http://moego.pet/pricing/", "moego.pet/pricing"),
        ("not a link", nil),
    ])
    func linkKeyIgnoresSchemeWwwAndTracking(link: String, expected: String?) {
        #expect(QuickIdeas.linkKey(link) == expected)
    }

    /// The only check: a link must be a page the search returned. A price is information, never a test.
    @Test func lookUpKeepsOnlyReturnedLinks() throws {
        let ideas = try QuickIdeas.parse(reply(#"{"ideas":["# + [idea("A"), idea("B"), idea("C")].joined(separator: ",") + "]}"))
        let json = #"""
        {"ideas":[
         {"number":1,"closest_app":"MoeGo","closest_url":"https://moego.pet/pricing?utm_source=x","price":"US$49 a month",
          "voices":[{"text":"Too dear","url":"http://www.reddit.com/r/doggrooming/1"},{"text":"Made up","url":"https://invented.example/x"},
                    {"text":"Again","url":"https://reddit.com/r/doggrooming/1/"}]},
         {"number":2,"closest_app":"Ghost","closest_url":"https://invented.example/ghost","price":"","voices":[]},
         {"number":9,"closest_app":"Out of range","closest_url":"https://moego.pet/pricing","price":"","voices":[]}]}
        """#
        let found = try QuickIdeas.addLookUp(reply(json), sources: ["https://www.moego.pet/pricing/", "https://reddit.com/r/doggrooming/1"],
                                             to: ideas)
        #expect(found.allSatisfy { $0.looked }, "every idea is marked as looked up, found or not")
        #expect(found[0].closest == QuickIdeas.Closest(name: "MoeGo", url: "https://moego.pet/pricing?utm_source=x", price: "US$49 a month"))
        #expect(found[0].voices.map(\.text) == ["Too dear", "Again"], "one per link as written; the made-up link dropped")
        #expect(found[1].closest == nil, "a link the search never returned is dropped")
        #expect(found[2].closest == nil && found[2].voices.isEmpty)
    }

    @Test func cardLines() {
        var quick = QuickIdeas.Idea(title: "A", pitch: "", problem: "", who: "", features: [], money: "", why: "", size: "",
                                    tool: "", rank: 0, closest: nil, voices: [], looked: false)
        #expect(QuickLabels.lines(quick).isEmpty, "nothing before the look-up")
        quick.looked = true
        #expect(QuickLabels.lines(quick) == ["No close app found on the web"])
        quick.closest = .init(name: "MoeGo", url: "https://www.moego.pet/pricing", price: "US$49 a month")
        quick.voices = [.init(text: "Too dear", url: "https://reddit.com/r/x")]
        #expect(QuickLabels.lines(quick) == ["Closest app: MoeGo · US$49 a month · moego.pet", "People say: “Too dear” (reddit.com)"])
    }

    @Test @MainActor func checkedIdeasRankAboveQuickOnesInTheAIsOrder() {
        func make(_ title: String, checked: Bool, rank: Int) -> KillerIdea {
            let idea = KillerIdea(key: KillerIdea.key(for: title), title: title)
            idea.checked = checked
            idea.quick = .init(title: title, pitch: "", problem: "", who: "", features: [], money: "", why: "", size: "", tool: "",
                               rank: rank, closest: nil, voices: [], looked: false)
            return idea
        }
        let sorted = [make("Second", checked: false, rank: 1), make("Checked", checked: true, rank: 0),
                      make("First", checked: false, rank: 0)].sorted(by: KillerIdea.ranksAbove)
        #expect(sorted.map(\.title) == ["Checked", "First", "Second"])
    }
}

/// The quick scan end to end, with the refresh harness.
extension RefreshRoutineTests {
    static let quickIdeas = #"{"ideas":["# + [idea("GroomBook"), idea("CoatLog"), idea("InvoiceChaser")].joined(separator: ",") + "]}"
    static let lookUp = #"{"ideas":[{"number":1,"closest_app":"MoeGo","closest_url":"https://moego.example/pricing","price":"","voices":[]}]}"#

    @Test func quickScanSavesIdeasAndAddsTheLookUp() async throws {
        let checker = ScriptedPriceChecker(search: .success(WebSearchReply(text: "r", sources: ["https://moego.example/pricing"])),
                                           formatted: Self.lookUp)
        let h = try harness(llm: ScriptedLLM(replies: ["Quick ideas": .success(Self.quickIdeas)]), priceChecker: checker, quick: true)
        // An idea that already had the full check keeps it when a quick scan suggests it again.
        let earlier = KillerIdea(key: KillerIdea.key(for: "InvoiceChaser"), title: "InvoiceChaser")
        earlier.engineVersion = 1
        h.context.insert(earlier)
        await h.service.refresh(area: "Dog groomers")
        let ideas = try h.context.fetch(FetchDescriptor<KillerIdea>())
        let quick = ideas.filter { !$0.checked }.sorted(by: KillerIdea.ranksAbove)
        #expect(quick.map(\.title) == ["GroomBook", "CoatLog"])
        #expect(quick.first?.quick?.closest?.name == "MoeGo" && quick.allSatisfy { $0.quick?.looked == true })
        #expect(earlier.checked && earlier.quickJSON.isEmpty && earlier.area == "Dog groomers")
        #expect(try digests(h).count == 1 && h.service.lastError == nil && h.areas.list.isEmpty, "no feeds are read")
        #expect(h.service.live.quick && h.service.live.state(2) == .done("Closest app found for 1 of 3 ideas; what people say for 0"))
    }

    /// The look-up never removes ideas: without web search it's skipped, and when it fails the ideas stay, with a note.
    @Test func ideasStayWhenTheLookUpIsMissingOrFails() async throws {
        let llm = ScriptedLLM(replies: ["Quick ideas": .success(Self.quickIdeas)])
        let noSearch = try harness(llm: llm, quick: true)
        await noSearch.service.refresh(area: "Dog groomers")
        #expect(try noSearch.context.fetch(FetchDescriptor<KillerIdea>()).count == 3)
        #expect(noSearch.service.live.state(2) == .skipped("only Claude can search the web"))

        let failing = ScriptedPriceChecker(search: .failure(LLMHTTPError(status: 529, retryAfter: nil, detail: "")), formatted: "")
        let failed = try harness(llm: llm, priceChecker: failing, quick: true)
        await failed.service.refresh(area: "Dog groomers")
        #expect(try failed.context.fetch(FetchDescriptor<KillerIdea>()).count == 3)
        #expect(try digests(failed).first?.warnings.first?.contains("The web look-up didn't work") == true)
    }

    @Test func noIdeasStopsWithAReason() async throws {
        let h = try harness(llm: ScriptedLLM(replies: ["Quick ideas": .success(#"{"ideas":[]}"#)]), quick: true)
        await h.service.refresh(area: "Dog groomers")
        #expect(try digests(h).isEmpty && h.service.lastError?.contains("the AI gave no ideas") == true)
    }
}

/// The example ideas shown before an AI is set up (owner, 3 Dec 2026): fixed text that must stay valid, because a size
/// or tool the app doesn't know shows nothing, and a repeated title would confuse the list.
@Test func exampleIdeasAreValidAndMarkedUnchecked() {
    let examples = ExampleIdeas.all
    #expect(examples.count >= 3)
    #expect(Set(examples.map { KillerIdea.key(for: $0.idea.title) }).count == examples.count)
    for example in examples {
        let idea = example.idea
        #expect(QuickIdeas.sizes.contains(idea.size) && QuickIdeas.tools.contains(idea.tool), "\(idea.title)")
        #expect((3...QuickIdeas.maxFeatures).contains(idea.features.count), "\(idea.title)")
        #expect(!idea.looked && idea.closest == nil && idea.voices.isEmpty, "examples never claim web findings")
        #expect(example.prompt.contains(idea.title) && !example.prompt.contains("\\"), "\(idea.title)")
    }
}
