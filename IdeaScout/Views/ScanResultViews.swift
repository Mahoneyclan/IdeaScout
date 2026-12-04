// ScanResultViews.swift
// A scan's results page in a search-results style (plan `docs/plans/google-style-ideas.md`, stage G2): the search
// box holding the area, the scanning line with the time so far and the cost, ideas as result cards with a green
// score-and-price line, and the targets a two-layer scan researched.

import SwiftUI
import SwiftData

/// One scan's results page: the search box, the scan's ideas and notes (`LatestScanSection`), its targets, and while
/// it runs, its progress. Searching from its box, or pulling down, scans the box's area again (asks first).
struct ScanResultsView: View {
    /// The scan to show, or `nil` for the running (or latest) scan.
    let digest: Digest?
    @Environment(DigestService.self) private var service
    @Query(sort: \Digest.createdAt, order: .reverse) private var digests: [Digest]
    @Query private var ideas: [KillerIdea]
    @AppStorage(AppSettings.Keys.interestArea) private var firstArea = ""
    @State private var typed = ""
    @State private var asked: ScanRequest?

    /// The scan on screen: the given one, or the one the latest scan saved. A scan that stopped saves nothing, so an
    /// older scan is never shown in its place (owner, 1 Dec 2026: "keep reverting back to previous scan results").
    private var shown: Digest? { digest ?? Self.current(digests, startedAt: service.live.startedAt) }

    /// The scan the latest run saved: the newest one, if it was saved after that run started.
    /// - Parameters:
    ///   - digests: Saved scans, newest first.
    ///   - startedAt: When the latest scan started this session; `nil` if none has run, so the newest is shown.
    static func current(_ digests: [Digest], startedAt: Date?) -> Digest? {
        guard let newest = digests.first else { return nil }
        guard let startedAt else { return newest }
        return newest.createdAt >= startedAt ? newest : nil
    }
    /// The area this page is about: the running scan's while it runs, else the shown scan's.
    private var area: String {
        digest == nil && service.isRefreshing ? service.scanningArea : (shown?.area ?? service.scanningArea)
    }

    var body: some View {
        List {
            Section {
                ScanSearchBox(text: $typed, identifier: "resultsBox", disabled: service.isRefreshing) {
                    asked = ScanRequest(area: $0, askFirst: true)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            LatestScanSection(latest: shown, ideas: ideas, followsScan: digest == nil)
            if let shown, !(digest == nil && service.isRefreshing) { TargetsFoundSection(digest: shown) }
            if digest == nil { RefreshChecklist(live: service.live, isRefreshing: service.isRefreshing) }
        }
        .readableList()
        .navigationTitle(digest == nil && service.isRefreshing ? "Scanning"
                         : shown.map { AppSettings.areaName($0.area, firstArea: firstArea) } ?? "Scan")
        .navigationBarTitleDisplayMode(.inline)
        .pullToRefresh(asked: $asked, pullArea: area)
        .onAppear { if typed.isEmpty { typed = area } }
        .onChange(of: area) { typed = area }
    }
}

/// The rounded search box: type an area, then the magnifying glass (the scan asks first with the cost). Used on the
/// home page and at the top of a results page.
struct ScanSearchBox: View {
    @Binding var text: String
    /// The box's accessibility identifier; its button's is the same with "Button" added.
    var identifier = "areaBox"
    var disabled = false
    /// Called with the trimmed area.
    let search: (String) -> Void
    @FocusState private var typing: Bool

    private var area: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        HStack(spacing: 4) {
            TextField("Search an area, e.g. dog groomers", text: $text)
                .focused($typing)
                .submitLabel(.search)
                .onSubmit(submit)
                .padding(.leading, 20)
                .frame(minHeight: 52)
                .accessibilityIdentifier(identifier)
            Button(action: submit) {
                Image(systemName: "magnifyingglass").font(.title3).frame(width: 48, height: 48)
            }
            .disabled(area.isEmpty || disabled)
            .accessibilityLabel("Scan")
            .accessibilityIdentifier(identifier == "areaBox" ? "scanButton" : identifier + "Button")
            .accessibilityHint("Scans the typed area for app ideas. Asks first.")
            .padding(.trailing, 4)
        }
        .background(Capsule().fill(Color(.secondarySystemGroupedBackground)))
        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.3)))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
    }

    private func submit() {
        guard !area.isEmpty, !disabled else { return }
        typing = false
        search(area)
    }
}

/// "Scanning dog groomers · 1:20 so far · ~$0.45 · keep the app open": a search look promises instant, free results,
/// so this says plainly that a scan takes minutes and costs money (plan G2).
struct ScanningLine: View {
    /// The area's shown name.
    let area: String
    let startedAt: Date?
    /// The estimated cost, e.g. "~$0.45"; empty while it's being read.
    let cost: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Self.text(area: area, elapsed: startedAt.map { context.date.timeIntervalSince($0) } ?? 0, cost: cost))
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44, alignment: .leading)
        }
    }

    /// The line's words.
    /// - Parameters:
    ///   - area: The area's shown name ("Any area" when none).
    ///   - elapsed: Seconds since the scan started.
    ///   - cost: The estimated cost, or empty.
    nonisolated static func text(area: String, elapsed: TimeInterval, cost: String) -> String {
        let name = area == "Any area" ? "any area" : area
        let time = Duration.seconds(max(0, Int(elapsed))).formatted(.time(pattern: .minuteSecond))
        return ["Scanning \(name)", "\(time) so far", cost, "keep the app open"].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// An idea as a search result: its name, a short pitch, then a green line with the score, price and the competitor
/// it undercuts. Tapping opens the idea, where Pick features, Fix weak spots and Plan the build are.
struct ScanResultCard: View {
    let idea: KillerIdea
    /// Marks it NEW (first found in this scan).
    var markNew = false

    /// Darker green in light mode, so the line is easy to read on white (4.5:1 or better).
    static let green = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemGreen
                                                    : UIColor(red: 0.08, green: 0.45, blue: 0.20, alpha: 1) })

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(idea.title).font(.title3.weight(.semibold)).foregroundStyle(Color.accentColor)
                if markNew { Text("NEW").font(.caption2.bold()).foregroundStyle(Self.green) }
                if idea.isSaved {
                    Image(systemName: "bookmark.fill").font(.caption2).foregroundStyle(.indigo).accessibilityLabel("Saved")
                }
            }
            Text(idea.pitch).font(.subheadline).lineLimit(2)
            if !idea.checked {
                QuickTag()
                if let quick = idea.quick { QuickLabels(quick: quick) }
            } else {
                Text(Self.line(idea)).font(.footnote.weight(.semibold)).foregroundStyle(Self.green)
            }
            if idea.criticRejected {
                Text("\(Image(systemName: "xmark.circle")) Rejected by the devil's advocate").font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    static func line(_ idea: KillerIdea) -> String {
        let current = idea.engineVersion >= 1
        return line(score: idea.killerScore,
                    price: current && idea.monthlyPrice >= FiveTests.minimumPrice ? idea.priceText : nil,
                    competitors: current ? idea.competitorList : nil, fillsGap: idea.fillsGap)
    }

    /// The green line, short enough for one or two lines on an iPhone: "4.2 / 5 · US$9 a month · vs Gingr US$100/mo".
    /// - Parameters:
    ///   - score: The killer score (0–5).
    ///   - price: The idea's price as the customer sees it, or `nil` when it has none.
    ///   - competitors: The idea's competitors, or `nil` for ideas judged before competitors were named.
    ///   - fillsGap: Whether no app does this yet.
    nonisolated static func line(score: Double, price: String?, competitors: [Competitor]?, fillsGap: Bool) -> String {
        var parts = [score.formatted(.number.precision(.fractionLength(1))) + " / 5"]
        if let price { parts.append(price) }
        if let competitors {
            let paid = FiveTests.paid(competitors)
            if let cheapest = paid.first {
                let price = FiveTests.money(cheapest.monthlyPrice) + "/mo"
                parts.append(paid.count == 1 ? "vs \(cheapest.name) \(price)" : "vs \(paid.count) apps from \(price)")
            } else if let first = competitors.first {
                parts.append(competitors.count == 1 ? "vs \(first.name)" : "vs \(competitors.count) apps")
            } else if fillsGap {
                parts.append("Fills a gap")
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// "Targets found (5)", folded: each target a two-layer scan researched, with the job, the tool and its price, and
/// the main complaint about it.
struct TargetsFoundSection: View {
    let digest: Digest
    @State private var open = false

    var body: some View {
        let targets = digest.sortedThemes.filter(\.isTarget)
        if !targets.isEmpty {
            Section {
                DisclosureGroup("Targets found (\(targets.count))", isExpanded: $open) {
                    ForEach(targets) { target in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(target.title).font(.subheadline)
                            if !target.paySignals.isEmpty {
                                Text(target.paySignals).font(.caption.weight(.semibold)).foregroundStyle(ScanResultCard.green)
                            }
                            if let complaint = target.itemList.first(where: { $0.source == .webComplaints }) {
                                Text("“\(complaint.title)”").font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                        .padding(.vertical, 2)
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(minHeight: 44)
            } footer: {
                Text("The tools people in this area pay for, each with a real complaint. The ideas aim to do one of their jobs for less.")
            }
        }
    }
}
