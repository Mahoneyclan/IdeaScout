// DigestService+Shape.swift
// Runs one "Shape this idea" round on demand: a paid expander call and a separate paid critic call, then the code
// merges the kept changes and saves the round on the idea. The owner starts every round (29 Nov 2026: "You approve
// each round"). Same rules as a starter kit: a cloud AI with a key and consent, the daily spending limit, one at a time.

import Foundation
import SwiftData

/// Why a shaping round couldn't start (before any AI call, so nothing was charged).
enum ShapeError: LocalizedError, Equatable {
    /// A round is already running; a second tap would pay twice.
    case busy
    /// No cloud AI is set up (or agreed to).
    case needsCloudAI
    /// All three lenses are done, or the last round kept nothing.
    case finished

    var errorDescription: String? {
        switch self {
        case .busy: "An idea is already being shaped."
        case .needsCloudAI: "Shaping an idea needs a cloud AI (for example Claude or ChatGPT) with its API key, and your "
            + "OK to share with it. See Settings → Advanced → AI & costs."
        case .finished: "This idea's shaping is finished. Start again to shape it from the start."
        }
    }
}

@MainActor
extension DigestService {
    /// Runs the next round and saves it on the idea (`shapeRun`). A failed call keeps the rounds already finished.
    /// - Throws: `ShapeError` or `SummarizerError.overDailyLimit` before any call; otherwise errors from a call or parser.
    func shapeNextRound(_ idea: KillerIdea) async throws {
        // Money: set before the first await, so a second tap can't start a second paid round.
        guard shapingIdea == nil else { throw ShapeError.busy }
        shapingIdea = idea.key
        defer { shapingIdea = nil; shapeStep = "" }

        guard let llm = dependencies.makeSummarizer() as? LLMSummarizer else { throw ShapeError.needsCloudAI }
        if dependencies.isOverDailyCap() { throw SummarizerError.overDailyLimit }
        var run = idea.shapeRun ?? IdeaShaper.Run(start: IdeaShaper.start(idea))
        guard let lens = run.nextLens else { throw ShapeError.finished }
        let spec = run.spec, title = idea.title
        let critic = dependencies.stepClient(.judging) ?? llm.client

        shapeStep = "\(lens.label): suggesting changes…"
        let proposed = try await llm.client.complete(
            system: IdeaShaper.expanderInstructions, prompt: IdeaShaper.prompt(spec, lens: lens, title: title),
            schema: IdeaShaper.expanderSchema, effort: "medium", feature: "Shape idea")
        let changes = try IdeaShaper.parseChanges(proposed)

        // Money: the limit is checked again before the second paid call.
        if dependencies.isOverDailyCap() { throw SummarizerError.overDailyLimit }
        shapeStep = "\(lens.label): the critic is judging them…"
        let judged = try await critic.complete(
            system: IdeaShaper.criticInstructions, prompt: IdeaShaper.prompt(spec, lens: lens, title: title, changes: changes),
            schema: IdeaShaper.criticSchema, effort: "medium", feature: "Shape idea: critic")
        let verdicts = try IdeaShaper.parseVerdicts(judged, count: changes.count)

        let merged = IdeaShaper.merge(changes, verdicts, into: spec)
        run.rounds.append(IdeaShaper.Round(lens: lens, changes: changes, verdicts: verdicts, spec: merged.spec, kept: merged.kept))
        run.model = llm.client.model
        idea.shapeRun = run
        if let message = container?.mainContext.saveOrReport("the shaped idea") { lastError = message }
    }

    /// Clears the rounds so shaping starts again from the idea as the scan wrote it. Free: no AI call.
    func restartShaping(_ idea: KillerIdea) {
        idea.shapeRun = nil
        if let message = container?.mainContext.saveOrReport("your change") { lastError = message }
    }
}
