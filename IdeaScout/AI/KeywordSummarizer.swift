// KeywordSummarizer.swift
// The fallbacks when no AI is available or the AI fails: grouping by the user's topics, and the
// English-language filter used when no AI can translate. Split from Summarizer.swift for size.

import Foundation
import NaturalLanguage

// MARK: - Fallbacks

/// Fallback when no AI is available, or when the AI fails: groups items by matching topic keyword.
/// No scores, clusters or suggestions.
struct KeywordSummarizer: Summarizer {
    /// Stored on digests built this way; DigestService ranks them lowest.
    let name = "Keywords"
    /// Enough for a quick keyword pass; there's no context limit.
    let maxItems = 60
    /// The user's topics, in order: each item goes to the first topic it mentions.
    let topics: [String]

    /// Groups items under the first topic each one mentions; items mentioning none are left for "Other projects".
    /// - Parameter items: The items, in prompt order.
    /// - Returns: One draft per topic that matched at least one item, unscored.
    /// - Throws: Never; the signature comes from `Summarizer`.
    func themes(for items: [FetchedItem]) async throws -> [ThemeDraft] { group(items) }

    /// The same grouping without the `Summarizer` signature, for callers that need it not to fail.
    /// - Parameter items: The items, in prompt order.
    /// - Returns: One draft per topic that matched at least one item, unscored.
    func group(_ items: [FetchedItem]) -> [ThemeDraft] {
        var drafts: [ThemeDraft] = []
        var used = Set<Int>()
        for topic in topics {
            let matches = items.indices.filter { i in
                !used.contains(i) && "\(items[i].title) \(items[i].detail)".localizedCaseInsensitiveContains(topic)
            }
            guard !matches.isEmpty else { continue }
            used.formUnion(matches)
            drafts.append(ThemeDraft(title: topic.capitalized, summary: "\(matches.count) projects mention “\(topic)”.",
                                     opportunities: [], itemNumbers: matches.map { $0 + 1 }))
        }
        return drafts
    }

    /// Keyword mode can't suggest variants.
    /// - Parameter idea: Ignored.
    /// - Returns: Never returns.
    /// - Throws: Always `SummarizerError.unavailable`.
    func extensions(for idea: IdeaBrief) async throws -> [String] {
        throw SummarizerError.unavailable
    }
}

/// Used when no AI can translate: drops items that are clearly not in English.
/// Short or ambiguous text (e.g. a product name) is kept.
enum LanguageFilter {
    /// Checks an item's title and description together.
    /// - Parameter item: The item to check.
    /// - Returns: `false` only when the text is confidently (80%+) another language.
    static func isEnglishOrUnclear(_ item: FetchedItem) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString("\(item.title) \(item.detail)")
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first else { return true }
        return language == .english || confidence < 0.8
    }
}
