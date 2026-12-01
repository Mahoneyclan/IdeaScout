// MarketplaceFetchers.swift
// Two business sources: Atlassian Marketplace add-ons (counted as supply) and Australian government IT
// contracts (AusTender, CC BY 4.0: credited in About; counted as demand). Split from DemandFetchers.swift for size.

import Foundation

// MARK: - Atlassian Marketplace (add-ons enterprise teams are adopting)

/// Trending (12) and new (15) Jira and Confluence cloud apps: gaps enterprise teams pay to fill.
struct AtlassianFetcher: ItemFetcher {
    /// Which source this is.
    let kind = SourceKind.atlassian

    /// Reads both lists; throws only if both fail.
    /// - Parameters:
    ///   - since: Start of the window, used as every item's date.
    ///   - topics: The user's topics (not used by this source).
    /// - Returns: Up to 12 trending and 15 new apps.
    /// - Throws: The first error, only if both lists failed.
    func fetch(since: Date, topics: [String]) async throws -> [FetchedItem] {
        var results: [FetchedItem] = []
        var firstError: Error?
        for (filter, limit) in [("trending", 12), ("new", 15)] {
            // Safe to unwrap: filter and limit come from the fixed list above.
            let url = URL(string: "https://marketplace.atlassian.com/rest/2/addons?filter=\(filter)&limit=\(limit)&hosting=cloud")!
            do { results += try Self.parse(try await HTTP.get(url), label: filter, postedAt: since) }
            catch { firstError = firstError ?? error }
        }
        if results.isEmpty, let firstError { throw firstError }
        return results
    }

    private struct Response: Decodable {
        /// The list wrapper.
        struct Embedded: Decodable { let addons: [Addon] }
        /// One Marketplace app.
        struct Addon: Decodable {
            struct Links: Decodable { struct Href: Decodable { let href: String }; let alternate: Href? }
            struct Inner: Decodable {
                struct Category: Decodable { let name: String }
                struct Distribution: Decodable { let totalInstalls: Int? }
                let categories: [Category]?
                let distribution: Distribution?
            }
            let id: String
            let name: String
            let tagLine: String?
            let summary: String?
            let _links: Links?
            let _embedded: Inner?
        }
        let _embedded: Embedded
    }

    /// Turns add-ons into items; installs become the score.
    /// - Parameters:
    ///   - data: The Marketplace reply.
    ///   - label: "trending" or "new", included in the detail.
    ///   - postedAt: Date given to every item (listings have no useful date, so the window start is used).
    /// - Returns: One item per add-on.
    /// - Throws: `DecodingError` if the reply's shape has changed.
    static func parse(_ data: Data, label: String, postedAt: Date) throws -> [FetchedItem] {
        try JSONDecoder().decode(Response.self, from: data)._embedded.addons.map { addon in
            let installs = addon._embedded?.distribution?.totalInstalls ?? 0
            let categories = (addon._embedded?.categories ?? []).prefix(2).map(\.name).joined(separator: ", ")
            var detail = TextCleaner.clean(addon.tagLine ?? addon.summary, max: 160)
            detail += " (\(label) Jira/Confluence app, \(installs) installs" + (categories.isEmpty ? ")" : "; \(categories))")
            let path = addon._links?.alternate?.href ?? "/apps/\(addon.id)"
            return FetchedItem(key: "atl-\(addon.id)", source: .atlassian, title: addon.name, detail: detail,
                               // Safe to unwrap: the fallback is a constant, valid URL.
                               url: URL(string: "https://marketplace.atlassian.com" + path) ?? URL(string: "https://marketplace.atlassian.com")!,
                               score: installs, postedAt: postedAt)
        }
    }
}

// MARK: - AusTender (Australian government IT contracts: who is paying for what)

/// Australian Government IT contracts published in the window, largest first: who is paying for what.
struct AusTenderFetcher: ItemFetcher {
    /// Which source this is.
    let kind = SourceKind.ausTender
    /// Each page holds 100 contracts of all kinds; 5 pages is enough to find the window's main IT contracts.
    static let maxPages = 5
    /// Largest IT contracts kept.
    static let maxItems = 15
    /// UNSPSC codes: 43 = IT equipment and software, 8111 = computer services.
    static let itPrefixes = ["43", "8111"]

    /// Follows the API's "next" links up to `maxPages` pages.
    /// - Parameters:
    ///   - since: Start of the look-back window.
    ///   - topics: The user's topics (not used by this source).
    /// - Returns: Up to `maxItems` IT contracts, largest first.
    /// - Throws: Network, HTTP or decoding errors; any failed page fails the source.
    func fetch(since: Date, topics: [String]) async throws -> [FetchedItem] {
        let f = ISO8601DateFormatter()
        var next: URL? = URL(string: "https://api.tenders.gov.au/ocds/findByDates/contractPublished/\(f.string(from: since))/\(f.string(from: .now))")
        var results: [FetchedItem] = []
        var pages = 0
        while let url = next, pages < Self.maxPages {
            let page = try Self.parse(try await HTTP.get(url))
            results += page.items
            next = page.next
            pages += 1
        }
        return Array(results.sorted { $0.score > $1.score }.prefix(Self.maxItems))
    }

    private struct Response: Decodable {
        /// Paging links.
        struct Links: Decodable { let next: String? }
        /// One OCDS release (a published contract notice).
        struct Release: Decodable {
            struct Party: Decodable { let name: String?; let roles: [String]? }
            struct Contract: Decodable {
                struct Item: Decodable { struct Class: Decodable { let id: String? }; let classification: Class? }
                struct Value: Decodable { let amount: String? }
                let id: String
                let description: String?
                let dateSigned: String?
                let items: [Item]?
                let value: Value?
            }
            let parties: [Party]?
            let contracts: [Contract]?
        }
        let releases: [Release]?
        let links: Links?
    }

    /// IT contracts only. Score is the value in thousands of dollars.
    /// - Parameter data: One page of the OCDS reply.
    /// - Returns: The page's IT contracts (dated now if the signing date is missing) and the next page's address.
    /// - Throws: `DecodingError` if the reply's shape has changed.
    static func parse(_ data: Data) throws -> (items: [FetchedItem], next: URL?) {
        let response = try JSONDecoder().decode(Response.self, from: data)
        var items: [FetchedItem] = []
        for release in response.releases ?? [] {
            let agency = release.parties?.first { $0.roles?.contains("procuringEntity") == true }?.name ?? "A government agency"
            let supplier = release.parties?.first { $0.roles?.contains("supplier") == true }?.name
            for contract in release.contracts ?? [] {
                let codes = (contract.items ?? []).compactMap { $0.classification?.id }
                guard codes.contains(where: { code in itPrefixes.contains { code.hasPrefix($0) } }),
                      let description = contract.description, !description.isEmpty else { continue }
                let amount = Double(contract.value?.amount ?? "") ?? 0
                var detail = "\(agency) paid AUD \(Int(amount).formatted())"
                if let supplier { detail += " to \(supplier)" }
                // Robustness: the contract ID comes from the API, so it's encoded as a query value, never force-built.
                var link = URLComponents(string: "https://www.tenders.gov.au/Search/CnAdvancedSearch")
                link?.queryItems = [URLQueryItem(name: "keyword", value: contract.id)]
                guard let url = link?.url else { continue }
                items.append(FetchedItem(key: "aus-\(contract.id)", source: .ausTender, title: TextCleaner.clean(description, max: 160),
                                         detail: detail, url: url, score: Int(amount / 1000),
                                         postedAt: contract.dateSigned.flatMap(ISODates.parse) ?? .now))
            }
        }
        return (items, response.links?.next.flatMap(URL.init(string:)))
    }
}
