// RootView.swift
// The app's top level: three tabs (Ideas, Saved, Settings; History merged into Ideas, owner 30 Nov 2026) and the
// first-launch welcome screens. Also "All scans", opened from the Ideas home. Opening the app never scans; the user taps Scan or pulls down on Ideas (owner, 29 Nov 2026).

import SwiftUI
import SwiftData

/// The tab bar. Shows the welcome screens until they're finished.
struct RootView: View {
    /// Whether the welcome screens are done.
    @AppStorage(AppSettings.Keys.onboarded) private var onboarded = false

    var body: some View {
        TabView {
            Tab("Ideas", systemImage: "magnifyingglass") { IdeasHomeView() }
            Tab("Saved", systemImage: "bookmark") { IdeasView() }
            Tab("Settings", systemImage: "gearshape") { SettingsView() }
        }
        // A tab bar on iPhone; on iPad the tabs can also be shown as a sidebar (Apple's iPad convention).
        .tabViewStyle(.sidebarAdaptable)
        .fullScreenCover(isPresented: Binding(get: { !onboarded && !AppSettings.isRunningTests }, set: { _ in })) {
            WelcomeView()
        }
    }
}

/// "All scans": every scan, newest first, named by area and date. Each row shows the scan's best idea and pain
/// clusters; tapping one opens its results page. It never scans (flow review, 29 Nov 2026).
struct AllScansView: View {
    @Query(sort: \Digest.day, order: .reverse) private var digests: [Digest]
    /// All killer ideas, to find each day's best.
    @Query private var ideas: [KillerIdea]
    @AppStorage(AppSettings.Keys.interestArea) private var firstArea = ""

    var body: some View {
        List(digests) { digest in
            let name = AppSettings.areaName(digest.area, firstArea: firstArea)
            NavigationLink {
                ScanResultsView(digest: digest)
            } label: {
                HistoryRow(digest: digest, area: name,
                           best: KillerIdea.proposed(by: digest, in: ideas, firstArea: firstArea).first)
            }
        }
        .overlay {
            if digests.isEmpty {
                ContentUnavailableView("No scans yet", systemImage: "calendar",
                                       description: Text("Scan an area on the Ideas tab. Each scan's ideas, common complaints and trends then appear here."))
            }
        }
        .readableList()
        .navigationTitle("All scans")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One scan in History: its area and date ("Dog groomers · 29 Nov", or "· Today"), its best idea with Killer/Almost
/// there, and its pain clusters (or its top trends when there are none).
struct HistoryRow: View {
    /// The scan to summarise.
    let digest: Digest
    /// The scan's area as shown ("Any area" when none).
    let area: String
    /// The best idea proposed that day, if any.
    let best: KillerIdea?

    var body: some View {
        let clusters = digest.sortedThemes.filter(\.isPainCluster)
        VStack(alignment: .leading, spacing: 4) {
            Text(area + " · " + (Calendar.current.isDateInToday(digest.day)
                                 ? "Today " + digest.createdAt.formatted(date: .omitted, time: .shortened)
                                 : digest.day.formatted(.dateTime.day().month(.abbreviated).year())))
                .font(.headline)
            if let best {
                HStack(alignment: .firstTextBaseline) {
                    Label(best.title, systemImage: "flame").font(.subheadline.weight(.medium))
                    Spacer()
                    KillerStatusLabel(score: best.killerScore, rejected: best.criticRejected)
                }
            }
            if !clusters.isEmpty {
                Text("Pains: " + clusters.prefix(3).map(\.title).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            } else {
                Text(digest.sortedThemes.filter { !$0.isCatchAll }.prefix(3).map(\.title).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}
