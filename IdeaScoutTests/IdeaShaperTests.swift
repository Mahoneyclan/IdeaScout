// IdeaShaperTests.swift
// "Shape this idea" (owner, 29 Nov 2026): parsing the expander's and critic's replies, the complexity budget, the
// merge and stop rules, the saved run, the shaped spec reaching the build plan, and the money rules for a round
// (one at a time, cloud AI only, daily limit). Offline: the AI is scripted and the database is in memory.

import Foundation
import Testing
import SwiftData
@testable import IdeaScout

private func reply(_ json: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": json]], "stop_reason": "end_turn"])
}

private let spec = IdeaShaper.Spec(user: "Sole traders", oneJob: "Chase overdue invoices",
                                   features: ["List overdue invoices", "Send a reminder"], edgeCases: [], leftOut: [])

struct IdeaShaperRuleTests {
    @Test func changesAreCleanedAndCapped() throws {
        let json = #"{"changes":["# + (1...7).map { #"{"kind":"add_feature","text":"Feature \#($0) https://evil.example/x","why":"w"}"# }
            .joined(separator: ",") + #",{"kind":"rename","text":"x","why":"w"}]}"#
        let changes = try IdeaShaper.parseChanges(reply(json))
        #expect(changes.count == IdeaShaper.maxChanges)
        #expect(changes.first?.text == "Feature 1" && changes.allSatisfy { $0.kind == .addFeature })
        #expect(throws: SummarizerError.self) { try IdeaShaper.parseChanges(reply(#"{"changes":[]}"#)) }
    }

    @Test func verdictsAreClampedAndMissingOnesAreNotKept() throws {
        let verdicts = try IdeaShaper.parseVerdicts(reply(#"{"verdicts":[{"value":9,"complexity":0,"keep":true,"reason":"r"}]}"#), count: 3)
        #expect(verdicts.count == 3)
        #expect(verdicts[0].value == 5 && verdicts[0].complexity == 1)
        #expect(!IdeaShaper.isKept(verdicts[1]) && !IdeaShaper.isKept(verdicts[2]))
    }

    /// The complexity budget is enforced in code: "keep" alone isn't enough, value must beat complexity.
    @Test(arguments: [(true, 4, 2, true), (true, 3, 3, false), (false, 5, 1, false)])
    func complexityBudget(keep: Bool, value: Int, complexity: Int, kept: Bool) {
        #expect(IdeaShaper.isKept(.init(value: value, complexity: complexity, keep: keep, reason: "")) == kept)
    }

    @Test func mergeAddsBestFirstSkipsRepeatsAndMovesRemovalsToLeftOut() {
        let changes: [IdeaShaper.Change] = [
            .init(kind: .addFeature, text: "send a reminder", why: ""),           // repeat of a listed feature
            .init(kind: .addEdgeCase, text: "No internet when sending", why: ""),
            .init(kind: .remove, text: "List overdue invoices", why: ""),
            .init(kind: .remove, text: "Not a listed feature", why: ""),
            .init(kind: .addFeature, text: "Snooze for a week", why: ""),
        ]
        let keep = IdeaShaper.Verdict(value: 4, complexity: 2, keep: true, reason: "")
        let merged = IdeaShaper.merge(changes, Array(repeating: keep, count: 5), into: spec)
        #expect(merged.kept == IdeaShaper.maxKeptPerRound)
        #expect(merged.spec.edgeCases == ["No internet when sending"])
        #expect(merged.spec.features == ["Send a reminder", "Snooze for a week"])
        #expect(merged.spec.leftOut == ["List overdue invoices"])
    }

    @Test func roundsFollowTheLensesAndStopWhenNothingIsKept() {
        var run = IdeaShaper.Run(start: spec)
        #expect(run.nextLens == .coreFlow)
        run.rounds.append(.init(lens: .coreFlow, changes: [], verdicts: [], spec: spec, kept: 1))
        #expect(run.nextLens == .edgeCases)
        run.rounds.append(.init(lens: .edgeCases, changes: [], verdicts: [], spec: spec, kept: 0))
        #expect(run.nextLens == nil, "a round that keeps nothing means the idea has settled")
        run.rounds[1].kept = 1
        run.rounds.append(.init(lens: .simplify, changes: [], verdicts: [], spec: spec, kept: 2))
        #expect(run.nextLens == nil, "three lenses at most")
    }

    @Test func shapedSpecReachesTheBuildPlanAndIsSaved() {
        let idea = KillerIdea(key: "a", title: "A")
        #expect(idea.shapeRun == nil)
        #expect(!StarterKitPrompts.prompt(.init(idea, aboutMe: "")).contains("Shaped by the builder"))
        var shaped = spec
        shaped.edgeCases = ["No internet when sending"]
        idea.shapeRun = IdeaShaper.Run(start: spec, rounds: [.init(lens: .coreFlow, changes: [], verdicts: [], spec: shaped, kept: 1)])
        #expect(idea.shapeRun?.spec == shaped)
        let prompt = StarterKitPrompts.prompt(.init(idea, aboutMe: ""))
        #expect(prompt.contains("Shaped by the builder") && prompt.contains("- No internet when sending"))
    }
}

/// A round through the service, with stand-ins for the AI and the spending limit.
@MainActor
struct IdeaShaperServiceTests {
    private func setUp(llm: ScriptedLLM?, overCap: Bool = false) throws -> (DigestService, KillerIdea) {
        let container = try ModelContainer(for: Digest.self, Theme.self, Item.self, Idea.self, KillerIdea.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let service = DigestService(dependencies: .init(
            makeFetchers: { _ in [] },
            makeSummarizer: { llm.map { LLMSummarizer(client: $0) as any Summarizer } ?? KeywordSummarizer(topics: []) },
            freeSummarizer: { KeywordSummarizer(topics: []) },
            isOverDailyCap: { overCap }, needsConsent: { false }))
        service.container = container
        let idea = KillerIdea(key: "invoicechaser", title: "InvoiceChaser")
        idea.keepFeatures = ["List overdue invoices"]
        container.mainContext.insert(idea)
        return (service, idea)
    }

    private static let changesJSON = #"{"changes":[{"kind":"add_feature","text":"Snooze for a week","why":"w"},{"kind":"add_feature","text":"Team accounts","why":"w"}]}"#
    private let scripted = ScriptedLLM(replies: [
        "Shape idea": .success(Self.changesJSON),
        "Shape idea: critic": .success(#"{"verdicts":[{"value":4,"complexity":2,"keep":true,"reason":"r"},{"value":2,"complexity":4,"keep":false,"reason":"r"}]}"#),
    ])

    @Test func roundIsSavedWithOnlyTheKeptChange() async throws {
        let (service, idea) = try setUp(llm: scripted)
        try await service.shapeNextRound(idea)
        let run = try #require(idea.shapeRun)
        #expect(run.rounds.count == 1 && run.rounds[0].lens == .coreFlow && run.rounds[0].kept == 1)
        #expect(run.spec.features == ["List overdue invoices", "Snooze for a week"])
        #expect(service.shapingIdea == nil)
        service.restartShaping(idea)
        #expect(idea.shapeRun == nil)
    }

    /// Money: nothing is called without a cloud AI or over the daily limit, and a failed call keeps earlier rounds.
    @Test func noPaidCallWithoutCloudAIOrOverTheLimit() async throws {
        let (noAI, idea) = try setUp(llm: nil)
        await #expect(throws: ShapeError.needsCloudAI) { try await noAI.shapeNextRound(idea) }
        let (over, idea2) = try setUp(llm: scripted, overCap: true)
        await #expect(throws: SummarizerError.self) { try await over.shapeNextRound(idea2) }
        #expect(idea.shapeRun == nil && idea2.shapeRun == nil)
        let (failing, idea3) = try setUp(llm: ScriptedLLM(replies: ["Shape idea": .success(Self.changesJSON)]))
        await #expect(throws: (any Error).self) { try await failing.shapeNextRound(idea3) }
        #expect(idea3.shapeRun == nil, "a round that fails halfway saves nothing")
    }
}
