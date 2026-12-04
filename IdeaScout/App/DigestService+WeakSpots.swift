// DigestService+WeakSpots.swift
// "Fix weak spots" (owner, 4 Dec 2026): one paid call on the judging model names a quick idea's weak points; using a
// fix, skipping it and Undo are free and saved at once. Same rules as a build plan: a cloud AI with a key and
// consent, the daily spending limit, one request at a time.

import Foundation
import SwiftData

/// Why a weak-spot check couldn't start (before any AI call, so nothing was charged).
enum WeakSpotsError: LocalizedError, Equatable {
    /// A check is already running; a second tap would pay twice.
    case busy
    /// No cloud AI is set up (or agreed to).
    case needsCloudAI
    /// Only quick ideas can be checked this way.
    case notQuick

    var errorDescription: String? {
        switch self {
        case .busy: "Weak spots are already being looked for."
        case .needsCloudAI: "Finding weak spots needs a cloud AI (for example Claude or ChatGPT) with its API key, and "
            + "your OK to share with it. See Settings → Advanced → AI & costs."
        case .notQuick: "This idea came from an older kind of scan, so its weak spots can't be checked here."
        }
    }
}

@MainActor
extension DigestService {
    /// Looks for the idea's weak spots and saves them, replacing an earlier check; fixes already used stay in the
    /// idea, and Undo still goes back to the idea before the first one.
    /// - Throws: `WeakSpotsError` or `SummarizerError.overDailyLimit` before any call (nothing charged); otherwise
    ///   errors from the call or `WeakSpots.parse`, and the earlier check stays.
    func findWeakSpots(_ idea: KillerIdea) async throws {
        // Money: set before the first await, so a second tap can't start a second paid call.
        guard checkingWeakSpotsOf == nil else { throw WeakSpotsError.busy }
        checkingWeakSpotsOf = idea.key
        defer { checkingWeakSpotsOf = nil }

        guard let quick = idea.quick else { throw WeakSpotsError.notQuick }
        guard let llm = dependencies.makeSummarizer() as? LLMSummarizer else { throw WeakSpotsError.needsCloudAI }
        if dependencies.isOverDailyCap() { throw SummarizerError.overDailyLimit }
        let judge = dependencies.stepClient(.judging) ?? llm.client
        let data = try await judge.complete(system: WeakSpots.instructions, prompt: WeakSpots.prompt(quick),
                                            schema: WeakSpots.schema, effort: "medium", feature: "Fix weak spots")
        let spots = try WeakSpots.parse(data, for: quick)
        idea.weakSpots = WeakSpots.Run(spots: spots, original: idea.weakSpots?.original, model: judge.model)
        if let message = container?.mainContext.saveOrReport("the weak spots") { lastError = message }
    }

    /// Uses one fix, skips it, or undoes every fix used (free: no AI).
    func changeWeakSpots(_ idea: KillerIdea, use index: Int? = nil, skip skipped: Int? = nil, undo: Bool = false) {
        guard var run = idea.weakSpots, var quick = idea.quick else { return }
        if let index { (quick, run) = WeakSpots.use(index, in: run, on: quick) }
        if let skipped { run = WeakSpots.skip(skipped, in: run) }
        if undo { (quick, run) = WeakSpots.undo(run, on: quick) }
        idea.quick = quick
        idea.pitch = quick.pitch   // the lists show these two, as a scan saves them
        idea.buyer = quick.who
        idea.weakSpots = run
        idea.improvedAt = run.original == nil ? nil : .now
        if let message = container?.mainContext.saveOrReport("your change") { lastError = message }
    }
}
