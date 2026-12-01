// DemandFetchers.swift
// The demand sources: evidence of what businesses and consumers need or pay for. "My pain points" (typed by
// the user) and 1–2 star App Store reviews of mid-ranked top-grossing business and consumer apps. Atlassian
// Marketplace and AusTender are in MarketplaceFetchers.swift.

import Foundation

// MARK: - My pain points (source kind `fieldNotes`: the user's own problems, typed in Settings)

/// "My pain points" from Settings, one item per line. Makes no network calls.
struct FieldNotesFetcher: ItemFetcher {
    /// Which source this is.
    let kind = SourceKind.fieldNotes
    /// The text from Settings.
    let notes: String

    /// Turns the saved text into items (no network).
    /// - Parameters:
    ///   - since: Start of the look-back window, used as every item's date.
    ///   - topics: The user's topics (not used by this source).
    /// - Returns: One item per non-empty line.
    /// - Throws: Never; the signature comes from `ItemFetcher`.
    func fetch(since: Date, topics: [String]) async throws -> [FetchedItem] {
        Self.items(from: notes, postedAt: since)
    }

    /// One item per non-empty line. The key comes from the text, so an edited note counts as a new one.
    /// - Parameters:
    ///   - notes: The text from Settings.
    ///   - postedAt: Date given to every item.
    /// - Returns: The items, linked to `ideascout://field-note/<line>` (an internal marker, never opened).
    static func items(from notes: String, postedAt: Date) -> [FetchedItem] {
        notes.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { index, line in
                let key = KillerIdea.key(for: line).prefix(60)
                return FetchedItem(key: "note-\(key)", source: .fieldNotes, title: line,
                                   // Safe to unwrap: the line number is an Int, so the address is always valid.
                                   detail: "From my own work", url: URL(string: "ideascout://field-note/\(index + 1)")!,
                                   score: 0, postedAt: postedAt)
            }
    }
}

// MARK: - App Store complaints (1-2 star reviews of mid-ranked top-grossing apps)

/// Recent 1–2 star reviews of apps ranked 26–100 in the Australian and US top-grossing charts: what paying customers
/// are unhappy about, from apps small enough for a solo builder to compete with. Two sources use it: "App Store
/// complaints" (business apps) and "Consumer app complaints". Uses Apple's public RSS feeds (one chart per country
/// and genre, plus `appsPerDay` review requests a day); never Apple's Search API or App Store pages.
struct AppReviewsFetcher: ItemFetcher {
    /// Which source this is: `.appReviews` or `.consumerReviews`.
    var kind = SourceKind.appReviews
    /// App Store countries checked: the owner's market and the largest one.
    static let countries = ["au", "us"]
    /// Business genre IDs and names (`.appReviews`).
    static let businessGenres = ["6000": "Business", "6015": "Finance", "6007": "Productivity"]
    /// Consumer genre IDs and names (`.consumerReviews`), checked against Apple's live charts on 10 Nov 2026.
    /// Lifestyle (mostly dating) and Utilities (mostly VPNs and cleaners) are left out.
    static let consumerGenres = ["6013": "Health & Fitness", "6017": "Education", "6023": "Food & Drink", "6003": "Travel"]
    /// The genres for this source.
    var genres: [String: String] { kind == .consumerReviews ? Self.consumerGenres : Self.businessGenres }
    /// The interest area's words (`AreaFocus.words`): apps whose name or genre mentions them are read first.
    var areaWords: [String] = []
    /// Apps whose reviews are read each day.
    static let appsPerDay = 16
    /// Chart positions read (owner's decision, 17 Nov 2026): below the giants, whose complaints are too general.
    static let ranks = 26...100
    /// Most low-star reviews kept per app, so one unpopular app can't dominate.
    static let reviewsPerApp = 5
    /// Low-star reviews of these apps are rare, so look back further than other sources.
    static let windowDays = 60.0

    /// One app from a top-grossing chart.
    struct App: Equatable, Sendable {
        /// Numeric App Store ID (non-numeric IDs are dropped by `parseChart`).
        var id: String
        /// App name, used as the start of each review's title.
        var name: String
        /// Store country code, e.g. "au".
        var country: String
        /// Genre name, e.g. "Finance".
        var genre: String
        /// Position in the chart, from 1.
        var rank: Int
    }

    /// Reads the charts, picks today's apps, then reads their recent reviews. Throws only if every chart failed.
    /// - Parameters:
    ///   - since: Start of the window; reviews look back at least `windowDays`.
    ///   - topics: The user's topics (not used by this source).
    /// - Returns: Up to `reviewsPerApp` 1–2 star reviews for each of today's apps.
    /// - Throws: The first error, only if every chart failed and no reviews were found.
    func fetch(since: Date, topics: [String]) async throws -> [FetchedItem] {
        var apps: [App] = []
        var firstError: Error?
        for country in Self.countries {
            for (genreID, genre) in genres.sorted(by: { $0.key < $1.key }) {
                // Safe to unwrap: country and genre come from the fixed lists above, not from outside data.
                let url = URL(string: "https://itunes.apple.com/\(country)/rss/topgrossingapplications/limit=\(Self.ranks.upperBound)/genre=\(genreID)/json")!
                do { apps += try Self.parseChart(try await HTTP.get(url), country: country, genre: genre) }
                catch { firstError = firstError ?? error }
            }
        }
        let day = Calendar.current.ordinality(of: .day, in: .year, for: .now) ?? 0
        var results: [FetchedItem] = []
        let reviewsSince = min(since, Date.now.addingTimeInterval(-Self.windowDays * 86_400))
        for app in Self.todaysApps(apps, day: day, areaWords: areaWords) {
            // Robustness: the app ID comes from Apple's chart; skip it if it can't form a valid link.
            guard let url = URL(string: "https://itunes.apple.com/\(app.country)/rss/customerreviews/page=1/id=\(app.id)/sortby=mostrecent/json")
            else { continue }
            do { results += try Self.parseReviews(try await HTTP.get(url), app: app, since: reviewsSince, source: kind) }
            catch { firstError = firstError ?? error }
        }
        if results.isEmpty, apps.isEmpty, let firstError { throw firstError }
        return results
    }

    private struct Chart: Decodable {
        /// The feed wrapper.
        struct Feed: Decodable { let entry: [Entry]? }
        /// One entry in the feed.
        struct Entry: Decodable {
            struct Label: Decodable { let label: String }
            struct ID: Decodable {
                struct Attributes: Decodable { let id: String; enum CodingKeys: String, CodingKey { case id = "im:id" } }
                let attributes: Attributes
            }
            let name: Label
            let id: ID
            enum CodingKeys: String, CodingKey { case name = "im:name", id }
        }
        let feed: Feed
    }

    /// Reads one top-grossing chart.
    /// - Parameters:
    ///   - data: The chart feed.
    ///   - country: Store country code, kept on each app.
    ///   - genre: Genre name, kept on each app.
    /// - Returns: The chart's apps with their rank (1-based).
    /// - Throws: `DecodingError` if the reply's shape has changed.
    static func parseChart(_ data: Data, country: String, genre: String) throws -> [App] {
        // Robustness: App Store IDs are numeric; anything else is skipped rather than used to build links.
        (try JSONDecoder().decode(Chart.self, from: data).feed.entry ?? []).enumerated()
            .filter { _, entry in !entry.id.attributes.id.isEmpty && entry.id.attributes.id.allSatisfy(\.isNumber) }
            .map { index, entry in
            App(id: entry.id.attributes.id, name: entry.name.label, country: country, genre: genre, rank: index + 1)
        }
    }

    /// Keeps apps ranked 26–100, removes duplicates across charts, then rotates through them a few apps a day, apps
    /// whose name or genre mentions the interest area first. A short chart with nothing past 25 falls back to
    /// skipping only the top 5 (giants like LinkedIn).
    /// - Parameters:
    ///   - apps: Every chart's apps, in chart order.
    ///   - day: Day of the year, which picks today's slice.
    ///   - areaWords: The interest area's words; empty means no preference.
    /// - Returns: Up to `appsPerDay` apps.
    static func todaysApps(_ apps: [App], day: Int, areaWords: [String] = []) -> [App] {
        var seen = Set<String>()
        let unique = apps.filter { seen.insert($0.id).inserted }
        let midRanked = unique.filter { ranks.contains($0.rank) }
        let pool = midRanked.isEmpty ? unique.filter { $0.rank > 5 } : midRanked
        return AreaFocus.todaysPick(pool, count: appsPerDay, day: day) { AreaFocus.mentions("\($0.name) \($0.genre)", areaWords) }
    }

    private struct Reviews: Decodable {
        /// The feed wrapper.
        struct Feed: Decodable { let entry: [Entry]? }
        /// One entry in the feed.
        struct Entry: Decodable {
            struct Label: Decodable { let label: String }
            let id: Label
            let title: Label
            let content: Label?
            let rating: Label?
            let updated: Label
            enum CodingKeys: String, CodingKey { case id, title, content, rating = "im:rating", updated }
        }
        let feed: Feed
    }

    /// Keeps reviews of 1–2 stars posted since `since` (at most `reviewsPerApp`). Score is 2 for one star,
    /// 1 for two, so the angriest come first.
    /// - Parameters:
    ///   - data: The app's review feed.
    ///   - app: The app the reviews belong to.
    ///   - since: Oldest review date kept.
    ///   - source: The source the items belong to.
    ///   - context: Replaces the chart position in each item's detail ("App Store, AU"); `nil` shows the chart.
    /// - Returns: Up to `reviewsPerApp` items, in the feed's newest-first order.
    /// - Throws: `DecodingError` if the reply's shape has changed.
    static func parseReviews(_ data: Data, app: App, since: Date, source: SourceKind = .appReviews,
                             context: String? = nil) throws -> [FetchedItem] {
        let entries = try JSONDecoder().decode(Reviews.self, from: data).feed.entry ?? []
        guard let url = URL(string: "https://apps.apple.com/\(app.country)/app/id\(app.id)") else { return [] }
        return entries.compactMap { entry -> FetchedItem? in
            guard let stars = entry.rating.flatMap({ Int($0.label) }), stars <= 2,
                  let date = ISODates.parse(entry.updated.label), date >= since else { return nil }
            let text = TextCleaner.clean(entry.content?.label, max: 300)
            return FetchedItem(key: "rev-\(entry.id.label)", source: source,
                               title: "\(app.name): \(TextCleaner.clean(entry.title.label, max: 100))",
                               detail: "★\(stars) review (\(context ?? "#\(app.rank) top-grossing \(app.genre), \(app.country.uppercased())")): \(text)",
                               url: url, score: 3 - stars, postedAt: date)
        }
        .prefix(reviewsPerApp)
        .map { $0 }
    }
}
