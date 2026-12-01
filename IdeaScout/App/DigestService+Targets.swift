// DigestService+Targets.swift
// Steps 1 and 2 of a two-layer scan (plan `docs/plans/two-layer-scan.md`, stage 2; behind the test switch until it
// wins the owner's blind test): find targets on the web and check them, then research the best 5 side by side. The
// result goes into the usual idea step, devil's advocate and price check as pain clusters with their evidence.
// Claude only: it needs web search. Money: the daily limit is checked before each layer.

import Foundation

@MainActor
extension DigestService {
    /// The clients a two-layer scan needs, or `nil` when this scan should be the usual one: the test switch is off,
    /// the area is empty ("any area" has nothing to search for), or Claude with web search isn't set up and agreed to.
    func twoLayerClients(area: String) -> (writer: LLMSummarizer, searcher: any WebSearchClient & LLMClient)? {
        guard dependencies.twoLayer(), !AppSettings.areaParts(area).isEmpty, !dependencies.needsConsent(),
              let llm = dependencies.makeSummarizer() as? LLMSummarizer, llm.client.provider == .claude,
              let searcher = dependencies.priceChecker() else { return nil }
        return (llm, searcher)
    }

    /// Steps 1–2: targets, checked in code, then research on the best 5. Updates the checklist.
    /// - Returns: What the idea step needs, or `nil` when the scan stopped (the reason is in `lastError` and the
    ///   checklist; nothing is saved, and only what ran was charged).
    func findAndResearchTargets(area: String, writer: LLMSummarizer,
                                searcher: any WebSearchClient & LLMClient) async -> (trends: TrendResult, themes: [ThemeBuilder.Built])? {
        live.twoLayer = true
        var warnings: [String] = []

        // Step 1: one search per area (a "Scan all" area has several), then the format call; failures become warnings.
        guard !dependencies.isOverDailyCap() else { return stop(at: 1, "today's spending limit is reached") }
        let parts = AppSettings.areaParts(area)
        let perArea = await withTaskGroup(of: (Int, Result<[TargetFinder.Target], Error>).self) { group in
            for (index, part) in parts.enumerated() {
                group.addTask {
                    do {
                        let reply = try await searcher.searchWeb(system: TargetFinder.searchInstructions,
                                                                 prompt: TargetFinder.searchPrompt(area: part),
                                                                 maxSearches: TargetFinder.maxSearches,
                                                                 blockedDomains: Undercut.blockedDomains, feature: "Find targets")
                        guard !reply.sources.isEmpty else { return (index, .success([])) }
                        let data = try await searcher.complete(system: TargetFinder.formatInstructions,
                                                               prompt: TargetFinder.formatPrompt(reply),
                                                               schema: TargetFinder.formatSchema, effort: "low",
                                                               feature: "Find targets")
                        return (index, .success(try TargetFinder.parse(data, sources: reply.sources, area: part)))
                    } catch { return (index, .failure(error)) }
                }
            }
            var results = Array(repeating: [TargetFinder.Target](), count: parts.count)
            for await (index, result) in group {
                switch result {
                case .success(let targets): results[index] = targets
                case .failure(let error):
                    if !Self.isCancellation(error) { warnings.append("Finding targets for \(parts[index]) didn't work: \(DigestWarning.describe(error).message)") }
                }
            }
            return results
        }
        if Task.isCancelled { return nil }
        let targets = TargetFinder.pick(perArea)
        guard targets.count >= TargetFinder.minimumTargets else {
            lastError = "Too little found for this area to research. Try broader words."
                + (warnings.isEmpty ? "" : "\n" + warnings.joined(separator: "\n"))
            return stop(at: 1, "found \(targets.count) target\(targets.count == 1 ? "" : "s") with a price and a real complaint; at least \(TargetFinder.minimumTargets) are needed")
        }
        live.targets = targets.map(\.line)
        live.set(1, .done("\(targets.count) targets: " + targets.prefix(3).map(\.tool.name).joined(separator: ", ")
                          + (targets.count > 3 ? "…" : "")))

        // Step 2: research each target side by side (as "Reimagine an app" researches one app).
        begin(.trends)
        guard !dependencies.isOverDailyCap() else { return stop(at: 2, "today's spending limit is reached") }
        let researched = await withTaskGroup(of: (Int, Result<[FetchedItem], Error>).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask {
                    do {
                        let reply = try await searcher.searchWeb(system: Undercut.searchInstructions,
                                                                 prompt: Undercut.searchPrompt(target.tool, interestArea: target.area),
                                                                 maxSearches: TargetFinder.researchSearches,
                                                                 blockedDomains: Undercut.blockedDomains, feature: "Dig into targets")
                        guard !reply.sources.isEmpty else { return (index, .success([])) }
                        let data = try await searcher.complete(system: Undercut.formatInstructions, prompt: Undercut.formatPrompt(reply),
                                                               schema: Undercut.formatSchema, effort: "low", feature: "Dig into targets")
                        return (index, .success(try Undercut.parse(data, sources: reply.sources, target: target.tool).items))
                    } catch { return (index, .failure(error)) }
                }
            }
            // A target whose research fails keeps its layer-1 evidence; the failure becomes a warning.
            var found = Array(repeating: [FetchedItem](), count: targets.count)
            for await (index, result) in group {
                switch result {
                case .success(let items): found[index] = items
                case .failure(let error):
                    if !Self.isCancellation(error) {
                        warnings.append("Researching \(targets[index].tool.name) didn't work: \(DigestWarning.describe(error).message)")
                    }
                }
            }
            return found
        }
        if Task.isCancelled { return nil }

        // One item per page across all targets, so the same page can't count twice.
        var seen = Set<String>()
        var themes: [ThemeBuilder.Built] = []
        for (target, extra) in zip(targets, researched) {
            let items = (target.evidence + extra).filter { seen.insert($0.key).inserted }
            themes.append(TargetFinder.theme(target, items: items))
        }
        let batch = themes.flatMap(\.items)
        live.painClusters = themes.map(\.title)
        live.set(2, .done("Researched \(targets.count) targets: \(batch.count) pages of evidence"))
        return (TrendResult(summarizer: writer, drafts: [], noise: [], batch: batch, warnings: warnings,
                            killerNote: nil, hadCloudAI: true), themes)
    }

    /// Marks step `number` failed with `reason`, skips the rest, and returns `nil` so the scan stops.
    private func stop(at number: Int, _ reason: String) -> (trends: TrendResult, themes: [ThemeBuilder.Built])? {
        if lastError == nil { lastError = "The scan stopped: \(reason)." }
        live.set(number, .failed(reason))
        live.skip(from: number + 1, "an earlier step didn't work")
        return nil
    }
}

extension TargetFinder {
    /// Searches per target in layer 2 (about 3 cents each).
    static let researchSearches = 3

    /// A target as a pain cluster for the idea step: the job, who has it, their workaround and what they pay.
    static func theme(_ target: Target, items: [FetchedItem]) -> ThemeBuilder.Built {
        let price = target.tool.monthlyPrice.formatted(.number.precision(.fractionLength(0...2)))
        let workaround = items.first { $0.detail == "Workaround" }?.title ?? ""
        var summary = target.job
        if !target.gathering.isEmpty { summary += " Where they gather: " + target.gathering.joined(separator: "; ") + "." }
        return ThemeBuilder.Built(title: StarterKit.clean(target.job, 120), summary: StarterKit.clean(summary, 600),
                                  opportunities: [], items: items, isPainCluster: true, isTarget: true, buyer: target.who,
                                  workaround: workaround,
                                  paySignals: "Pay \(target.tool.name) $\(price)/mo" + (target.tool.plan.isEmpty ? "" : " (\(target.tool.plan))"))
    }
}
