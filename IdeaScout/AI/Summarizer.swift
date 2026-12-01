// Summarizer.swift
// The shared AI layer: what a summariser returns and the Summarizer protocol every AI option implements
// (cloud LLMs, Apple on-device, keyword fallback), with its errors. Prompts are in Prompts.swift, theme
// building and ranking in ThemeBuilder.swift, the fallbacks in KeywordSummarizer.swift.

import Foundation

// MARK: - What a summariser returns

/// A trend or pain cluster as proposed by a summariser, before it is matched to items (see ThemeBuilder).
struct ThemeDraft: Equatable, Sendable {
    /// Short name.
    var title: String
    /// One or two sentences.
    var summary: String
    /// Two or three money-making variants (trends only).
    var opportunities: [String]
    /// 1-based positions in the prompt's item list.
    var itemNumbers: [Int]
    // AI ranking scores, 1–5 (0 = not scored). Momentum is calculated from real numbers instead.
    /// AI-judged novelty (1–5; 0 = not scored).
    var novelty = 0
    /// AI-judged viability (1–5; 0 = not scored).
    var viability = 0
    /// AI-judged opportunity gap (1–5; 0 = not scored).
    var gap = 0
    /// One-sentence reason per score (momentum's is filled in later).
    var reasons = ScoreReasons()
    // Pain clusters (cloud AI only): one problem, one buyer, built from demand items.
    /// True for a pain cluster rather than a trend.
    var isPainCluster = false
    /// Pain clusters: who has the problem.
    var buyer = ""
    /// Pain clusters: what they do today instead.
    var workaround = ""
    /// Pain clusters: signs they pay or would pay, or "none seen".
    var paySignals = ""
}

/// Everything a summariser returns for one refresh.
struct Analysis: Sendable {
    /// Trends and pain clusters.
    var drafts: [ThemeDraft]
    /// English versions of non-English items, by 1-based item number (cloud AI only).
    var translations: [Int: Translation] = [:]
    /// 1-based numbers of items the AI judged to be noise; they're left out of "Other projects".
    var noise: Set<Int> = []
}

/// A saved project, as sent to the AI for "Suggest variants".
struct IdeaBrief: Sendable {
    /// The project's title.
    var title: String
    /// The project's description.
    var detail: String
    /// The user's notes, so suggestions follow their angle.
    var note: String
}

/// One way of turning items into themes. Implemented by LLMSummarizer (any cloud AI), AppleSummarizer
/// and KeywordSummarizer; AppSettings.makeSummarizer picks one. Methods are async and may run off the
/// main thread; they make network or model calls but don't touch the database.
protocol Summarizer: Sendable {
    /// Name stored on the digest (e.g. "Claude", "Apple on-device", "Keywords").
    var name: String { get }
    /// How many items this summariser can handle in one go.
    var maxItems: Int { get }
    /// Groups items into trends.
    /// - Parameter items: Candidates, in prompt order (item numbers are 1-based positions).
    /// - Returns: Drafts whose item numbers point into `items`; not yet validated (see `ThemeBuilder`).
    /// - Throws: Network, provider or model errors.
    func themes(for items: [FetchedItem]) async throws -> [ThemeDraft]
    /// Themes plus, where supported, pain clusters, English translations and noise.
    /// - Parameter items: Candidates, in prompt order.
    /// - Returns: The analysis; summarisers without the extras return drafts only (see the default below).
    /// - Throws: Network, provider or model errors.
    func analyse(_ items: [FetchedItem]) async throws -> Analysis
    /// Suggests 4–6 money-making variants of a saved project.
    /// - Parameter idea: The saved project and the user's notes.
    /// - Returns: The suggestions as plain sentences.
    /// - Throws: `SummarizerError.unavailable` if this summariser can't do it, or provider errors.
    func extensions(for idea: IdeaBrief) async throws -> [String]
}

/// An English title and description for one non-English item.
struct Translation: Equatable, Sendable {
    /// English title.
    var title: String
    /// English description (may be empty).
    var detail: String
}

extension Summarizer {
    /// Summarisers that can't translate or cluster return themes only.
    /// - Parameter items: Candidates, in prompt order.
    /// - Returns: An analysis with drafts only.
    /// - Throws: Whatever `themes(for:)` throws.
    func analyse(_ items: [FetchedItem]) async throws -> Analysis {
        Analysis(drafts: try await themes(for: items))
    }
}

/// Applies AI translations to items before they are stored.
enum Translations {
    /// Replaces non-English titles and descriptions with their translations.
    /// - Parameters:
    ///   - translations: By 1-based item number; out-of-range numbers are ignored.
    ///   - items: The items sent to the AI.
    /// - Returns: The items with translated text where provided.
    static func apply(_ translations: [Int: Translation], to items: [FetchedItem]) -> [FetchedItem] {
        var items = items
        for (number, t) in translations where items.indices.contains(number - 1) && !t.title.isEmpty {
            items[number - 1].title = t.title
            if !t.detail.isEmpty { items[number - 1].detail = t.detail }
        }
        return items
    }
}

/// Errors from any summariser, worded for the user.
enum SummarizerError: LocalizedError {
    /// The chosen option can't do this (e.g. keyword mode asked for suggestions).
    case unavailable
    /// The AI declined (safety refusal).
    case refused
    /// Today's AI spending limit is reached, so the paid call wasn't made.
    case overDailyLimit
    /// The reply couldn't be used: cut off, empty, or not valid JSON. The text says which.
    case badResponse(String)

    /// Plain-English message shown to the user.
    var errorDescription: String? {
        switch self {
        case .unavailable: "Suggestions need a cloud AI with its API key, or Apple Intelligence. See Settings → Advanced → AI & costs."
        case .overDailyLimit: UsageTracker.isUnreadableToday() ? AppSettings.unreadableSpendingNote
            : "Today's AI spending limit is reached. Raise it in Settings → Advanced → AI & costs, or try tomorrow."
        case .refused: "The AI declined to answer this request."
        case .badResponse(let detail): "Unexpected AI response: \(detail)"
        }
    }
}
