// IdeaActionsTests.swift
// The idea screen's three actions (owner, 4 Dec 2026): Pick features (keep, cut, add your own, AI suggestions you
// accept or skip), Fix weak spots (use, skip, undo) and Plan the build using the picked features. AI replies are
// untrusted, so the parsers' drops are tested; money rules are tested on the service. Offline: scripted replies.

import Foundation
import SwiftData
import Testing
@testable import IdeaScout

private func reply(_ json: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": json]], "stop_reason": "end_turn"])
}

private func quickIdea() -> QuickIdeas.Idea {
    QuickIdeas.Idea(title: "NudgeBill", pitch: "Invoice reminders", problem: "Chasing invoices", who: "Tradies",
                    features: ["Reminders", "Who owes me list"], money: "Subscription", why: "Trades pay already",
                    size: "Small", tool: "Claude Code", rank: 0, closest: nil,
                    voices: [.init(text: "Too dear", url: "https://forum.example.org/t/1")], looked: true)
}

struct FeaturePickerTests {
    private let picks = FeaturePicker.Picks(features: ["Reminders", "Who owes me list"], leftOut: ["Payroll"])

    @Test func startsFromTheQuickIdeasFeatures() {
        let idea = KillerIdea(key: "nudgebill", title: "NudgeBill")
        idea.quick = quickIdea()
        #expect(FeaturePicker.start(idea) == FeaturePicker.Picks(features: ["Reminders", "Who owes me list"], leftOut: []))
    }

    /// The user's own feature: added at the end; empty text and repeats (any case) change nothing; a cut one moves back.
    @Test func addingYourOwnFeature() {
        let added = FeaturePicker.add("  Snooze a reminder ", to: picks)
        #expect(added.features == ["Reminders", "Who owes me list", "Snooze a reminder"])
        #expect(FeaturePicker.add("", to: picks) == picks && FeaturePicker.add("reminders", to: picks) == picks)
        let back = FeaturePicker.add("payroll", to: picks)
        #expect(back.features.last == "payroll" && back.leftOut.isEmpty)
        let full = FeaturePicker.Picks(features: (1...FeaturePicker.maxFeatures).map { "F\($0)" }, leftOut: [])
        #expect(FeaturePicker.add("One more", to: full) == full)
    }

    @Test func switchingAFeatureOffAndOnMovesIt() {
        let cut = FeaturePicker.toggle("Reminders", in: picks)
        #expect(cut.features == ["Who owes me list"] && cut.leftOut == ["Payroll", "Reminders"])
        #expect(FeaturePicker.toggle("Reminders", in: cut).features == ["Who owes me list", "Reminders"])
    }

    @Test func acceptingAndSkippingSuggestions() {
        var waiting = picks
        let add = FeaturePicker.Suggestion(kind: .add, text: "Snooze", why: "w")
        let cut = FeaturePicker.Suggestion(kind: .cut, text: "Who owes me list", why: "w")
        waiting.suggestions = [add, cut]
        let accepted = FeaturePicker.accept(cut, in: FeaturePicker.accept(add, in: waiting))
        #expect(accepted.features == ["Reminders", "Snooze"] && accepted.leftOut.contains("Who owes me list"))
        #expect(accepted.suggestions.isEmpty)
        let skipped = FeaturePicker.skip(add, in: waiting)
        #expect(skipped.features == picks.features && skipped.suggestions == [cut])
    }

    /// AI output is untrusted: unknown kinds, adds already planned or left out, cuts of unplanned features and repeats
    /// are dropped.
    @Test func parseKeepsOnlyUsableSuggestions() throws {
        let json = #"{"suggestions":[{"kind":"add","text":"Snooze","why":"w"},{"kind":"add","text":"snooze","why":"w"},{"kind":"add","text":"reminders","why":"w"},{"kind":"add","text":"Payroll","why":"w"},{"kind":"cut","text":"Invoices","why":"w"},{"kind":"cut","text":"Who owes me list","why":"w"},{"kind":"merge","text":"X","why":"w"}]}"#
        let found = try FeaturePicker.parse(reply(json), for: picks)
        #expect(found.map(\.text) == ["Snooze", "Who owes me list"])
        #expect(throws: (any Error).self) { try FeaturePicker.parse(reply(#"{"suggestions":[{"kind":"add","text":"Reminders","why":"w"}]}"#), for: picks) }
    }

    /// Owner, 4 Dec 2026: "dont worry about history". An old Shape run in the same field doesn't read as picks.
    @Test func oldShapeRunsDontReadAsPicks() {
        let idea = KillerIdea(key: "a", title: "A")
        idea.shapeJSON = #"{"start":{"user":"u","oneJob":"j","features":["x"],"edgeCases":[],"leftOut":[]},"rounds":[],"model":""}"#
        #expect(idea.picks == nil)
        idea.picks = picks
        #expect(idea.picks == picks)
    }
}

struct WeakSpotsTests {
    @Test func parseDropsUnknownPartsAndUnchangedFixes() throws {
        let json = #"{"spots":[{"part":"who","weakness":"Too broad","fix":"Sole-trader plumbers"},{"part":"price","weakness":"w","fix":"f"},{"part":"money","weakness":"w","fix":"subscription"},{"part":"why","weakness":"","fix":"f"}]}"#
        let spots = try WeakSpots.parse(reply(json), for: quickIdea())
        #expect(spots == [WeakSpots.Spot(part: .who, weakness: "Too broad", fix: "Sole-trader plumbers")])
    }

    /// Using fixes keeps the idea as it was before the first one; Undo puts the text back and keeps the look-up.
    @Test func useSkipAndUndo() {
        let original = quickIdea()
        let run = WeakSpots.Run(spots: [.init(part: .who, weakness: "w", fix: "Plumbers"),
                                        .init(part: .money, weakness: "w", fix: "A$9 a month"),
                                        .init(part: .why, weakness: "w", fix: "f")])
        var (idea, after) = WeakSpots.use(0, in: run, on: original)
        (idea, after) = WeakSpots.use(1, in: after, on: idea)
        after = WeakSpots.skip(2, in: after)
        #expect(idea.who == "Plumbers" && idea.money == "A$9 a month" && idea.why == original.why)
        #expect(after.original == original && after.spots.map(\.status) == [.used, .used, .skipped])
        #expect(WeakSpots.use(0, in: after, on: idea).idea == idea, "a used fix can't be used twice")
        var looked = idea
        looked.voices = []
        let undone = WeakSpots.undo(after, on: looked)
        #expect(undone.idea.who == original.who && undone.idea.money == original.money && undone.idea.voices.isEmpty)
        #expect(undone.run.original == nil && undone.run.spots.map(\.status) == [.waiting, .waiting, .skipped])
    }
}

/// Plan the build follows the picked features, and a quick idea's own details reach the plan.
@Test func planTheBuildUsesPickedFeaturesAndQuickDetails() {
    let idea = KillerIdea(key: "nudgebill", title: "NudgeBill")
    idea.quick = quickIdea()
    let plain = StarterKitPrompts.prompt(.init(idea, aboutMe: ""))
    #expect(plain.contains("Problem it solves: Chasing invoices") && plain.contains("- Who owes me list"))
    idea.picks = FeaturePicker.Picks(features: ["Reminders", "Snooze"], leftOut: ["Who owes me list"])
    let picked = StarterKitPrompts.prompt(.init(idea, aboutMe: ""))
    #expect(picked.contains("- Snooze") && picked.contains("Leave out:\n- Who owes me list"))
}

/// The paid calls: saved when they work; nothing called without a cloud AI or over the daily limit.
@MainActor
struct IdeaActionsServiceTests {
    private func setUp(llm: ScriptedLLM?, overCap: Bool = false) throws -> (DigestService, KillerIdea) {
        let container = try ModelContainer(for: Digest.self, Theme.self, Item.self, Idea.self, KillerIdea.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let service = DigestService(dependencies: .init(
            makeFetchers: { _ in [] },
            makeSummarizer: { llm.map { LLMSummarizer(client: $0) as any Summarizer } ?? KeywordSummarizer(topics: []) },
            freeSummarizer: { KeywordSummarizer(topics: []) },
            isOverDailyCap: { overCap }, needsConsent: { false }))
        service.container = container
        let idea = KillerIdea(key: "nudgebill", title: "NudgeBill")
        idea.quick = quickIdea()
        container.mainContext.insert(idea)
        return (service, idea)
    }

    private let scripted = ScriptedLLM(replies: [
        "Suggest features": .success(#"{"suggestions":[{"kind":"add","text":"Snooze","why":"w"}]}"#),
        "Fix weak spots": .success(#"{"spots":[{"part":"who","weakness":"Too broad","fix":"Plumbers"}]}"#),
    ])

    @Test func suggestionsAndWeakSpotsAreSaved() async throws {
        let (service, idea) = try setUp(llm: scripted)
        try await service.suggestFeatures(idea)
        #expect(idea.picks?.suggestions.map(\.text) == ["Snooze"] && service.suggestingFeaturesFor == nil)
        try await service.findWeakSpots(idea)
        service.changeWeakSpots(idea, use: 0)
        #expect(idea.quick?.who == "Plumbers" && idea.buyer == "Plumbers" && idea.improvedAt != nil)
        service.changeWeakSpots(idea, undo: true)
        #expect(idea.quick?.who == "Tradies" && idea.buyer == "Tradies" && idea.improvedAt == nil)
    }

    /// Money: no call without a cloud AI or over the daily limit; a failed call changes nothing.
    @Test func noPaidCallWithoutCloudAIOrOverTheLimit() async throws {
        let (noAI, idea) = try setUp(llm: nil)
        await #expect(throws: FeatureSuggestionError.needsCloudAI) { try await noAI.suggestFeatures(idea) }
        await #expect(throws: WeakSpotsError.needsCloudAI) { try await noAI.findWeakSpots(idea) }
        let (over, idea2) = try setUp(llm: scripted, overCap: true)
        await #expect(throws: SummarizerError.self) { try await over.suggestFeatures(idea2) }
        await #expect(throws: SummarizerError.self) { try await over.findWeakSpots(idea2) }
        let (failing, idea3) = try setUp(llm: ScriptedLLM(replies: [:]))
        await #expect(throws: (any Error).self) { try await failing.findWeakSpots(idea3) }
        #expect(idea.picks == nil && idea2.picks == nil && idea2.weakSpots == nil && idea3.weakSpots == nil)
    }
}
