// DigestService.swift
// Runs a refresh and saves the result. The steps, in order (2–7 are in DigestService+Steps.swift):
//  1. Look up today's earlier scan; if that fails, stop before anything is paid for.
//  2. Fetch every enabled source in parallel (the files in Sources/); remove duplicates and noise.
//  3. Choose up to N items by signal: 40% demand, 40% supply, 20% timing (selectBySignal).
//  4. Pick the AI (AppSettings.makeSummarizer), respecting consent and the daily spending limit.
//  5. Trend step: themes, pain clusters, translations, noise. On failure fall back to keyword grouping.
//  6. Never replace a better digest from earlier today with a weaker one.
//  7. Save the digest immediately, so a later failure can't lose it.
//  8. Idea step (cloud AI only): KillerEngine; merge survivors into the leaderboard (KillerIdea).
// Refreshes only run when the user pulls down and confirms (owner, 29 Nov 2026): none on launch or in the background.
// Each scan is for one interest area (InterestAreas.swift); scans of different areas on the same day are kept apart.
// Also: starring projects, variant suggestions, and removing retired sources.

import Foundation
import SwiftData

/// Fetches sources, asks the AI for themes and ideas, and saves the day's digest. Runs on the main thread
/// (`@MainActor`) because it drives the UI and uses the main SwiftData context; network and AI calls are
/// `await`ed, so the UI stays responsive. Helpers marked `nonisolated` are pure functions that tests call directly.
@MainActor
@Observable
final class DigestService {
    /// The single shared instance, injected into SwiftUI by IdeaScoutApp.
    static let shared = DigestService(dependencies: TestMode.isUITesting ? TestMode.dependencies : .live)

    /// Everything a refresh depends on outside this class. The app uses `.live`; tests pass stand-ins
    /// (fake sources, a scripted AI) so every refresh rule can be tested offline.
    struct Dependencies {
        /// The sources to fetch for an interest area, in priority order (earlier sources keep their label on duplicates).
        var makeFetchers: @MainActor (_ area: String) -> [any ItemFetcher]
        /// The AI to use (respecting provider choice, keys and consent).
        var makeSummarizer: @MainActor () -> any Summarizer
        /// The free AI to switch to when the daily spending limit is reached.
        var freeSummarizer: @MainActor () -> any Summarizer
        /// Whether today's AI spending has reached the limit.
        var isOverDailyCap: @MainActor () -> Bool
        /// Whether a cloud provider is chosen with a key but no consent.
        var needsConsent: @MainActor () -> Bool
        /// A client for one scan step when Claude's "Mixed" is chosen; `nil` uses the summariser's own client.
        var stepClient: @MainActor (ScanStep) -> (any LLMClient)? = { _ in nil }
        /// The client for the web price check (Claude Haiku 5.5 with web search); `nil` skips it.
        var priceChecker: @MainActor () -> (any WebSearchClient & LLMClient)? = { nil }
        /// Reads a web address (Apple's public review feed for "Reimagine an app"); tests pass a stand-in.
        var httpGet: @Sendable (URL) async throws -> Data = { try await HTTP.get($0) }
        /// The user's topics, used to group items by keyword when the AI fails.
        var topics: @MainActor () -> [String] = { AppSettings.topics }
        /// Whether scans may use the two-layer method. Always in the app: with Claude every scan is the two-layer scan, so
        /// complaints and trends come from the searched area (owner, 1 Dec 2026). Tests of the classic scan turn it off.
        var twoLayer: @MainActor () -> Bool = { true }
        /// Whether scans of an area are quick scans (5 ideas, then the web look-up; owner, 2 Dec 2026). Always in the
        /// app; tests of the older scans turn it off.
        var quickIdeas: @MainActor () -> Bool = { true }

        /// The real app: settings, Keychain, StoreKit and notifications.
        static let live = Dependencies(
            makeFetchers: { DigestService.enabledFetchers(area: $0) },
            makeSummarizer: { AppSettings.makeSummarizer() },
            freeSummarizer: {
                AppleSummarizer.isAvailable ? AppleSummarizer() as any Summarizer : KeywordSummarizer(topics: AppSettings.topics)
            },
            isOverDailyCap: { AppSettings.isOverDailyCap },
            needsConsent: { AppSettings.needsConsent },
            stepClient: { AppSettings.stepClient($0) },
            priceChecker: { AppSettings.priceCheckClient() })
    }

    /// What this instance uses for sources, AI and notifications.
    @ObservationIgnored let dependencies: Dependencies

    /// Creates the service. The app uses one shared instance; tests create their own.
    /// - Parameter dependencies: `.live` in the app; stand-ins in tests.
    init(dependencies: Dependencies = .live) {
        self.dependencies = dependencies
    }
    /// True while a refresh runs (drives the progress row and disables the refresh button).
    private(set) var isRefreshing = false
    /// The area of the running (or last) scan, for the results page and the area's tile.
    private(set) var scanningArea = ""
    /// Which step a running refresh is on, for the progress shown on screen.
    private(set) var stage: Stage?
    /// What the running (or last) refresh has found so far, shown step by step on the Ideas tab.
    var live = LiveRefresh()   // set by the scan steps here and in DigestService+Targets.swift; screens only read it

    /// The five refresh steps; raw values are the step numbers in the checklist (names in LiveRefresh+Steps.swift).
    enum Stage: Int, CaseIterable {
        /// Steps 1–5: fetch sources, trend step, idea step (pass 1), devil's advocate (pass 2), web price check.
        case fetching = 1, trends, ideas, critique, priceCheck
    }
    /// Why the last refresh didn't produce a new digest (nothing found, kept an earlier
    /// digest…), shown on the Ideas tab. Cleared when a refresh starts.
    var lastError: String?
    /// The key of the idea whose starter kit is being made, or `nil`. Only one kit is made at a time.
    var makingStarterKitFor: String?
    /// The key of the idea being improved, or `nil`. Only one improvement runs at a time.
    var improvingIdea: String?
    /// What the running improvement is doing, for the screen ("Round 2 of 3: rewriting…").
    var improveStep = ""
    /// The key of the idea being shaped, or `nil`. Only one shaping round runs at a time.
    var shapingIdea: String?
    /// What the running shaping round is doing, for the screen.
    var shapeStep = ""
    /// What "Reimagine an app" is doing, for the screen; empty when it isn't running. Only one runs at a time.
    var undercutStep = ""

    /// The database, set by IdeaScoutApp at launch. Refreshes do nothing until it's set.
    @ObservationIgnored var container: ModelContainer?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    // MARK: - Refresh

    /// Builds today's digest for one interest area (the user confirmed), replacing an earlier one from today for the
    /// same area unless it's better; other areas' scans are left alone.
    /// The work runs in its own task, so it isn't cancelled if the screen that started it goes away
    /// (a view's `.task` is cancelled when the view disappears, which would stop the AI call).
    /// If a refresh is already running, waits for it instead of starting another.
    /// - Parameter area: The area to scan: a saved one or a searched one. The screens never pass an empty area (they
    ///   ask for one first; owner, 1 Dec 2026); tests use an empty one for a scan that isn't about any area.
    func refresh(area: String) async {
        if let running = refreshTask {
            await running.value
            return
        }
        let area = area.trimmingCharacters(in: .whitespacesAndNewlines)
        scanningArea = area
        let task = Task { await performRefresh(area: area) }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    /// The refresh itself (see the steps at the top of this file). Saves to the database; never throws:
    /// problems become digest warnings or `lastError`.
    private func performRefresh(area: String) async {
        guard let context = container?.mainContext else { return }
        let today = Calendar.current.startOfDay(for: .now)
        // Without knowing today's scan, a new one could be saved twice or replace a better one, so stop before paying.
        guard let todays = context.fetchOrLog(FetchDescriptor<Digest>(predicate: #Predicate { $0.day == today }),
                                              "today's scan") else {
            lastError = "IdeaScout couldn't check today's ideas, so nothing was run or charged. Please try again."
            return
        }
        let firstArea = AppSettings.interestArea
        let existing = todays.filter { AppSettings.areaKey($0.area, firstArea: firstArea) == AppSettings.areaKey(area, firstArea: firstArea) }

        isRefreshing = true
        live = LiveRefresh(startedAt: .now)
        begin(.fetching)
        lastError = nil
        // The checklist stays on screen after this, folded as "How it went", until the next refresh.
        defer { isRefreshing = false; stage = nil; live.finish() }

        if let writer = quickWriter(area: area) {
            await runQuickScan(area: area, writer: writer, replacing: existing, day: today, context: context)
            return
        }

        let trends: TrendResult
        let builtThemes: [ThemeBuilder.Built]
        if let clients = twoLayerClients(area: area) {
            // Two-layer scan (test switch on, Claude): targets first, then research on the best 5.
            guard let found = await findAndResearchTargets(area: area, writer: clients.writer, searcher: clients.searcher)
            else { return }
            (trends, builtThemes) = found
        } else {
            let (items, fetchWarnings) = await collectItems(area: area)
            if Task.isCancelled { return }
            guard !items.isEmpty else {
                lastError = !fetchWarnings.isEmpty ? fetchWarnings.joined(separator: "\n")
                    : AreaFocus.words(in: area).isEmpty ? "No new projects found. Try again later."
                    : "Little found about \(area) in the free sources. Scans that search the web for your area need Claude."
                live.set(1, .failed(fetchWarnings.isEmpty ? "nothing new was found. Try again later."
                                                         : "couldn't read any sources. Check your internet and try again."))
                live.skip(from: 2, "nothing to work with")
                return
            }
            live.sources = LiveRefresh.counts(items)
            live.set(1, .done(LiveRefresh.sourcesLine(live.sources)))

            begin(.trends)
            guard let found = await findTrends(in: items, warnings: fetchWarnings) else { return }   // cancelled
            trends = found
            builtThemes = ThemeBuilder.assemble(found.drafts, items: found.batch, noise: found.noise)
            live.painClusters = builtThemes.filter(\.isPainCluster).map(\.title)
            live.trends = builtThemes.filter { !$0.isPainCluster && !$0.isCatchAll }.map(\.title)
            live.set(2, .done(LiveRefresh.trendsLine(complaints: live.painClusters.count, trends: live.trends.count,
                                                     byKeyword: found.summarizer is KeywordSummarizer)))
        }

        // Never replace a better digest from earlier today (e.g. cloud AI) with a weaker one (e.g. keywords).
        if let kept = existing.max(by: { Self.quality($0.summarizer) < Self.quality($1.summarizer) }),
           !Self.shouldReplace(existing: kept.summarizer, with: trends.summarizer.name) {
            let time = Date.now.formatted(date: .omitted, time: .shortened)
            let reason = trends.warnings.last.map { DigestWarning.parts($0).message } ?? "unknown error"
            let note = "Scan at \(time) didn't work (\(reason)). Kept the earlier \(kept.summarizer) scan."
            kept.warnings.append(note)
            context.saveOrReport("the refresh note")
            lastError = note
            live.set(2, .failed("the AI didn't answer, so the earlier scan was kept"))
            live.skip(from: 3, "the earlier scan was kept")
            return
        }

        // Save the trends (or targets) straight away, so a later failure (or iOS stopping the app) can't lose them.
        existing.forEach(context.delete)
        let digest = saveDigest(builtThemes, day: today, area: area, summarizer: trends.summarizer.name,
                                warnings: trends.warnings, in: context)

        await addIdeas(to: digest, trends: trends, themes: builtThemes, context: context)
        if let message = context.saveOrReport("today's ideas") { lastError = message }
    }

    /// Step 8: the idea step (cloud AI only). Adds a warning to the digest when it can't run or fails;
    /// a failure here keeps the saved digest.
    private func addIdeas(to digest: Digest, trends: TrendResult, themes builtThemes: [ThemeBuilder.Built],
                          context: ModelContext) async {
        guard let llm = trends.summarizer as? LLMSummarizer else {
            if let note = trends.killerNote {
                digest.warnings.append(note)
            } else if !trends.hadCloudAI {
                digest.warnings.append("Killer ideas need a cloud AI (e.g. Claude or ChatGPT): choose one and add its API key in Settings → AI & costs.")
            }
            live.skip(from: 3, trends.hadCloudAI ? (trends.killerNote.map(Self.plainReason) ?? "the AI wasn't available")
                                                 : "ideas need a cloud AI. Set one up in Settings")
            return
        }
        if dependencies.isOverDailyCap() {
            let unreadable = UsageTracker.isUnreadableToday()
            digest.warnings.append(unreadable ? "Killer ideas skipped: " + AppSettings.unreadableSpendingNote
                                   : "Killer ideas skipped: today's AI spending limit (\(Self.capText)) was reached during the trend step.")
            live.skip(from: 3, unreadable ? "paid AI is paused today" : "today's spending limit is reached")
            return
        }
        do {
            let leaderboard = topKillerIdeas(context: context, limit: 10).map(Self.leaderboardLine)
            begin(.ideas)
            // `onCritique` is called from the engine off the main actor; it hops back to finish step 3 with the draft
            // ideas and start step 4 in the checklist.
            let service = self
            let writer = dependencies.stepClient(.writing).map { LLMSummarizer(client: $0) } ?? llm
            let results = try await KillerEngine(llm: writer, judge: dependencies.stepClient(.judging), onCritique: { drafts in
                await MainActor.run {
                    service.live.drafts = LiveRefresh.drafts(drafts)
                    service.live.set(3, .done(LiveRefresh.ideasLine(service.live.drafts)))
                    service.begin(.critique)
                }
            }).run(
                .init(themes: builtThemes, items: trends.batch, aboutMe: AppSettings.aboutMe, leaderboard: leaderboard,
                      interestArea: digest.area, tool: AppSettings.builderTool, appType: AppSettings.appType,
                      painClusters: builtThemes.filter(\.isPainCluster).map {
                          "\($0.title) (buyer: \($0.buyer); today: \($0.workaround); pays: \($0.paySignals); \($0.items.count) items)"
                      }))
            if live.drafts.isEmpty {   // the idea step proposed nothing, so the devil's advocate never ran
                live.set(3, .done(LiveRefresh.ideasLine([])))
                live.skip(from: 4, "no ideas to check")
            } else {
                live.drafts = LiveRefresh.judged(live.drafts, results: results)
                live.set(4, .done(LiveRefresh.verdictLine(live.drafts)))
            }
            let checked = await checkPrices(results, onStart: { service.begin(.priceCheck) })
            if let warning = checked.warning { digest.warnings.append(warning) }
            switch live.state(5) {
            case .waiting: live.set(5, .skipped(results.isEmpty ? "no ideas to check" : "only Claude can search the web"))
            case .running:
                live.set(5, checked.warning == nil ? .done("Checked prices for \(results.count) idea\(results.count == 1 ? "" : "s")")
                                                   : .failed("some prices weren't checked"))
            default: break
            }
            mergeKillerIdeas(checked.results, items: trends.batch, area: digest.area, context: context)
            if results.isEmpty {
                digest.warnings.append("The devil's advocate rejected every idea today.")
            } else if !results.contains(where: { $0.score >= AppSettings.qualityBar }) {
                digest.warnings.append("No idea cleared the quality bar (\(AppSettings.qualityBar.formatted()) / 5) today; the best are shown as near-misses.")
            }
        } catch {
            if !(Self.isCancellation(error) || Task.isCancelled) {
                let failure = DigestWarning.describe(error)
                digest.warnings.append(DigestWarning.make("Killer ideas failed: \(failure.message)", details: failure.details))
                if let step = live.runningStep {
                    live.set(step, .failed(failure.message))
                    live.skip(from: step + 1, "an earlier step didn't work")
                }
            }
        }
    }

    /// Starts a refresh step: the progress `stage` and the checklist's running step move together.
    func begin(_ next: Stage) {
        stage = next
        live.set(next.rawValue, .running)
    }
}
