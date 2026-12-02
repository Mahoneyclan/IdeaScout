// RefreshViews.swift
// The Ideas tab's scan pieces: the latest scan's ideas, the Scan pop-up with its cost (also opened by pulling down),
// and why there are no ideas yet.

import SwiftUI
import SwiftData

/// "Latest scan": while scanning, which step it's on; afterwards the scan's area and time, its best ideas (NEW when
/// first found that day), its latest note, and a link to everything it found. Offers to save a typed area.
struct LatestScanSection: View {
    /// The most recent scan, of any area and day.
    let latest: Digest?
    /// All ideas, to pick the scan's.
    let ideas: [KillerIdea]
    /// Show the running scan's progress instead (the results page for the current scan); `false` for an older scan.
    var followsScan = true
    @Environment(DigestService.self) private var service
    @AppStorage(AppSettings.Keys.interestArea) private var firstArea = ""
    @AppStorage(AppSettings.extraInterestAreasKey) private var extraAreas = ""
    /// Where the Ideas list scrolls to when a scan starts, so its progress is in view (owner, 29 Nov 2026).
    static let progressID = "scanProgress"
    /// At most this many ideas here; the rest are a tap away, so the tab stays short on iPhone.
    private let shown = QuickIdeas.maxIdeas
    /// The scan's estimated cost, read when scanning starts (it reads the Keychain).
    @State private var cost = ""

    var body: some View {
        if followsScan && service.isRefreshing {
            Section("Scanning") {
                ScanningLine(area: AppSettings.areaName(service.scanningArea, firstArea: firstArea),
                             startedAt: service.live.startedAt, cost: cost)
                    .task { cost = AppSettings.scanCostText }
                // The checklist below is the progress; this row just says which step it's on (same step names).
                let step = service.stage?.rawValue ?? 1
                Label("Step \(step) of \(service.live.names.count): " + service.live.names[min(step, service.live.names.count) - 1], systemImage: "magnifyingglass")
                    .font(.subheadline)
                    .frame(minHeight: 44, alignment: .leading)
                    .id(Self.progressID)
            }
        } else if let latest {
            let found = KillerIdea.proposed(by: latest, in: ideas, firstArea: firstArea).filter { !$0.isDismissed }
            let name = AppSettings.areaName(latest.area, firstArea: firstArea)
            Section {
                ForEach(found.prefix(shown), id: \.key) { idea in
                    NavigationLink { KillerIdeaDetailView(idea: idea) } label: {
                        ScanResultCard(idea: idea, markNew: idea.isNew(in: latest))
                    }
                }
                if found.isEmpty {
                    Text("No ideas from this scan.").font(.subheadline)
                }
                // Show the reason inline (e.g. limit reached, every idea rejected) rather than a count.
                if let note = service.lastError ?? latest.warnings.last.map({ DigestWarning.parts($0).message }) {
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
                NavigationLink {
                    DigestContentView(digest: latest).navigationTitle(name)
                } label: {
                    Text(found.count > shown ? "See all \(found.count) ideas, complaints and trends" : "See complaints and trends")
                        .frame(minHeight: 44, alignment: .leading)
                }
                if let added = AppSettings.adding(latest.area, first: firstArea, extra: extraAreas) {
                    Button("Save \(latest.area) to my areas", systemImage: "plus") {
                        firstArea = added.first
                        extraAreas = added.extra
                    }
                    .frame(minHeight: 44)
                }
            } header: {
                Text("\(name) · " + latest.createdAt.formatted(
                    date: Calendar.current.isDateInToday(latest.createdAt) ? .omitted : .abbreviated, time: .shortened))
            }
        } else if let error = service.lastError {
            // The latest scan stopped and saved nothing: say why, never show an older scan instead.
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("This scan stopped", systemImage: "exclamationmark.triangle").font(.subheadline.weight(.semibold))
                    Text(error).font(.subheadline)
                    Text("Nothing was saved, and only the steps that ran were charged. The steps below show where it stopped.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("No scans yet", systemImage: "magnifyingglass").font(.subheadline)
                    Text("Search an area, or tap one of yours, on the Ideas tab.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Scan pop-up

/// A scan someone asked for: which area, and whether to show the cost pop-up even for the area's first scan today.
struct ScanRequest: Equatable {
    /// The area to scan (a combined one for "Scan all my areas"; empty for any area).
    var area: String
    /// Typed areas, "Scan all" and pulling down ask first; a tap on one of my areas doesn't (owner, 29 Nov 2026).
    var askFirst: Bool
}

/// Scans ask first in a pop-up with the cost (owner, 17 Nov 2026), except a tap on one of my areas, which scans at
/// once unless that area was already scanned today (owner, 29 Nov 2026: "No, scan at once"; "pop-up for repeats
/// only"). Pulling down the Ideas list asks for the first saved area. Without a cloud AI a scan can't make ideas, so
/// it says how to set one up instead (flow review, 29 Nov 2026). Consent always comes first.
struct PullToRefresh: ViewModifier {
    @Environment(DigestService.self) private var service
    /// A scan asked for by the box, an area button or "Scan all"; handled here, then cleared.
    @Binding var asked: ScanRequest?
    /// The area pulling down scans: the first saved area, or a results page's own area.
    var pullArea: String?
    @State private var showConsent = false
    /// Shows the "Scan …?" pop-up.
    @State private var confirm = false
    /// Shows "Set up your AI first".
    @State private var needsAI = false
    /// Shows "Type an area first": every scan is about an area (owner, 1 Dec 2026).
    @State private var needsArea = false
    /// The area the pop-up is for.
    @State private var area = ""
    /// Whether the request wants the pop-up even for a first scan today.
    @State private var askFirst = true
    @Query(sort: \Digest.createdAt, order: .reverse) private var digests: [Digest]
    @AppStorage(AppSettings.Keys.dailyCap) private var dailyCap = AppSettings.defaultDailyCap
    @AppStorage(AppSettings.Keys.aiProvider) private var providerRaw = AIProvider.claude.rawValue
    /// Read when the pop-up opens, because it reads the Keychain.
    @State private var costText = ""

    /// Whether this area was already scanned today (scans of other areas don't count).
    private var hasToday: Bool {
        let first = AppSettings.interestArea
        return digests.contains {
            Calendar.current.isDateInToday($0.day)
                && AppSettings.areaKey($0.area, firstArea: first) == AppSettings.areaKey(area, firstArea: first)
        }
    }

    func body(content: Content) -> some View {
        content
            // The pull only opens the pop-up; the scan itself runs after "Scan", with its own progress rows.
            .refreshable { request(ScanRequest(area: pullArea ?? AppSettings.defaultScanArea, askFirst: true)) }
            .onChange(of: asked) {
                guard let next = asked else { return }
                asked = nil
                request(next)
            }
            .sheet(isPresented: $showConsent) {
                ConsentView(provider: AppSettings.provider) { agreed in
                    // "Don't share" switches to Apple's AI, as on the welcome screens; the Scan box then offers the AI setup.
                    if agreed { proceed() } else { providerRaw = AIProvider.apple.rawValue }
                }
            }
            .alert(Self.title(area: AppSettings.areaName(area, firstArea: AppSettings.interestArea), again: hasToday),
                   isPresented: $confirm) {
                Button("Cancel", role: .cancel) {}
                Button("Scan (\(costText))") { let area = area; Task { await service.refresh(area: area) } }
            } message: {
                let spent = UsageTracker.summary().today.cost.formatted(.currency(code: "USD"))
                let limit = dailyCap > 0 ? " of \(dailyCap.formatted(.currency(code: "USD")))" : ""
                Text((hasToday ? "This area was already scanned today. " : "5 ideas in seconds, then a web look-up for each. ")
                     + "Spent today: \(spent)\(limit).")
            }
            .alert("Type an area first", isPresented: $needsArea) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Scans look for complaints and trends about one area, such as \"dog groomers\". Type it in the search box, or save it as one of your areas.")
            }
            .alert("Set up your AI first", isPresented: $needsAI) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Scans need a cloud AI, such as Claude, with your own key. Add one in Settings → AI & costs.")
            }
    }

    /// The pop-up's title.
    /// - Parameters:
    ///   - area: The area's shown name ("Any area" when none).
    ///   - again: Whether this area was already scanned today.
    /// - Returns: "Scan dog groomers?", "Scan any area?" or "Scan dog groomers again today?".
    nonisolated static func title(area: String, again: Bool) -> String {
        let name = area == "Any area" ? "any area" : area
        return "Scan \(name)" + (again ? " again today?" : "?")
    }

    /// Whether a scan shows the cost pop-up: when the request asks for it, or when the area was already scanned
    /// today, so a second tap can't charge twice without asking.
    nonisolated static func showsPopUp(askFirst: Bool, scannedToday: Bool) -> Bool { askFirst || scannedToday }

    /// The AI setup when there's no cloud AI, consent before its first use, then the pop-up or the scan.
    /// - Parameter request: The area and whether to ask first.
    private func request(_ request: ScanRequest) {
        guard !service.isRefreshing else { return }
        if request.area.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { needsArea = true; return }
        area = request.area
        askFirst = request.askFirst
        if !AppSettings.canMakeIdeas { needsAI = true; return }
        costText = AppSettings.scanCostText
        if AppSettings.needsConsent { showConsent = true }
        else { proceed() }
    }

    /// After consent: the pop-up when it's needed, otherwise the scan straight away.
    private func proceed() {
        if Self.showsPopUp(askFirst: askFirst, scannedToday: hasToday) { confirm = true }
        else { let area = area; Task { await service.refresh(area: area) } }
    }
}

extension View {
    /// Pull down to scan (asks first); the box, area tiles and "Scan all" scan through `asked`.
    /// - Parameters:
    ///   - asked: Set to a request to scan; it's cleared once handled.
    ///   - pullArea: The area pulling down scans; `nil` for the first saved area.
    func pullToRefresh(asked: Binding<ScanRequest?>, pullArea: String? = nil) -> some View {
        modifier(PullToRefresh(asked: asked, pullArea: pullArea))
    }
}

// MARK: - No ideas yet

/// Shown on the Ideas tab when there are no ideas to list: why, and what to do (usability review, 17 Nov 2026).
struct IdeasEmptyState: View {
    /// Today's latest note (a warning from the last scan), if any.
    let lastNote: String?
    let refreshedToday: Bool
    /// Read when the screen appears (it reads the Keychain); `nil` until then, or when there's nothing to add.
    @State private var reason: NoIdeasReason?
    @State private var checked = false

    var body: some View {
        if let reason {
            VStack(alignment: .leading, spacing: 8) {
                Label(reason.title, systemImage: reason.needsAISettings ? "key" : "lightbulb").font(.headline)
                Text(reason.message).foregroundStyle(.secondary)
                if reason.needsAISettings {
                    NavigationLink { AISettings() } label: { Text("Set up your AI").frame(minHeight: 44) }
                }
            }
            .padding(.vertical, 4)
        } else if !checked {
            Color.clear.frame(height: 1)
                .onAppear {
                    checked = true
                    reason = NoIdeasReason.make(hasCloudAI: AppSettings.provider.isCloud
                                                    && AppSettings.makeClient(for: AppSettings.provider) != nil
                                                    && AppSettings.hasConsent(AppSettings.provider),
                                                overLimit: AppSettings.isOverDailyCap, refreshedToday: refreshedToday,
                                                lastNote: lastNote)
                }
        }
    }
}

/// Why the Ideas tab is empty, in plain words, and whether the fix is in the AI settings.
struct NoIdeasReason: Equatable {
    var title: String
    var message: String
    var needsAISettings = false

    /// The most useful reason first: no AI that can make ideas, then the spending limit, then the last scan's note.
    /// - Returns: `nil` when nothing is wrong and there's simply been no scan yet (the Latest scan section already
    ///   says what to do).
    static func make(hasCloudAI: Bool, overLimit: Bool, refreshedToday: Bool, lastNote: String?) -> NoIdeasReason? {
        if !hasCloudAI {
            return NoIdeasReason(title: "Ideas need a cloud AI",
                                 message: "Apple's on-device AI can only group trends. Add a Claude key (or another AI's) "
                                    + "and agree to share data with it, then scan.", needsAISettings: true)
        }
        if overLimit {
            return NoIdeasReason(title: "Today's spending limit is reached",
                                 message: "Scan again tomorrow, or raise the daily limit.", needsAISettings: true)
        }
        if refreshedToday, let lastNote, !lastNote.isEmpty {
            return NoIdeasReason(title: "No ideas from today's scan", message: lastNote)
        }
        return refreshedToday ? NoIdeasReason(title: "No ideas from today's scan",
                                              message: "Every idea was too weak or rejected. Try again tomorrow, or widen your interest area in Settings.") : nil
    }
}
