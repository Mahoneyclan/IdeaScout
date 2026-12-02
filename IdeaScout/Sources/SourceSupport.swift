// SourceSupport.swift
// Shared plumbing for every source: the ItemFetcher protocol, source errors, the HTTP helper, text
// cleaning, the "product-shaped" filter, date parsing and interest-area matching. Individual sources live in the other files
// in this folder.

import Foundation

// MARK: - Shared fetcher plumbing

/// One source of items.
/// Threading: fetchers are `Sendable` values; `DigestService` runs all of them at once in a task group,
/// off the main actor. They make network calls only and never touch the database.
protocol ItemFetcher: Sendable {
    /// Which source this is (used in warnings and to pick the window).
    var kind: SourceKind { get }
    /// Fetches the source's items for the window.
    /// - Parameters:
    ///   - since: Start of the look-back window.
    ///   - topics: The user's topics (only GitHub uses them).
    /// - Returns: Items, in the source's own order.
    /// - Throws: Network, HTTP or decoding errors; sources with several feeds only throw if all of them fail.
    func fetch(since: Date, topics: [String]) async throws -> [FetchedItem]
}

/// Errors from source requests, worded for the user.
enum FetchError: LocalizedError {
    /// The server answered with this non-2xx status code.
    case http(Int)

    /// Plain-English message shown in warnings.
    var errorDescription: String? {
        switch self {
        case .http(let code): "Server returned error \(code)"
        }
    }
}

/// Plain GET requests for sources: a 30-second timeout, an honest "IdeaScout" User-Agent, and an error
/// for any non-2xx status.
enum HTTP {
    /// Sends a request.
    /// - Returns: The body.
    /// - Throws: `FetchError.http` for non-2xx replies, or network errors.
    static func data(for request: URLRequest) async throws -> Data {
        var request = request
        request.timeoutInterval = 30
        request.setValue("IdeaScout", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FetchError.http(http.statusCode)
        }
        return data
    }

    /// GET with optional extra headers.
    /// - Parameters:
    ///   - url: The address to fetch.
    ///   - headers: Extra headers by name, e.g. `Accept`.
    /// - Returns: The body.
    /// - Throws: As `data(for:)`.
    static func get(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        return try await data(for: request)
    }
}

/// Turns HTML or long text from sources into short plain text for prompts and the UI.
enum TextCleaner {
    /// Strips HTML tags, decodes common entities, collapses whitespace and trims to `max` characters (with "…").
    /// - Parameters:
    ///   - html: Source text; `nil` or empty gives "".
    ///   - max: Longest result in characters, including the "…".
    /// - Returns: Plain text for prompts and the UI.
    static func clean(_ html: String?, max: Int = 220) -> String {
        guard var s = html, !s.isEmpty else { return "" }
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, char) in ["&#x27;": "'", "&#39;": "'", "&quot;": "\"", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&#x2F;": "/"] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.count > max ? String(s.prefix(max - 1)) + "…" : s
    }

    /// Up to `max` characters of already-clean text, starting a little before the first matching phrase
    /// (case-insensitive). Falls back to the start of the text when no phrase is found.
    /// - Parameters:
    ///   - text: Already-clean text.
    ///   - phrases: Phrases to centre on; the earliest match wins.
    ///   - max: Longest result in characters, including any "…".
    ///   - lead: Characters of context kept before the match.
    /// - Returns: The text unchanged if it fits, otherwise the excerpt with "…" where text was cut.
    static func snippet(_ text: String, around phrases: [String], max: Int = 220, lead: Int = 60) -> String {
        guard text.count > max else { return text }
        let lower = text.lowercased()
        let match = phrases.compactMap { lower.range(of: $0.lowercased()) }.min { $0.lowerBound < $1.lowerBound }
        guard let match else { return String(text.prefix(max - 1)) + "…" }
        let offset = lower.distance(from: lower.startIndex, to: match.lowerBound)
        let start = Swift.max(0, Swift.min(offset - lead, text.count - (max - 1)))
        let begin = text.index(text.startIndex, offsetBy: start)
        let body = String(text[begin...].prefix(max - (start > 0 ? 2 : 1)))
        return (start > 0 ? "…" : "") + body + (start + body.count < text.count ? "…" : "")
    }
}

// MARK: - Product-shaped filter

/// Drops items that can't become a product people pay for (lists, dotfiles, coursework, personal sites).
enum ProductFilter {
    /// Words that mark non-products (or adult content), matched in title and description.
    static let noise = ["awesome-", "awesome list", "dotfiles", "homework", "tutorial", "course notes", "cheatsheet",
                        "cheat sheet", "interview questions", "leetcode", ".github.io", "my portfolio", "hall of fame",
                        "weekly digest", "uncensored", "nsfw", "hentai", "lewd", "18+", "porn"]

    /// Checks an item's title and description against `noise`.
    /// - Parameter item: The item to check.
    /// - Returns: `false` if the item contains any noise word.
    static func isProductShaped(_ item: FetchedItem) -> Bool {
        let text = "\(item.title) \(item.detail)".lowercased()
        return !noise.contains { text.contains($0) }
    }
}

// MARK: - Shared date parsing

/// Date parsing shared by sources whose dates vary in format.
enum ISODates {
    /// Parses ISO 8601 dates with or without fractional seconds and with any time-zone offset.
    /// - Parameter text: The date text from a feed.
    /// - Returns: The date, or `nil` if neither format matches.
    static func parse(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// A JSON decoder that reads ISO 8601 dates in any of the formats above.
    /// - Returns: A new decoder; an unreadable date makes decoding throw `DecodingError.dataCorrupted`.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = parse(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
            }
            return date
        }
        return decoder
    }
}

// MARK: - Interest area matching

/// Matches items against the interest area's words, on the phone, so items about the area are read first.
enum AreaFocus {
    /// Words too common to say what an item is about.
    static let ignored: Set<String> = ["with", "from", "that", "this", "your", "their", "into", "apps", "tool", "tools",
                                       "software", "small", "business", "businesses", "people", "online"]

    /// The interest area's meaningful words, cut to a rough stem ("quoting" → "quot") so plurals and other forms match.
    /// - Parameter area: The interest area from Settings.
    /// - Returns: Lowercased stems of words with 4 or more letters, without common words; empty for a blank area.
    static func words(in area: String) -> [String] {
        let words = area.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var seen = Set<String>()
        return words.filter { $0.count >= 4 && !ignored.contains($0) }.map(stem).filter { seen.insert($0).inserted }
    }

    /// Keeps only items about the area, so complaints and trends come from the searched area (owner, 1 Dec 2026: they
    /// "need to be for the search area not random gibberish"): the user's own pain points, the area search, and items
    /// that mention the area's words. A blank area, or one with no usable words, keeps everything.
    /// - Parameters:
    ///   - items: Items from every source.
    ///   - area: The area being scanned.
    /// - Returns: The items about the area, in their original order.
    static func aboutArea(_ items: [FetchedItem], area: String) -> [FetchedItem] {
        let words = words(in: area)
        guard !words.isEmpty else { return items }
        return items.filter { [.fieldNotes, .areaDiscussion].contains($0.source) || mentions($0, words) }
    }

    /// Whether an item's title or detail mentions any of the words.
    /// - Parameters:
    ///   - item: A fetched item.
    ///   - words: From `words(in:)`.
    /// - Returns: `false` when `words` is empty.
    static func mentions(_ item: FetchedItem, _ words: [String]) -> Bool {
        guard !words.isEmpty else { return false }
        let text = (item.title + " " + item.detail).lowercased()
        return words.contains { text.contains($0) }
    }

    /// Whether any of the words appear in the text.
    /// - Parameters:
    ///   - text: Any text, e.g. an app's name and genre.
    ///   - words: From `words(in:)`.
    /// - Returns: `false` when `words` is empty.
    static func mentions(_ text: String, _ words: [String]) -> Bool {
        let lower = text.lowercased()
        return words.contains { lower.contains($0) }
    }

    /// Today's slice of a list that's read a few entries a day: entries about the interest area first, each group
    /// rotated by day so the same ones aren't read every day.
    /// - Parameters:
    ///   - pool: Candidates, best first, without duplicates.
    ///   - count: How many to pick.
    ///   - day: Day of the year, which picks today's slice.
    ///   - isAboutArea: Whether an entry mentions the interest area.
    /// - Returns: Up to `count` entries: matching ones first, the rest filled from the others.
    static func todaysPick<T>(_ pool: [T], count: Int, day: Int, isAboutArea: (T) -> Bool) -> [T] {
        func rotated(_ list: [T], _ n: Int) -> [T] {
            guard list.count > n else { return list }
            let start = (day * n) % list.count
            return (0..<n).map { list[(start + $0) % list.count] }
        }
        let preferred = rotated(pool.filter(isAboutArea), count)
        return preferred + rotated(pool.filter { !isAboutArea($0) }, count - preferred.count)
    }

    /// Drops one common ending: "ing", "ers" or "es" from words of 6 or more letters, a plural "s" from 5 or more.
    private static func stem(_ word: String) -> String {
        if word.count >= 6, let ending = ["ing", "ers", "es"].first(where: word.hasSuffix) { return String(word.dropLast(ending.count)) }
        if word.count >= 5, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
        return word
    }
}
