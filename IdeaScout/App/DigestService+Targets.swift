// DigestService+Targets.swift
// Steps 1 and 2 of a two-layer scan (plan `docs/plans/two-layer-scan.md`; the scan whenever Claude is set up, owner
// 1 Dec 2026): find targets on the web and check them, then research the best 5 side by side. The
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

    /// Steps 1–2: candidate apps from one area search, research on the best 5, then the checks in code. Updates the
    /// checklist.
    /// - Returns: What the idea step needs, or `nil` when the scan stopped (the reason is in `lastError` and the
    ///   checklist; nothing is saved, and only what ran was charged).
    func findAndResearchTargets(area: String, writer: LLMSummarizer,
                                searcher: any WebSearchClient & LLMClient) async -> (trends: TrendResult, themes: [ThemeBuilder.Built])? {
        live.twoLayer = true
        var warnings: [String] = []

        // Step 1: one search per area (a "Scan all" area has several), then the format call; failures become warnings.
        guard !dependencies.isOverDailyCap() else { return stop(at: 1, "today's spending limit is reached") }
        let parts = AppSettings.areaParts(area)
        var findings: [String] = []
        let perArea = await withTaskGroup(of: (Int, Result<([TargetFinder.Target], String), Error>).self) { group in
            for (index, part) in parts.enumerated() {
                group.addTask {
                    do {
                        let reply = try await searcher.searchWeb(system: TargetFinder.searchInstructions,
                                                                 prompt: TargetFinder.searchPrompt(area: part),
                                                                 maxSearches: TargetFinder.maxSearches,
                                                                 blockedDomains: Undercut.blockedDomains, feature: "Find targets")
                        guard !reply.sources.isEmpty else { return (index, .success(([], "The web search returned no pages."))) }
                        let data = try await searcher.complete(system: TargetFinder.formatInstructions,
                                                               prompt: TargetFinder.formatPrompt(reply),
                                                               schema: TargetFinder.formatSchema, effort: "low",
                                                               feature: "Find targets")
                        let checked = try TargetFinder.check(data, sources: reply.sources, area: part)
                        return (index, .success((checked.targets, TargetFinder.report(sources: reply.sources, checked: checked))))
                    } catch { return (index, .failure(error)) }
                }
            }
            var results = Array(repeating: [TargetFinder.Target](), count: parts.count)
            var reports = Array(repeating: "", count: parts.count)
            for await (index, result) in group {
                switch result {
                case .success(let (targets, report)): (results[index], reports[index]) = (targets, report)
                case .failure(let error):
                    if !Self.isCancellation(error) { warnings.append("Finding targets for \(parts[index]) didn't work: \(DigestWarning.describe(error).message)") }
                }
            }
            findings = zip(parts, reports).filter { !$0.1.isEmpty }.map { parts.count > 1 ? "\($0.0): \($0.1)" : $0.1 }
            return results
        }
        if Task.isCancelled { return nil }
        let candidates = TargetFinder.pick(perArea)
        guard candidates.count >= TargetFinder.minimumTargets else {
            lastError = "Too little found for this area to research. Try broader words."
                + (warnings.isEmpty ? "" : "\n" + warnings.joined(separator: "\n"))
                + (findings.isEmpty ? "" : "\n\nWhat the search found:\n" + findings.joined(separator: "\n"))
            return stop(at: 1, "found \(candidates.count) paid app\(candidates.count == 1 ? "" : "s") to research; at least \(TargetFinder.minimumTargets) are needed")
        }
        live.set(1, .done("\(candidates.count) apps to research: " + candidates.prefix(3).map(\.tool.name).joined(separator: ", ")
                          + (candidates.count > 3 ? "…" : "")))

        // Step 2: research each target side by side (as "Reimagine an app" researches one app).
        begin(.trends)
        guard !dependencies.isOverDailyCap() else { return stop(at: 2, "today's spending limit is reached") }
        let researched = await withTaskGroup(of: (Int, Result<Undercut.Research?, Error>).self) { group in
            for (index, target) in candidates.enumerated() {
                group.addTask {
                    do {
                        let reply = try await searcher.searchWeb(system: Undercut.searchInstructions,
                                                                 prompt: Undercut.searchPrompt(target.tool, interestArea: target.area),
                                                                 maxSearches: TargetFinder.researchSearches,
                                                                 blockedDomains: Undercut.blockedDomains, feature: "Dig into targets")
                        guard !reply.sources.isEmpty else { return (index, .success(nil)) }
                        let data = try await searcher.complete(system: Undercut.formatInstructions, prompt: Undercut.formatPrompt(reply),
                                                               schema: Undercut.formatSchema, effort: "low", feature: "Dig into targets")
                        return (index, .success(try Undercut.parse(data, sources: reply.sources, target: target.tool)))
                    } catch { return (index, .failure(error)) }
                }
            }
            // A target whose research fails keeps its layer-1 evidence; the failure becomes a warning.
            var found = [Undercut.Research?](repeating: nil, count: candidates.count)
            for await (index, result) in group {
                switch result {
                case .success(let research): found[index] = research
                case .failure(let error):
                    if !Self.isCancellation(error) {
                        warnings.append("Researching \(candidates[index].tool.name) didn't work: \(DigestWarning.describe(error).message)")
                    }
                }
            }
            return found
        }
        if Task.isCancelled { return nil }

        // The checks: a price on a page a search returned, and a user's complaint from another site.
        var targets: [TargetFinder.Target] = []
        var rejected: [String] = []
        for (candidate, research) in zip(candidates, researched) {
            switch TargetFinder.confirm(candidate, research: research) {
            case .success(let target): targets.append(target)
            case .failure(let rejection): rejected.append(rejection.line)
            }
        }
        guard targets.count >= TargetFinder.minimumTargets else {
            lastError = "Too little found for this area: \(targets.count) of \(candidates.count) apps had both a price and a real complaint. Try broader words."
                + (warnings.isEmpty ? "" : "\n" + warnings.joined(separator: "\n"))
                + (rejected.isEmpty ? "" : "\n\nWhy apps were turned away:\n" + rejected.map { "• " + $0 }.joined(separator: "\n"))
            return stop(at: 2, "\(targets.count) of \(candidates.count) apps had a price and a real complaint; at least \(TargetFinder.minimumTargets) are needed")
        }
        live.targets = targets.map(\.line)

        // One item per page across all targets, so the same page can't count twice.
        var seen = Set<String>()
        var themes: [ThemeBuilder.Built] = []
        for target in targets {
            themes.append(TargetFinder.theme(target, items: target.evidence.filter { seen.insert($0.key).inserted }))
        }
        let batch = themes.flatMap(\.items)
        live.painClusters = themes.map(\.title)
        live.set(2, .done("\(targets.count) of \(candidates.count) apps confirmed: \(batch.count) pages of evidence"))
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

    /// What step 1 found, for a scan that stopped: the pages and their sites, the apps named, and why each was turned
    /// away. Example: "14 pages from 6 sites (capterra.com, reddit.com…). Claude named 1 app.".
    static func report(sources: Set<String>, checked: (targets: [Target], rejected: [String])) -> String {
        var counts: [String: Int] = [:]
        for link in sources { if let url = URL(string: link) { counts[site(url), default: 0] += 1 } }
        let sites = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        let named = checked.targets.count + checked.rejected.count
        let head = "\(sources.count) page\(sources.count == 1 ? "" : "s") from \(sites.count) site\(sites.count == 1 ? "" : "s") ("
            + sites.prefix(5).joined(separator: ", ") + (sites.count > 5 ? "…" : "") + "). "
            + "Claude named \(named) app\(named == 1 ? "" : "s")."
        return ([head] + checked.rejected.prefix(8).map { "• " + $0 }).joined(separator: "\n")
    }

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
