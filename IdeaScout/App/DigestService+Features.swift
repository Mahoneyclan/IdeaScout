// DigestService+Features.swift
// "Pick features" (owner, 4 Dec 2026): the user's own changes (keep, cut, add: free, saved at once) and the optional
// AI suggestions (one paid call). Same rules as a build plan: a cloud AI with a key and consent, the daily spending
// limit, one request at a time.

import Foundation
import SwiftData

/// Why feature suggestions couldn't start (before any AI call, so nothing was charged).
enum FeatureSuggestionError: LocalizedError, Equatable {
    /// Suggestions are already being made; a second tap would pay twice.
    case busy
    /// No cloud AI is set up (or agreed to).
    case needsCloudAI

    var errorDescription: String? {
        switch self {
        case .busy: "Feature suggestions are already being made."
        case .needsCloudAI: "Suggestions need a cloud AI (for example Claude or ChatGPT) with its API key, and your OK "
            + "to share with it. See Settings → Advanced → AI & costs. You can still keep, cut and add features yourself."
        }
    }
}

@MainActor
extension DigestService {
    /// Saves the user's change to the idea's features (free: no AI).
    func updatePicks(_ idea: KillerIdea, _ change: (FeaturePicker.Picks) -> FeaturePicker.Picks) {
        idea.picks = change(idea.picks ?? FeaturePicker.start(idea))
        if let message = container?.mainContext.saveOrReport("your change") { lastError = message }
    }

    /// Asks the AI for feature suggestions and adds them to the waiting list, replacing any still waiting.
    /// - Throws: `FeatureSuggestionError` or `SummarizerError.overDailyLimit` before any call (nothing charged);
    ///   otherwise errors from the call or `FeaturePicker.parse`, and the picks don't change.
    func suggestFeatures(_ idea: KillerIdea) async throws {
        // Money: set before the first await, so a second tap can't start a second paid call.
        guard suggestingFeaturesFor == nil else { throw FeatureSuggestionError.busy }
        suggestingFeaturesFor = idea.key
        defer { suggestingFeaturesFor = nil }

        guard let llm = dependencies.makeSummarizer() as? LLMSummarizer else { throw FeatureSuggestionError.needsCloudAI }
        if dependencies.isOverDailyCap() { throw SummarizerError.overDailyLimit }
        let picks = idea.picks ?? FeaturePicker.start(idea)
        let client = dependencies.stepClient(.writing) ?? llm.client
        let data = try await client.complete(
            system: FeaturePicker.instructions,
            prompt: FeaturePicker.prompt(picks, title: idea.title, pitch: idea.pitch, who: idea.buyer),
            schema: FeaturePicker.schema, effort: "low", feature: "Suggest features")
        let suggestions = try FeaturePicker.parse(data, for: picks)
        var updated = idea.picks ?? picks
        updated.suggestions = suggestions
        idea.picks = updated
        if let message = container?.mainContext.saveOrReport("the suggestions") { lastError = message }
    }
}
