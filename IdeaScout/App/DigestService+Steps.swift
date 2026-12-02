// DigestService+Steps.swift
// The refresh steps that DigestService.performRefresh runs (fetch, trends, save) and their helpers; the idea
// step, which updates the checklist, stays in DigestService.swift. Split for size, so these are internal, not private.

import Foundation
import SwiftData

extension DigestService {
    // MARK: - Refresh steps

    /// Step 2–3: fetch every enabled source and choose the items the AI will read.
    /// - Parameter area: The interest area being scanned (may be empty: any area).
    /// - Returns: The chosen items, and one warning per failed source.
    func collectItems(area: String) async -> (items: [FetchedItem], warnings: [String]) {
        // Trends are built from the chosen window (default a week) so a theme reflects several projects over
        // several days; pain points, which are rarer, use their own longer window. Items from the last 24 hours are "new".
        let since = Self.windowStart(days: AppSettings.trendWindowDays)
        let painSince = Self.windowStart(days: AppSettings.painWindowDays)
        let (fetched, warnings) = await fetchAll(since: since, painSince: painSince, topics: AppSettings.topics, area: area)
        let useful = AreaFocus.aboutArea(fetched.filter { $0.source == .fieldNotes || ProductFilter.isProductShaped($0) }, area: area)
        return (Self.selectBySignal(useful, maxItems: AppSettings.claudeMaxItems,
                                    areaWords: AreaFocus.words(in: area)), warnings)
    }

    /// What the trend step produced, carried through to saving and the idea step.
    struct TrendResult {
        /// The summariser that produced the drafts (keywords if the AI failed).
        var summarizer: any Summarizer
        /// Trends and pain clusters.
        var drafts: [ThemeDraft]
        /// 1-based item numbers judged noise (never the user's own pain points).
        var noise: Set<Int>
        /// The items the summariser saw (translated where needed), in prompt order.
        var batch: [FetchedItem]
        /// Warnings so far: failed sources, consent, spending limit, AI failure.
        var warnings: [String]
        /// Why the idea step won't run, if it won't (limit reached, or the AI failed).
        var killerNote: String?
        /// Whether a cloud AI was available before any limit or failure.
        var hadCloudAI: Bool
    }

    /// Steps 4–5: choose the AI (consent, spending limit) and build trends and pain clusters, falling back
    /// to keyword grouping if the AI fails.
    /// - Returns: The result, or `nil` if the refresh was cancelled (nothing should be saved).
    func findTrends(in items: [FetchedItem], warnings fetchWarnings: [String]) async -> TrendResult? {
        var summarizer = dependencies.makeSummarizer()
        if summarizer is LLMSummarizer, let reader = dependencies.stepClient(.reading) { summarizer = LLMSummarizer(client: reader) }
        let hadCloudAI = summarizer is LLMSummarizer
        var warnings = fetchWarnings
        var killerNote: String?
        if dependencies.needsConsent() {
            warnings.append("\(AppSettings.provider.shortName) wasn't used because you haven't agreed to share data with it. Agree in Settings → Advanced → AI & costs.")
        }
        if hadCloudAI && dependencies.isOverDailyCap() {
            if UsageTracker.isUnreadableToday() {
                warnings.append(AppSettings.unreadableSpendingNote + " \(summarizer.name) was skipped.")
                killerNote = "Killer ideas skipped: paid AI is paused today."
            } else {
                warnings.append("Today's AI spending limit (\(Self.capText)) is reached, so \(summarizer.name) was skipped. Change it in Settings → AI & costs.")
                killerNote = "Killer ideas skipped: daily spending limit reached."
            }
            summarizer = dependencies.freeSummarizer()
        }

        // A cloud AI translates non-English items; without one, leave out items that clearly aren't English.
        let candidates = summarizer is LLMSummarizer ? items : items.filter(LanguageFilter.isEnglishOrUnclear)
        var batch = Array(candidates.prefix(summarizer.maxItems))
        do {
            let analysis = try await summarizer.analyse(batch)
            // Never treat the owner's own field notes as noise.
            let noise = analysis.noise.filter { batch.indices.contains($0 - 1) && batch[$0 - 1].source != .fieldNotes }
            batch = Translations.apply(analysis.translations, to: batch)
            return TrendResult(summarizer: summarizer, drafts: analysis.drafts, noise: noise, batch: batch,
                               warnings: warnings, killerNote: killerNote, hadCloudAI: hadCloudAI)
        } catch {
            if Self.isCancellation(error) || Task.isCancelled { return nil }  // don't save a half-finished digest
            let failure = DigestWarning.describe(error)
            if summarizer is LLMSummarizer { killerNote = "Killer ideas skipped because the \(summarizer.name) summary failed." }
            let keywords = KeywordSummarizer(topics: dependencies.topics())
            let english = batch.filter(LanguageFilter.isEnglishOrUnclear)
            let drafts = keywords.group(english)
            let note = DigestWarning.keywordFallbackNote(groups: drafts.count, hasTopics: !keywords.topics.isEmpty,
                                                         leftOut: batch.count - english.count)
            warnings.append(DigestWarning.make("\(summarizer.name) summary failed: \(failure.message) \(note)",
                                               details: failure.details))
            batch = english
            return TrendResult(summarizer: keywords, drafts: drafts, noise: [], batch: batch,
                               warnings: warnings, killerNote: killerNote, hadCloudAI: hadCloudAI)
        }
    }

    /// Step 7: stores the digest with its themes and items.
    /// - Returns: The saved digest.
    func saveDigest(_ builtThemes: [ThemeBuilder.Built], day: Date, area: String, summarizer: String, warnings: [String],
                    in context: ModelContext) -> Digest {
        let digest = Digest(day: day, summarizer: summarizer, warnings: warnings)
        digest.area = area
        context.insert(digest)
        for (order, built) in builtThemes.enumerated() {
            let theme = Theme(title: built.title, summary: built.summary, order: order, opportunities: built.opportunities)
            theme.apply(built.scores, built.reasons)
            theme.isCatchAll = built.isCatchAll
            theme.isPainCluster = built.isPainCluster
            theme.isTarget = built.isTarget
            theme.buyer = built.buyer; theme.workaround = built.workaround; theme.paySignals = built.paySignals
            context.insert(theme)
            theme.digest = digest
            for fetchedItem in built.items {
                let item = Item(fetchedItem)
                context.insert(item)
                item.theme = theme
            }
        }
        if let message = context.saveOrReport("today's digest") { lastError = message }
        return digest
    }

    /// A digest note such as "Killer ideas skipped: daily spending limit reached." as a short reason for the checklist.
    nonisolated static func plainReason(_ note: String) -> String {
        var text = note
        for prefix in ["Killer ideas skipped: ", "Killer ideas skipped because "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        while text.hasSuffix(".") { text.removeLast() }
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    /// The daily spending limit as currency text, for warnings.
    static var capText: String { AppSettings.dailyCap.formatted(.currency(code: "USD")) }

    /// Whether an error means "stopped on purpose" (task cancelled or request cancelled), which isn't reported.
    /// - Parameter error: Any error from a refresh step.
    /// - Returns: `true` for `CancellationError` or a cancelled `URLError`.
    nonisolated static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Cloud AI digests beat Apple's, which beat keyword grouping.
    /// - Parameter summarizer: A digest's summariser name.
    /// - Returns: 1 (keywords), 2 (Apple) or 3 (any cloud AI).
    nonisolated static func quality(_ summarizer: String) -> Int {
        switch summarizer {
        case KeywordSummarizer(topics: []).name: 1
        case AIProvider.apple.shortName: 2
        default: 3
        }
    }

    /// Decides whether a new digest replaces today's existing one.
    /// - Parameters:
    ///   - existing: The existing digest's summariser name.
    ///   - new: The new digest's summariser name.
    /// - Returns: `true` if a digest from `new` is at least as good as the existing one.
    nonisolated static func shouldReplace(existing: String, with new: String) -> Bool {
        quality(new) >= quality(existing)
    }

    /// The start of a look-back window of `days` days before `now`.
    /// - Parameters:
    ///   - days: Window length in days.
    ///   - now: The end of the window; tests pass a fixed date.
    /// - Returns: `now` minus `days` × 24 hours.
    nonisolated static func windowStart(days: Int, now: Date = .now) -> Date {
        now.addingTimeInterval(-Double(days) * 24 * 60 * 60)
    }

    /// Fetches every source from `dependencies.makeFetchers` at the same time. A failing source becomes a warning; the others continue.
    /// - Parameters:
    ///   - since: Start of the trend window.
    ///   - painSince: Start of the (longer) window for Pain points and the complaint sources.
    ///   - topics: The user's topics (used by GitHub).
    ///   - area: The interest area being scanned.
    /// - Returns: De-duplicated items in source order, and one warning per failed source.
    func fetchAll(since: Date, painSince: Date, topics: [String], area: String) async -> ([FetchedItem], [String]) {
        let fetchers = dependencies.makeFetchers(area)

        let results = await withTaskGroup(of: (Int, Result<[FetchedItem], Error>).self) { group in
            for (index, fetcher) in fetchers.enumerated() {
                group.addTask {
                    let start = [.painPoints, .appReviews, .consumerReviews, .areaDiscussion, .wordpressReviews].contains(fetcher.kind) ? painSince : since
                    do { return (index, .success(try await fetcher.fetch(since: start, topics: topics))) }
                    catch { return (index, .failure(error)) }
                }
            }
            var collected: [(Int, Result<[FetchedItem], Error>)] = []
            for await result in group { collected.append(result) }
            return collected.sorted { $0.0 < $1.0 }
        }

        var items: [FetchedItem] = []
        var warnings: [String] = []
        for (index, result) in results {
            switch result {
            case .success(let found): items += found
            case .failure(let error): warnings.append("\(fetchers[index].kind.label): \(error.localizedDescription)")
            }
        }
        return (Self.dedupe(items), warnings)
    }
}
