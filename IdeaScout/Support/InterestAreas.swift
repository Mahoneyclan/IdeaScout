// InterestAreas.swift
// The user's saved interest areas (up to 4; owner, 29 Nov 2026), which one a scan is for, and which ideas belong
// to a scan or an area. The first area is the original "Interest area" setting (its key is kept, so a value typed
// before carries over); areas 2–4 are one line each under a new key, synced between the user's devices like the first.

import Foundation

extension AppSettings {
    /// Most interest areas a user can save (owner, 29 Nov 2026: "4").
    static let maxInterestAreas = 4

    /// Areas 2–4, one per line. A new key, so it's never renamed.
    static let extraInterestAreasKey = "interestAreas.extra"

    /// The saved areas, first area first; empty when none is set (scans then cover any area).
    static var interestAreas: [String] {
        areas(first: interestArea, extra: defaults.string(forKey: extraInterestAreasKey) ?? "")
    }

    /// The saved areas from the stored values: trimmed, blanks and repeats (ignoring case) dropped, at most 4.
    /// - Parameters:
    ///   - first: The first area (the original setting).
    ///   - extra: Areas 2–4, one per line.
    /// - Returns: The areas in order.
    static func areas(first: String, extra: String) -> [String] {
        var seen = Set<String>()
        let all = [first] + extra.split(whereSeparator: \.isNewline).map(String.init)
        let kept = all.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        return Array(kept.prefix(maxInterestAreas))
    }

    /// How "Scan all my areas" names its one combined scan: the areas joined, e.g. "Dog groomers + Cafés".
    static let combinedSeparator = " + "

    /// The combined area for "Scan all my areas" (owner, 29 Nov 2026: one combined scan).
    /// - Parameter areas: The saved areas.
    /// - Returns: The areas joined with " + ".
    static func combinedArea(_ areas: [String]) -> String { areas.joined(separator: combinedSeparator) }

    /// The single areas inside a (possibly combined) area, so each is searched on its own: one search for all the
    /// words together finds almost nothing.
    /// - Parameter area: A scan's area.
    /// - Returns: Its parts, trimmed, blanks dropped; one part for a single area, none for a blank one.
    static func areaParts(_ area: String) -> [String] {
        area.split(separator: "+").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The area pulling down scans: the first saved one, even when box 1 is blank and a later box isn't.
    static var defaultScanArea: String { interestAreas.first ?? "" }

    /// The saved areas with `area` added: in box 1 when nothing is saved yet, otherwise after the last one.
    /// - Parameters:
    ///   - area: The area to save (a typed scan's area).
    ///   - first: The first area as stored.
    ///   - extra: Areas 2–4 as stored, one per line.
    /// - Returns: The new stored values, or `nil` when the area is blank, a combined "Scan all" area, already saved
    ///   (ignoring case) or all 4 are used.
    static func adding(_ area: String, first: String, extra: String) -> (first: String, extra: String)? {
        let name = area.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = areas(first: first, extra: extra)
        guard !name.isEmpty, areaParts(name).count == 1, saved.count < maxInterestAreas,
              !saved.contains(where: { $0.lowercased() == name.lowercased() }) else { return nil }
        if saved.isEmpty { return (name, extra) }
        let lines = extra.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return (first, (lines + [name]).joined(separator: "\n"))
    }

    /// The saved areas with `area` removed (ignoring case). Removing the first area blanks box 1 rather than moving
    /// area 2 up, because scans saved before areas existed count as the first area's.
    /// - Returns: The new stored values.
    static func removing(_ area: String, first: String, extra: String) -> (first: String, extra: String) {
        let key = area.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let same = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }
        let lines = extra.split(whereSeparator: \.isNewline).map(String.init).filter { !same($0) }
        return (same(first) ? "" : first, lines.joined(separator: "\n"))
    }

    /// Whether scans can make ideas: a cloud AI with its key saved. Reads the Keychain, so call it off the drawing path.
    static var canMakeIdeas: Bool { provider.isCloud && makeClient(for: provider) != nil }

    /// The estimated cost of one scan with the current settings: "~$0.45", or "Free". Reads the Keychain.
    static var scanCostText: String {
        if let price = chosenModelPrice() {
            // Every area scan is a quick scan (owner, 2 Dec 2026); only Claude adds the web look-up.
            let writer = usesMixedModels ? stepPrice(.writing) : price
            return approximateCostText(estimatedQuickCost(writer: writer, lookUp: provider == .claude))
        }
        return refreshCostText(items: claudeMaxItems, price: chosenModelPrice(), mixed: usesMixedModels,
                               priceCheck: provider == .claude)
    }

    /// The text a scan's area is compared by: trimmed and lowercased. Scans saved before areas existed have no area;
    /// they count as the first area's.
    /// - Parameters:
    ///   - area: A scan's stored area (may be empty).
    ///   - firstArea: The first saved area.
    /// - Returns: The comparison key.
    static func areaKey(_ area: String, firstArea: String) -> String {
        let text = area.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text.isEmpty ? firstArea : text).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The name shown for a scan's area: "Any area" when it had none.
    /// - Parameters:
    ///   - area: A scan's stored area (may be empty).
    ///   - firstArea: The first saved area.
    /// - Returns: The area's name.
    static func areaName(_ area: String, firstArea: String) -> String {
        let text = area.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = text.isEmpty ? firstArea.trimmingCharacters(in: .whitespacesAndNewlines) : text
        return name.isEmpty ? "Any area" : name
    }
}

extension KillerIdea {
    /// The ideas whose latest scan was for the same interest area as this scan (ideas and scans from before areas
    /// existed count as the first area's). An idea proposed by two areas counts for the later one.
    /// - Parameters:
    ///   - digest: A scan.
    ///   - ideas: The ideas to filter.
    ///   - firstArea: The first saved area.
    /// - Returns: The matching ideas, in their original order.
    static func from(_ digest: Digest, in ideas: [KillerIdea], firstArea: String) -> [KillerIdea] {
        let key = AppSettings.areaKey(digest.area, firstArea: firstArea)
        return inArea(key, ideas, firstArea: firstArea)
    }

    /// The ideas a scan proposed: its area's ideas seen on its day, best first.
    /// - Parameters:
    ///   - digest: A scan.
    ///   - ideas: All ideas.
    ///   - firstArea: The first saved area.
    /// - Returns: The scan's ideas, dismissed ones included.
    static func proposed(by digest: Digest, in ideas: [KillerIdea], firstArea: String) -> [KillerIdea] {
        seen(on: digest.day, in: from(digest, in: ideas, firstArea: firstArea))
    }

    /// Whether this idea first came up on the scan's day (shown as NEW), rather than coming back from an earlier one.
    func isNew(in digest: Digest) -> Bool { Calendar.current.isDate(firstSeen, inSameDayAs: digest.day) }

    /// The ideas for one area filter on the Ideas tab.
    /// - Parameters:
    ///   - key: An area key (`AppSettings.areaKey`), or `nil` for all ideas.
    ///   - ideas: The ideas to filter.
    ///   - firstArea: The first saved area.
    /// - Returns: The matching ideas in their original order; Reimagine ideas only under "All".
    static func inArea(_ key: String?, _ ideas: [KillerIdea], firstArea: String) -> [KillerIdea] {
        guard let key else { return ideas }
        return ideas.filter { $0.undercutApp.isEmpty && AppSettings.areaKey($0.area, firstArea: firstArea) == key }
    }

    /// The area filters to offer: one per area the ideas came from, in order of first appearance.
    /// - Parameters:
    ///   - ideas: The ideas on the list.
    ///   - firstArea: The first saved area.
    /// - Returns: Each area's key and shown name.
    static func areaFilters(_ ideas: [KillerIdea], firstArea: String) -> [(key: String, name: String)] {
        var seen = Set<String>()
        return ideas.filter(\.undercutApp.isEmpty).compactMap { idea in
            let key = AppSettings.areaKey(idea.area, firstArea: firstArea)
            guard seen.insert(key).inserted else { return nil }
            return (key, AppSettings.areaName(idea.area, firstArea: firstArea))
        }
    }
}
