// ThemeBuilder.swift
// Turns an AI reply into ranked themes: matching drafts to items, the "Other projects" catch-all, and
// the ranking rules. Split from Summarizer.swift for size.

import Foundation

// MARK: - Turning AI drafts into themes

/// Turns AI drafts into clean themes: drops bad item numbers and duplicates,
/// and puts any unassigned, non-noise items into a final "Other projects" theme.
enum ThemeBuilder {
    /// A finished theme or pain cluster with its items, ready to save as a Theme.
    struct Built: Equatable {
        /// Short name, as the AI gave it ("Other projects" for the catch-all).
        var title: String
        /// One or two sentences.
        var summary: String
        /// Money-making variants (trends only).
        var opportunities: [String]
        /// Member items, in the order the AI listed them.
        var items: [FetchedItem]
        /// Clamped AI scores plus measured momentum (all 0 for pain clusters and the catch-all).
        var scores = ThemeScores()
        /// One-sentence reason per score, with momentum's reason filled in by `Ranking.momentum`.
        var reasons = ScoreReasons()
        /// True for the final "Other projects" theme.
        var isCatchAll = false
        /// True for a pain cluster rather than a trend.
        var isPainCluster = false
        /// True for a two-layer scan's target (also a pain cluster).
        var isTarget = false
        /// Pain clusters: who has the problem.
        var buyer = ""
        /// Pain clusters: what they do today instead.
        var workaround = ""
        /// Pain clusters: signs they pay or would pay.
        var paySignals = ""
    }

    /// Matches drafts to items. An item can belong to only one theme (first claim wins); bad numbers are
    /// ignored; drafts left with no items are dropped. Pain clusters get no scores.
    /// - Parameters:
    ///   - drafts: Trends and clusters from the AI.
    ///   - items: The items the AI saw, in prompt order.
    ///   - noise: 1-based item numbers to leave out of "Other projects" (they can still be in a theme).
    /// - Returns: The themes, then "Other projects" if any items are left.
    static func assemble(_ drafts: [ThemeDraft], items: [FetchedItem], noise: Set<Int> = []) -> [Built] {
        var used = Set<Int>()
        var built: [Built] = []
        for draft in drafts {
            let indices = draft.itemNumbers.map { $0 - 1 }.filter { items.indices.contains($0) && used.insert($0).inserted }
            guard !indices.isEmpty else { continue }
            let members = indices.map { items[$0] }
            if draft.isPainCluster {
                built.append(Built(title: draft.title, summary: draft.summary, opportunities: [], items: members,
                                   isPainCluster: true, buyer: draft.buyer, workaround: draft.workaround,
                                   paySignals: draft.paySignals))
                continue
            }
            let momentum = Ranking.momentum(of: members, among: items)
            var reasons = draft.reasons
            reasons.momentum = momentum.reason
            built.append(Built(title: draft.title, summary: draft.summary, opportunities: draft.opportunities,
                               items: members,
                               scores: ThemeScores(novelty: Ranking.clamp(draft.novelty), momentum: momentum.score,
                                                   viability: Ranking.clamp(draft.viability), gap: Ranking.clamp(draft.gap)),
                               reasons: reasons))
        }
        let leftovers = items.indices.filter { !used.contains($0) && !noise.contains($0 + 1) }.map { items[$0] }
        if !leftovers.isEmpty {
            built.append(Built(title: "Other projects", summary: "Projects that didn't fit a trend in this scan.",
                               opportunities: [], items: leftovers, isCatchAll: true))
        }
        return built
    }
}

/// Momentum is measured from real traction numbers, not judged by the AI,
/// so the ranking isn't driven purely by what sounds exciting.
enum Ranking {
    /// Keeps AI scores in 1–5; 0 or less means "not scored". Models sometimes return 0 or 9.
    /// - Parameter score: The AI's raw score.
    /// - Returns: 0 for anything 0 or below, otherwise the score capped at 5.
    static func clamp(_ score: Int) -> Int { score <= 0 ? 0 : min(score, 5) }

    /// 1–5 from how highly the theme's projects rank within their own source (50%)
    /// (stars, points and votes aren't comparable across sources), how many projects share the theme (30%,
    /// full marks at 8) and how many appeared in the last 48 hours (20%). The weights favour proven traction.
    /// - Parameters:
    ///   - members: The theme's items.
    ///   - all: Every item in the scan, to rank members within their source.
    ///   - now: The reference time for "last 48 hours"; tests pass a fixed date.
    /// - Returns: The score and a one-sentence reason shown to the user.
    static func momentum(of members: [FetchedItem], among all: [FetchedItem], now: Date = .now) -> (score: Int, reason: String) {
        guard !members.isEmpty else { return (0, "") }
        let rank = members.map { percentile(of: $0, among: all) }.reduce(0, +) / Double(members.count)
        let size = min(1, Double(members.count) / 8)
        let fresh = Double(members.filter { $0.postedAt > now.addingTimeInterval(-48 * 60 * 60) }.count) / Double(members.count)
        let score = 1 + Int((4 * (0.5 * rank + 0.3 * size + 0.2 * fresh)).rounded())
        let top = max(1, Int(((1 - rank) * 100).rounded()))
        let projects = members.count == 1 ? "1 project" : "\(members.count) projects"
        let recent = Int((fresh * 100).rounded())
        return (score, "\(projects) in this scan, on average in the top \(top)% of their source; \(recent)% appeared in the last 2 days.")
    }

    /// Where an item's score sits among items from the same source.
    /// - Parameters:
    ///   - item: The item to place.
    ///   - all: Every item in the scan; only those from the same source are compared.
    /// - Returns: 0 (lowest) to 1 (highest); 0.5 if it's the only item from its source.
    static func percentile(of item: FetchedItem, among all: [FetchedItem]) -> Double {
        let peers = all.filter { $0.source == item.source }
        guard peers.count > 1 else { return 0.5 }
        return Double(peers.filter { $0.score < item.score }.count) / Double(peers.count - 1)
    }
}
