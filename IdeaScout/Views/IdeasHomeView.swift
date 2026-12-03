// IdeasHomeView.swift
// The Ideas tab in a Google-search style (owner, 30 Nov 2026: "make the app look and feel like a goole search"; plan
// `docs/plans/google-style-ideas.md`, stage G1): the app's name, one big search box, the saved areas as round shortcut
// tiles, the last few scans ("Recent", replacing the History tab) and "See all ideas". Starting a scan opens its
// results page (ScanResultsView, in ScanResultViews.swift).

import SwiftUI
import SwiftData

struct IdeasHomeView: View {
    @Environment(DigestService.self) private var service
    @Query(sort: \Digest.createdAt, order: .reverse) private var digests: [Digest]
    @Query private var ideas: [KillerIdea]
    @AppStorage(AppSettings.Keys.interestArea) private var firstArea = ""
    @AppStorage(AppSettings.extraInterestAreasKey) private var extraAreas = ""
    @AppStorage(AppSettings.Keys.aiProvider) private var providerRaw = AIProvider.claude.rawValue
    /// A scan asked for by the box or a tile, handed to PullToRefresh (which asks first when it should).
    @State private var asked: ScanRequest?
    @State private var typed = ""
    @State private var showReimagine = false
    @State private var editAreas = false
    /// Opens the results page when a scan starts.
    @State private var showResults = false
    /// Read when the screen appears and when the AI changes, because both read the Keychain.
    @State private var canScan = true
    @State private var cost = ""

    private var areas: [String] { AppSettings.areas(first: firstArea, extra: extraAreas) }
    /// Shown when no area is saved yet ("Try an example"); a tap fills the box, it doesn't scan.
    static let examples = ["Pet care", "Trades", "Cafés", "Freelancers", "Fitness coaching"]
    /// Scans listed under Recent.
    static let recentCount = 5

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    Text("IdeaScout").font(.largeTitle.bold()).padding(.top, 32)
                        .accessibilityAddTraits(.isHeader)
                    if canScan { searchBox } else { setUpAI }
                    tiles
                    // Before any AI is set up, examples show what a scan gives (owner, 3 Dec 2026: build 8 plan).
                    if !canScan { ExampleIdeasSection() }
                    recent
                    NavigationLink { AllIdeasView() } label: {
                        Label("See all ideas", systemImage: "list.number").frame(minHeight: 44)
                    }
                }
                .frame(maxWidth: 600)
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Ideas")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showResults) { ScanResultsView(digest: nil) }
            .navigationDestination(isPresented: $editAreas) { InterestAreasScreen() }
            .sheet(isPresented: $showReimagine) { UndercutView() }
            .pullToRefresh(asked: $asked)
            // A started scan opens its results page, so the progress is in view (owner, 29 Nov 2026).
            .onChange(of: service.isRefreshing) { _, scanning in if scanning { showResults = true } }
            .onAppear(perform: readAI)
            .onChange(of: providerRaw) { readAI() }
        }
    }

    /// The search box: type an area, then the magnifying glass (asks first with the cost).
    private var searchBox: some View {
        VStack(spacing: 8) {
            ScanSearchBox(text: $typed, disabled: service.isRefreshing) {
                asked = ScanRequest(area: $0, askFirst: true)
                typed = ""
            }
            Text(cost.isEmpty ? "" : "Each scan: \(cost). Scanning the same area again today asks first.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    private var setUpAI: some View {
        VStack(spacing: 8) {
            NavigationLink { AISettings() } label: {
                Label("Set up your AI to get ideas", systemImage: "key").frame(maxWidth: .infinity, minHeight: 52)
            }
            .buttonStyle(.borderedProminent)
            Text("Scans need a cloud AI, such as Claude, with your own key. Apple's on-device AI can't write ideas.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    /// The shortcut tiles: one per saved area (scans at once; a repeat today asks first), then Add, Reimagine and
    /// Scan all. With no areas, example tiles fill the box instead.
    private var tiles: some View {
        VStack(alignment: .leading, spacing: 8) {
            if areas.isEmpty {
                Text("Try an example").font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 12)], spacing: 16) {
                if areas.isEmpty {
                    ForEach(Self.examples, id: \.self) { example in
                        AreaTile(title: example, symbol: "lightbulb") { typed = example }
                            .accessibilityHint("Puts \(example) in the search box")
                    }
                }
                ForEach(areas, id: \.self) { area in
                    AreaTile(title: area, symbol: nil, caption: isScanning(area) ? "Scanning…" : nil) {
                        asked = ScanRequest(area: area, askFirst: false)
                    }
                        .disabled(!canScan || service.isRefreshing)
                        .accessibilityLabel("Scan \(area)")
                        .contextMenu {
                            Button("Edit my areas", systemImage: "pencil") { editAreas = true }
                            Button("Remove", systemImage: "trash", role: .destructive) { remove(area) }
                        }
                }
                if areas.count < AppSettings.maxInterestAreas {
                    AreaTile(title: "Add", symbol: "plus") { editAreas = true }
                        .accessibilityLabel("Add an area")
                }
                AreaTile(title: "Reimagine", symbol: "sparkles") { showReimagine = true }
                    .accessibilityLabel("Reimagine an app")
                if areas.count > 1 {
                    AreaTile(title: "Scan all", symbol: "square.grid.2x2") {
                        asked = ScanRequest(area: AppSettings.combinedArea(areas), askFirst: true)
                    }
                    .disabled(!canScan || service.isRefreshing)
                    .accessibilityHint("One scan covering all your areas. Asks first.")
                }
            }
        }
    }

    /// The last few scans; each opens its results page.
    @ViewBuilder private var recent: some View {
        if !digests.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Recent").font(.headline).padding(.bottom, 4)
                ForEach(digests.prefix(Self.recentCount)) { digest in
                    NavigationLink { ScanResultsView(digest: digest) } label: { RecentRow(digest: digest, ideas: ideas) }
                        .buttonStyle(.plain)
                    Divider()
                }
                if digests.count > Self.recentCount {
                    NavigationLink { AllScansView() } label: { Text("All scans").frame(minHeight: 44) }
                }
            }
        }
    }

    /// Whether this area's scan is running (its tile says "Scanning…").
    private func isScanning(_ area: String) -> Bool {
        service.isRefreshing
            && AppSettings.areaKey(service.scanningArea, firstArea: firstArea) == AppSettings.areaKey(area, firstArea: firstArea)
    }

    private func remove(_ area: String) {
        let updated = AppSettings.removing(area, first: firstArea, extra: extraAreas)
        firstArea = updated.first
        extraAreas = updated.extra
    }

    private func readAI() {
        canScan = AppSettings.canMakeIdeas
        cost = canScan ? AppSettings.scanCostText : ""
    }
}

/// A round shortcut tile with a short name under it, like a browser's start page. At least 56 points to tap.
private struct AreaTile: View {
    let title: String
    /// An SF Symbol, or `nil` to show the title's first letter.
    let symbol: String?
    /// Shown under the title instead of it, e.g. "Scanning…".
    var caption: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(Color.accentColor.opacity(0.14)).frame(width: 56, height: 56)
                    if let symbol {
                        Image(systemName: symbol).font(.title2)
                    } else {
                        Text(title.prefix(1).uppercased()).font(.title2.bold())
                    }
                }
                Text(caption ?? title).font(.caption).foregroundStyle(caption == nil ? .primary : .secondary)
                    .lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(width: 84)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
    }
}

/// One line under Recent: the scan's area, when, and how many ideas it kept.
private struct RecentRow: View {
    let digest: Digest
    let ideas: [KillerIdea]
    @AppStorage(AppSettings.Keys.interestArea) private var firstArea = ""

    var body: some View {
        let count = KillerIdea.proposed(by: digest, in: ideas, firstArea: firstArea).count
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(AppSettings.areaName(digest.area, firstArea: firstArea))
                Text(digest.createdAt.formatted(date: Calendar.current.isDateInToday(digest.createdAt) ? .omitted : .abbreviated,
                                                time: .shortened) + " · \(count) idea\(count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}
