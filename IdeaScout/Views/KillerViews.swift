// KillerViews.swift
// Killer ideas on screen: "All ideas" (the ranked lists with area filters, opened from the Ideas home), idea cards and
// badges. The home page is IdeasHomeView.swift; the detail screen is KillerIdeaDetailView.swift.

import SwiftUI
import SwiftData
import UIKit

// MARK: - Scores, badges and cards

/// The review scores: names, symbols and fields, used by the detail screen and the weakest-score summary.
enum KillerScoreMetrics {
    /// Name, symbol and field of each score, in display order. `canBeUnscored` marks scores that older
    /// ideas don't have (stored as 0), which are shown as "Not scored" and left out of the weakest score.
    static var metrics: [(name: String, symbol: String, value: KeyPath<KillerIdea, Int>, canBeUnscored: Bool)] { [
        ("Pain", "bandage", \.pain, false),
        ("Willing to pay", "dollarsign.circle", \.willingToPay, false),
        ("Buildable solo", "hammer", \.buildability, true),
        ("Sales channel", "storefront", \.channelScore, true),
        ("Gap", "arrow.triangle.branch", \.gap, false),
        ("Fit for me", "person.crop.circle.badge.checkmark", \.fit, false),
        ("Why now", "clock", \.timing, false),
    ] }

    /// The scores this idea was actually given: older ideas leave out buildability and sales channel.
    /// - Parameter idea: The idea to check.
    /// - Returns: Name, symbol and value of each scored measure, in display order.
    static func scored(_ idea: KillerIdea) -> [(name: String, symbol: String, value: Int)] {
        metrics.map { ($0.name, $0.symbol, idea[keyPath: $0.value], $0.canBeUnscored) }
            .filter { !($0.3 && $0.2 == 0) }
            .map { ($0.0, $0.1, $0.2) }
    }

    /// The lowest score the idea was given: an idea is only as strong as its weakest point.
    /// - Parameter idea: The idea to check.
    /// - Returns: The measure's label and score; ("", 0) only if no measure was scored.
    static func weakest(_ idea: KillerIdea) -> (name: String, value: Int) {
        scored(idea).map { ($0.name, $0.value) }.min { $0.1 < $1.1 } ?? ("", 0)
    }

}

/// The killer score in a capsule: orange when it clears the quality bar, grey for a near-miss.
struct KillerScoreBadge: View {
    /// The killer score (0–5).
    let score: Double
    @AppStorage(AppSettings.Keys.qualityBar) private var qualityBar = AppSettings.defaultQualityBar

    var body: some View {
        Text(score.formatted(.number.precision(.fractionLength(1))) + " / 5")
            .font(.headline.monospacedDigit())
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background((score >= qualityBar ? Color.orange : Color.gray).opacity(0.2), in: Capsule())
            .accessibilityLabel("Score \(score.formatted(.number.precision(.fractionLength(1)))) out of 5")
    }
}

/// Labels an idea "Killer" (score at or above the quality bar, which the user can change), "Almost there", or
/// "Not worth testing" when the devil's advocate rejected it, whatever its score.
/// Recomputed on screen, so changing the bar relabels saved ideas at once.
struct KillerStatusLabel: View {
    /// The killer score (0–5).
    let score: Double
    /// The devil's advocate judged it not worth a one-week test.
    var rejected = false
    @AppStorage(AppSettings.Keys.qualityBar) private var qualityBar = AppSettings.defaultQualityBar

    var body: some View {
        if rejected {
            Label("Not worth testing, says the devil's advocate", systemImage: "xmark.octagon")
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
        } else {
            let killer = score >= qualityBar
            Label(killer ? "Killer" : "Almost there", systemImage: killer ? "flame.fill" : "scope")
                .font(.caption2.bold())
                .foregroundStyle(killer ? Color.orange : Color.secondary)
        }
    }
}

/// A card for one idea, used in the leaderboard, History days and Saved: title, score, status, pitch,
/// buyer and price, weakest score, and how many days it has come back.
struct KillerIdeaCard: View {
    /// The idea to show.
    let idea: KillerIdea
    /// Marks it NEW (first found in the latest scan).
    var markNew = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(idea.title).font(.headline)
                Spacer()
                if idea.checked { KillerScoreBadge(score: idea.killerScore) }
            }
            HStack {
                if idea.checked {
                    KillerStatusLabel(score: idea.killerScore, rejected: idea.criticRejected)
                } else {
                    QuickTag()
                }
                if markNew { Text("NEW").font(.caption2.bold()).foregroundStyle(.green) }
                if idea.isSaved {
                    Image(systemName: "bookmark.fill").font(.caption2).foregroundStyle(.indigo)
                        .accessibilityLabel("Saved")
                }
                Text("Last seen \(idea.lastSeen.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if !idea.area.isEmpty && idea.undercutApp.isEmpty {
                Label(idea.area, systemImage: "scope").font(.caption2).foregroundStyle(.secondary)
                    .accessibilityLabel("Interest area: \(idea.area)")
            }
            if !idea.undercutApp.isEmpty {
                Label("Gap spotted in \(idea.undercutApp)", systemImage: "sparkles")
                    .font(.caption2.bold()).foregroundStyle(.purple)
            }
            if idea.backWithNewEvidence {
                Label("Back with new evidence", systemImage: "arrow.uturn.up")
                    .font(.caption2.bold()).foregroundStyle(.teal)
            }
            if idea.checked { IdeaKindTag(idea: idea) }
            Text(idea.pitch).font(.subheadline)
            if !idea.checked {
                if let quick = idea.quick { QuickLabels(quick: quick) }
            } else {
            Text("\(idea.buyer) · " + (idea.engineVersion >= 1 && idea.monthlyPrice >= FiveTests.minimumPrice
                                         ? (idea.salesPlan.map { "\($0.model.label), " } ?? "") + idea.priceText : idea.pricing))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if let weakest = idea.principles.min(by: { $0.score < $1.score }) {
                    Text("Weakest: \(weakest.name) " + (weakest.known ? "\(weakest.score)/5" : "no proof yet")).font(.caption).foregroundStyle(.secondary)
                } else {
                    let weakest = KillerScoreMetrics.weakest(idea)
                    Text("Weakest: \(weakest.name) \(weakest.value)/5 · older scoring").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if idea.timesSeen > 1 {
                    Label("\(idea.timesSeen) days", systemImage: "arrow.clockwise")
                        .font(.caption2.bold()).foregroundStyle(.orange)
                        .accessibilityLabel("Came back on \(idea.timesSeen) days")
                }
            }
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Ideas tab

/// "All ideas": every idea so far, best first: killers (at or above the quality bar), then near-misses, then rejected,
/// with area filters. Opened from the Ideas home ("See all ideas"; Google-style plan, 30 Nov 2026).
/// Ideas that come back on several days show how many days, without a ranking bonus.
struct AllIdeasView: View {
    @Environment(\.modelContext) private var context
    @Environment(DigestService.self) private var service
    @Query private var ideas: [KillerIdea]
    @Query(sort: \Digest.createdAt, order: .reverse) private var digests: [Digest]
    @AppStorage(AppSettings.Keys.qualityBar) private var qualityBar = AppSettings.defaultQualityBar
    /// The idea waiting for "Dismiss" confirmation.
    @State private var pendingDismiss: KillerIdea?
    /// The area filter on the full list (an area key), or `nil` for all.
    @State private var areaFilter: String?
    @AppStorage(AppSettings.Keys.interestArea) private var firstArea = ""

    /// Today's latest scan, of any area.
    private var today: Digest? { digests.first { Calendar.current.isDateInToday($0.day) } }

    /// Ideas not dismissed: those judged on the five principles first, then best killer score.
    private var ranked: [KillerIdea] { ideas.filter { !$0.isDismissed }.sorted(by: KillerIdea.ranksAbove) }

    var body: some View {
        let filters = KillerIdea.areaFilters(ranked, firstArea: firstArea)
        // A filter whose area has no ideas left (all dismissed) falls back to all.
        let filter = filters.contains { $0.key == areaFilter } ? areaFilter : nil
        let shown = KillerIdea.inArea(filter, ranked, firstArea: firstArea)
        let unchecked = shown.filter { !$0.checked }
        let killers = shown.filter { $0.checked && !$0.criticRejected && $0.killerScore >= qualityBar }
        let nearMisses = shown.filter { $0.checked && !$0.criticRejected && $0.killerScore < qualityBar }
        let rejected = shown.filter { $0.checked && $0.criticRejected }
        List {
            if !service.isRefreshing && ranked.isEmpty {
                Section {
                    IdeasEmptyState(lastNote: service.lastError ?? today?.warnings.last.map { DigestWarning.parts($0).message },
                                    refreshedToday: today != nil)
                }
            }
            if filters.count > 1 {
                Section("All ideas") {
                    FlowLayout(spacing: 8) {
                        ChoiceChip(title: "All", isSelected: filter == nil) { areaFilter = nil }
                        ForEach(filters, id: \.key) { area in
                            ChoiceChip(title: area.name, isSelected: filter == area.key) { areaFilter = area.key }
                                .accessibilityLabel("Show \(area.name) ideas")
                        }
                    }
                }
            }
            if !killers.isEmpty {
                Section("Killer ideas") { rows(killers) }
            }
            if !nearMisses.isEmpty {
                Section {
                    rows(nearMisses, offset: killers.count)
                } header: {
                    Text("Almost there")
                } footer: {
                    Text("Survived the devil's advocate but scored below your minimum score (\(qualityBar.formatted()) / 5). They can climb if they come back on later days.")
                }
            }
            if !rejected.isEmpty {
                Section {
                    rows(rejected, offset: killers.count + nearMisses.count)
                } header: {
                    Text("Not worth testing")
                } footer: {
                    Text("The devil's advocate didn't think these worth a one-week test; its reason is on each idea. You can still improve them or disagree.")
                }
            }
            if !unchecked.isEmpty {
                Section {
                    rows(unchecked, offset: killers.count + nearMisses.count + rejected.count)
                } header: {
                    Text("Not checked yet")
                } footer: {
                    Text("Quick ideas from a search: no score until they're checked against the real market.")
                }
            }
        }
        .readableList()
        .navigationTitle("All ideas")
        .navigationBarTitleDisplayMode(.inline)
        // An alert rather than a confirmation dialog: it comes from a swipe, so on iPad there's no button to point at.
        .alert("Dismiss \(pendingDismiss?.title ?? "this idea")?",
               isPresented: Binding(get: { pendingDismiss != nil }, set: { if !$0 { pendingDismiss = nil } })) {
            Button("Cancel", role: .cancel) { pendingDismiss = nil }
            Button("Dismiss", role: .destructive) {
                // Hidden rather than deleted, so its history and a saved copy are kept.
                if let idea = pendingDismiss { idea.isDismissed = true; context.saveOrReport("the dismissal") }
                pendingDismiss = nil
            }
        } message: {
            Text(pendingDismiss?.isSaved == true
                 ? "It's hidden from this list but stays in Saved. It comes back if it's proposed again."
                 : "It's hidden from this list. It comes back if it's proposed again on a later day.")
        }
    }

    /// `offset` keeps the rank numbering continuous across sections.
    private func rows(_ list: [KillerIdea], offset: Int = 0) -> some View {
        ForEach(Array(list.enumerated()), id: \.element.key) { index, idea in
            NavigationLink {
                KillerIdeaDetailView(idea: idea)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Text("\(offset + index + 1)").font(.title3.bold().monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel("Number \(offset + index + 1).")
                    KillerIdeaCard(idea: idea)
                }
                // VoiceOver reads the card as one item rather than piece by piece.
                .accessibilityElement(children: .combine)
            }
            .swipeActions(edge: .trailing) {
                Button("Dismiss", role: .destructive) { pendingDismiss = idea }
            }
            .swipeActions(edge: .leading) {
                Button(idea.isSaved ? "Unsave" : "Save", systemImage: idea.isSaved ? "bookmark.slash" : "bookmark") {
                    idea.toggleSaved()
                    context.saveOrReport("your change")
                }
                .tint(.indigo)
            }
        }
    }
}
