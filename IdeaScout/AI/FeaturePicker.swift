// FeaturePicker.swift
// "Pick features" (owner, 4 Dec 2026: "rebuild around Start Building; Pick Features; Fix Weak Spots. Pick Feature needs
// a way for the user to add a feature"): the idea's features, each kept or cut by the user, features the user adds,
// and optional AI suggestions the user adds or skips one by one. The user is the judge; there is no AI critic. The
// picked features feed "Plan the build". Replaces "Shape this idea". Holds the rules, the prompt, the schema and the
// parser; the paid call is in DigestService+Features.swift.

import Foundation

enum FeaturePicker {
    /// The features as picked. Stored as JSON on the idea (`KillerIdea.shapeJSON`), so these names are permanent.
    struct Picks: Codable, Equatable, Sendable {
        /// Features to build, in order.
        var features: [String]
        /// Features cut on purpose.
        var leftOut: [String]
        /// The AI's suggestions still waiting for the user's Add or Skip.
        var suggestions: [Suggestion] = []
    }

    /// One AI suggestion: add a new feature, or cut a listed one.
    struct Suggestion: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case add, cut }
        var kind: Kind
        /// The feature (for `cut`: a listed feature's exact text).
        var text: String
        /// Why, in one sentence.
        var why: String
    }

    static let maxFeatures = 12
    static let maxSuggestions = 5
    static let maxLength = 120

    /// The picks a new idea starts with: a quick idea's features, or an older idea's keep and leave-out lists.
    static func start(_ idea: KillerIdea) -> Picks {
        let features = idea.quick?.features ?? idea.keepFeatures
        return Picks(features: list(features), leftOut: list(idea.quick == nil ? idea.leaveOutFeatures : []))
    }

    // MARK: - The user's changes (free: no AI)

    /// Adds the user's own feature at the end. Empty text, a repeat (in either list) or a full list changes nothing;
    /// a feature cut earlier moves back.
    static func add(_ text: String, to picks: Picks) -> Picks {
        let feature = clean(text)
        guard !feature.isEmpty, !contains(picks.features, feature), picks.features.count < maxFeatures else { return picks }
        var result = picks
        result.leftOut.removeAll { same($0, feature) }
        result.features.append(feature)
        return result
    }

    /// Cuts a feature (it moves to "Left out"), or keeps a cut one again (it moves back to the end).
    static func toggle(_ text: String, in picks: Picks) -> Picks {
        var result = picks
        if let index = result.features.firstIndex(where: { same($0, text) }) {
            result.leftOut.append(result.features.remove(at: index))
        } else if let index = result.leftOut.firstIndex(where: { same($0, text) }), result.features.count < maxFeatures {
            result.features.append(result.leftOut.remove(at: index))
        }
        return result
    }

    /// Does what a suggestion says and removes it from the waiting list.
    static func accept(_ suggestion: Suggestion, in picks: Picks) -> Picks {
        var result = skip(suggestion, in: picks)
        switch suggestion.kind {
        case .add: result = add(suggestion.text, to: result)
        case .cut: if contains(result.features, suggestion.text) { result = toggle(suggestion.text, in: result) }
        }
        return result
    }

    /// Removes a suggestion from the waiting list without doing it.
    static func skip(_ suggestion: Suggestion, in picks: Picks) -> Picks {
        var result = picks
        result.suggestions.removeAll { $0 == suggestion }
        return result
    }

    // MARK: - AI suggestions (one paid call)

    static let instructions = """
    You help one person decide what goes into the first version of an app they will build alone with an AI coding \
    tool. You get the idea, the features they plan to build and the features they left out. Suggest 3 to 5 changes \
    that would make the first version more useful or simpler: a missing feature people doing this job would expect, \
    or a listed feature to cut because it adds work without being needed at the start. Return:
    - suggestions: each with kind ("add" or "cut"), text (for "add", the new feature in a few words; for "cut", the \
    exact text of a planned feature) and why (one plain sentence).
    Don't suggest a feature they left out, accounts, teams or integrations unless the job needs them. Use plain \
    Australian English.
    """ + Prompts.untrustedData

    /// The request: the idea and both lists.
    static func prompt(_ picks: Picks, title: String, pitch: String, who: String) -> String {
        var lines = ["Idea: \(clean(title))", "Pitch: \(StarterKit.clean(pitch, 300))", "For: \(StarterKit.clean(who, 200))",
                     "Planned features:"] + picks.features.map { "- \($0)" }
        if !picks.leftOut.isEmpty { lines += ["Left out:"] + picks.leftOut.map { "- \($0)" } }
        return lines.joined(separator: "\n")
    }

    static var schema: [String: Any] { [
        "type": "object",
        "properties": ["suggestions": ["type": "array", "items": [
            "type": "object",
            "properties": ["kind": ["type": "string", "enum": ["add", "cut"]], "text": ["type": "string"],
                           "why": ["type": "string"]],
            "required": ["kind", "text", "why"], "additionalProperties": false,
        ] as [String: Any]]],
        "required": ["suggestions"], "additionalProperties": false,
    ] }

    /// The AI's suggestions, cleaned (AI output is untrusted). Dropped: unknown kinds, empty text, an "add" already
    /// planned or left out, a "cut" of a feature that isn't planned, repeats, and anything past `maxSuggestions`.
    /// - Throws: When the reply can't be read, or nothing usable is left.
    static func parse(_ data: Data, for picks: Picks) throws -> [Suggestion] {
        struct Wire: Decodable { struct S: Decodable { let kind, text, why: String }; let suggestions: [S] }
        let wire = try JSONDecoder().decode(Wire.self, from: try LLMSummarizer.extractJSON(data))
        var seen: [String] = []
        let suggestions = wire.suggestions.compactMap { s -> Suggestion? in
            guard let kind = Suggestion.Kind(rawValue: s.kind) else { return nil }
            let text = clean(s.text)
            guard !text.isEmpty, !contains(seen, text) else { return nil }
            switch kind {
            case .add: guard !contains(picks.features, text), !contains(picks.leftOut, text) else { return nil }
            case .cut: guard contains(picks.features, text) else { return nil }
            }
            seen.append(text)
            return Suggestion(kind: kind, text: text, why: StarterKit.clean(s.why, 240))
        }
        guard !suggestions.isEmpty else { throw SummarizerError.badResponse("no new feature suggestions") }
        return Array(suggestions.prefix(maxSuggestions))
    }

    // MARK: - Helpers

    private static func clean(_ text: String) -> String { StarterKit.clean(text, maxLength) }
    private static func list(_ items: [String]) -> [String] {
        var result: [String] = []
        for item in items.map(clean) where !item.isEmpty && !contains(result, item) && result.count < maxFeatures {
            result.append(item)
        }
        return result
    }
    static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).lowercased() == b.trimmingCharacters(in: .whitespaces).lowercased()
    }
    private static func contains(_ list: [String], _ text: String) -> Bool { list.contains { same($0, text) } }
}

extension KillerIdea {
    /// The quick idea with the features as the user picked them, for the idea screen.
    var quickAsPicked: QuickIdeas.Idea? {
        guard var quick else { return nil }
        if let picks { quick.features = picks.features }
        return quick
    }

    /// The picked features, or `nil` before the user picks any. Older "Shape this idea" runs stored in the same field
    /// don't read as picks, so those ideas start again from their own features (owner, 4 Dec 2026: "dont worry about
    /// history").
    var picks: FeaturePicker.Picks? {
        get {
            guard !shapeJSON.isEmpty else { return nil }
            return try? JSONDecoder().decode(FeaturePicker.Picks.self, from: Data(shapeJSON.utf8))
        }
        set {
            // Encoding plain text can't fail in practice; if it did, no picks would be stored.
            shapeJSON = newValue.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
    }
}
