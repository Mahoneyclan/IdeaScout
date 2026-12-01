// DigestService+Selection.swift
// Which sources are fetched, and how their items are de-duplicated and chosen for the AI (the 40/40/20
// signal shares). Pure functions, so they're unit tested directly.

import Foundation

extension DigestService {
    /// The enabled sources, in priority order. The user's pain points and other demand sources come first, then
    /// vibe-code and games, so an item they share with Show HN keeps the more specific label.
    /// - Parameter area: The interest area being scanned (may be empty: any area).
    /// - Returns: One fetcher per source switched on in Settings.
    static func enabledFetchers(area: String) -> [any ItemFetcher] {
        var fetchers: [any ItemFetcher] = []
        if AppSettings.isEnabled(.fieldNotes) { fetchers.append(FieldNotesFetcher(notes: AppSettings.fieldNotes)) }
        let area = area.trimmingCharacters(in: .whitespacesAndNewlines)
        if !area.isEmpty && AppSettings.isEnabled(.areaDiscussion) { fetchers.append(AreaDiscussionFetcher(area: area)) }
        // The interest area's words only reorder which apps and plugins are read; they're never sent to Apple or WordPress.org.
        let words = AreaFocus.words(in: area)
        if AppSettings.isEnabled(.appReviews) { fetchers.append(AppReviewsFetcher(areaWords: words)) }
        if AppSettings.isEnabled(.consumerReviews) { fetchers.append(AppReviewsFetcher(kind: .consumerReviews, areaWords: words)) }
        if AppSettings.isEnabled(.wordpressReviews) { fetchers.append(WordPressReviewsFetcher(areaWords: words)) }
        if AppSettings.isEnabled(.ausTender) { fetchers.append(AusTenderFetcher()) }
        if AppSettings.isEnabled(.atlassian) { fetchers.append(AtlassianFetcher()) }
        if AppSettings.isEnabled(.vibeCode) { fetchers.append(VibeCodeFetcher()) }
        if AppSettings.isEnabled(.games) { fetchers.append(GamesFetcher()) }
        if AppSettings.isEnabled(.painPoints) { fetchers.append(PainPointsFetcher()) }
        if AppSettings.isEnabled(.appStore) { fetchers.append(AppStoreFetcher()) }
        if AppSettings.isEnabled(.research) { fetchers.append(ResearchFetcher()) }
        if AppSettings.isEnabled(.lobsters) { fetchers.append(LobstersFetcher()) }
        if AppSettings.isEnabled(.hackerNews) { fetchers.append(HackerNewsFetcher()) }
        if AppSettings.isEnabled(.github) { fetchers.append(GitHubFetcher()) }
        if AppSettings.isEnabled(.huggingFace) { fetchers.append(HuggingFaceFetcher()) }
        if AppSettings.isEnabled(.devTo) { fetchers.append(DevToFetcher()) }
        return fetchers
    }

    /// Removes duplicates by id and by link, keeping the first occurrence.
    /// - Parameter items: Items in priority order (see `enabledFetchers`).
    /// - Returns: The items with later duplicates removed; links are compared case-insensitively.
    nonisolated static func dedupe(_ items: [FetchedItem]) -> [FetchedItem] {
        var seenKeys = Set<String>(), seenURLs = Set<String>()
        return items.filter { seenKeys.insert($0.key).inserted && seenURLs.insert($0.url.absoluteString.lowercased()).inserted }
    }

    /// Fills the AI's quota by signal: the user's pain points first, then 40% demand, 40% supply and 20% timing,
    /// each shared fairly between its sources. Unused share rolls over. The result interleaves the
    /// signals so a summariser that reads only the first few items still sees each kind. Within each source,
    /// items that mention the interest area's words come first (owner's decision, 13 Nov 2026).
    /// - Parameters:
    ///   - items: Candidates from every source.
    ///   - maxItems: The AI's item limit.
    ///   - areaWords: The interest area's words (`AreaFocus.words`); empty means no preference.
    /// - Returns: At most `maxItems` items (plus all of the user's pain points).
    nonisolated static func selectBySignal(_ items: [FetchedItem], maxItems: Int, areaWords: [String] = []) -> [FetchedItem] {
        let notes = items.filter { $0.source == .fieldNotes }
        let rest = items.filter { $0.source != .fieldNotes }
        let budget = max(maxItems - notes.count, 0)
        // Each signal's items in fair per-source order (best of each source first).
        let ordered = Dictionary(uniqueKeysWithValues: Signal.allCases.map { signal in
            (signal, select(rest.filter { $0.source.signal == signal }, perSource: budget, areaWords: areaWords))
        })
        // Safe to unwrap below: `ordered` and `taken` get an entry for every `Signal` case before they're read.
        var taken: [Signal: Int] = [:]
        for signal in Signal.allCases {
            taken[signal] = min(ordered[signal]!.count, Int((Double(budget) * signal.share).rounded()))
        }
        var spare = budget - taken.values.reduce(0, +)
        for signal in Signal.allCases where spare > 0 {
            let extra = min(spare, ordered[signal]!.count - taken[signal]!)
            taken[signal]! += extra
            spare -= extra
        }
        let lists = Signal.allCases.map { Array(ordered[$0]!.prefix(taken[$0]!)) }
        var result = notes
        for i in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where i < list.count { result.append(list[i]) }
        }
        return result
    }

    /// Takes the best items from each source so no single source dominates: those mentioning the interest area
    /// first, then the highest-scoring.
    /// - Parameters:
    ///   - items: Candidates.
    ///   - perSource: Most items to take from any one source.
    ///   - areaWords: The interest area's words; empty means score order only.
    /// - Returns: The best of each source, interleaved (1st of each source, then 2nd of each, …).
    nonisolated static func select(_ items: [FetchedItem], perSource: Int, areaWords: [String] = []) -> [FetchedItem] {
        let bySource = Dictionary(grouping: items, by: \.source)
        let tops = SourceKind.allCases.map { kind in
            (bySource[kind] ?? []).sorted { a, b in
                let (am, bm) = (AreaFocus.mentions(a, areaWords), AreaFocus.mentions(b, areaWords))
                return am != bm ? am : a.score > b.score
            }.prefix(perSource)
        }
        // Interleave so that if a summariser can only take N items, each source is represented.
        var result: [FetchedItem] = []
        for i in 0..<perSource {
            for top in tops where i < top.count { result.append(top[top.startIndex + i]) }
        }
        return result
    }
}
