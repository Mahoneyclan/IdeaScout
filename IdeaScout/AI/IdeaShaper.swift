// IdeaShaper.swift
// "Shape this idea" (owner, 29 Nov 2026: "shape the initial prompt/loop"; "You approve each round"): rounds that grow
// and trim the idea's spec. Each round looks through one lens; an expander proposes 3–5 changes, a separate strict
// critic scores each for value against complexity, and the code merges the ones kept (no third AI call). The owner
// starts every round. Holds the spec, the instructions, schemas and parsers, and the merge and stop rules; the
// service in DigestService+Shape.swift makes the paid calls.

import Foundation

enum IdeaShaper {
    /// One round's point of view (owner's agreed loop: core flow, then edge cases, then simplify).
    enum Lens: String, Codable, CaseIterable, Sendable {
        case coreFlow, edgeCases, simplify

        /// The lens's name on screen.
        var label: String {
            switch self {
            case .coreFlow: "Core flow"
            case .edgeCases: "Edge cases and errors"
            case .simplify: "Simplify and cut"
            }
        }

        /// What the expander is asked to look at.
        var brief: String {
            switch self {
            case .coreFlow: "the main path a user takes to get the one job done, from opening the app to the result"
            case .edgeCases: "what can go wrong or be unusual: empty states, mistakes, missing data, no connection, "
                + "first use, cancelling halfway"
            case .simplify: "what to remove or merge so the first version is smaller; propose removals of listed "
                + "features only"
            }
        }
    }

    /// The idea as it's being shaped. Stored as JSON on the idea, so these names are permanent.
    struct Spec: Codable, Equatable, Sendable {
        /// Who it's for.
        var user: String
        /// The one job it does.
        var oneJob: String
        /// What the first version does, in order of importance.
        var features: [String]
        /// Edge cases it handles.
        var edgeCases: [String]
        /// What's left out on purpose.
        var leftOut: [String]
    }

    /// A proposed change.
    struct Change: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case addFeature, addEdgeCase, remove }
        var kind: Kind
        /// The feature or edge case (for `remove`: the listed feature's exact text).
        var text: String
        /// Why, from the expander.
        var why: String
    }

    /// The critic's verdict on one change.
    struct Verdict: Codable, Equatable, Sendable {
        /// Value to the user, 1–5.
        var value: Int
        /// Complexity it adds, 1–5 (a removal scores the complexity it saves).
        var complexity: Int
        var keep: Bool
        var reason: String
    }

    /// One finished round.
    struct Round: Codable, Equatable, Sendable {
        var lens: Lens
        var changes: [Change]
        var verdicts: [Verdict]
        /// The spec after the kept changes.
        var spec: Spec
        /// How many changes were kept.
        var kept: Int
    }

    /// All rounds so far. Stored on the idea (`KillerIdea.shapeJSON`).
    struct Run: Codable, Equatable, Sendable {
        var start: Spec
        var rounds: [Round] = []
        var model = ""
        /// The spec now: after the last round, or the start.
        var spec: Spec { rounds.last?.spec ?? start }
        /// The next round's lens, or `nil` when shaping is finished (all lenses done, or the last round kept nothing).
        var nextLens: Lens? {
            if let last = rounds.last, last.kept == 0 { return nil }
            return Lens.allCases.indices.contains(rounds.count) ? Lens.allCases[rounds.count] : nil
        }
    }

    // MARK: - Limits and rules

    static let maxChanges = 5
    /// At most this many changes are kept per round (complexity budget).
    static let maxKeptPerRound = 3
    static let maxFeatures = 10
    static let maxEdgeCases = 8

    /// The spec a run starts from: the idea's buyer, job and features as the scan wrote them.
    static func start(_ idea: KillerIdea) -> Spec {
        Spec(user: clean(idea.buyer, 160), oneJob: clean(idea.oneJob.isEmpty ? idea.pitch : idea.oneJob, 240),
             features: list(idea.keepFeatures, max: maxFeatures), edgeCases: [],
             leftOut: list(idea.leaveOutFeatures, max: maxFeatures))
    }

    /// Whether a change is kept: the critic said keep, and its value beats its complexity (complexity budget,
    /// enforced in code because a model judging its own kind of suggestions is generous).
    static func isKept(_ verdict: Verdict) -> Bool { verdict.keep && verdict.value > verdict.complexity }

    /// Merges the kept changes into the spec, best value first, at most `maxKeptPerRound` taking effect; repeats and
    /// removals of unlisted features are ignored and don't use up the budget.
    /// - Returns: The new spec and how many changes took effect.
    static func merge(_ changes: [Change], _ verdicts: [Verdict], into spec: Spec) -> (spec: Spec, kept: Int) {
        var result = spec
        var kept = 0
        // Best value first; ties keep the order given (Swift's sort isn't stable, so the index breaks ties).
        let ranked = Array(zip(changes, verdicts).enumerated()).filter { isKept($0.element.1) }
            .sorted { ($0.element.1.value, -$0.offset) > ($1.element.1.value, -$1.offset) }
            .map(\.element)
        for (change, _) in ranked where kept < maxKeptPerRound {
            let text = clean(change.text, 200)
            guard !text.isEmpty else { continue }
            switch change.kind {
            case .addFeature:
                guard !contains(result.features, text), result.features.count < maxFeatures else { continue }
                result.features.append(text)
            case .addEdgeCase:
                guard !contains(result.edgeCases, text), result.edgeCases.count < maxEdgeCases else { continue }
                result.edgeCases.append(text)
            case .remove:
                guard let index = result.features.firstIndex(where: { same($0, text) }) else { continue }
                result.leftOut.append(result.features.remove(at: index))
            }
            kept += 1
        }
        return (result, kept)
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).lowercased() == b.trimmingCharacters(in: .whitespaces).lowercased()
    }
    private static func contains(_ list: [String], _ text: String) -> Bool { list.contains { same($0, text) } }

    // MARK: - Prompts

    static let expanderInstructions = """
    You help one person shape an app idea they will build alone with an AI coding tool. You get the idea's spec and \
    one lens. Propose 3 to 5 changes through that lens only, each small and concrete. Return:
    - changes: each with kind ("add_feature", "add_edge_case" or "remove"), text (the feature or edge case in one \
    short sentence; for "remove", the exact text of a listed feature) and why (one sentence).
    Keep to one user and one job; never add accounts, teams, social features or integrations unless the job needs them.
    """ + Prompts.untrustedData

    static let criticInstructions = """
    You are a strict product critic guarding a solo builder's first version against bloat. For each proposed change, \
    in the order given, return value (1–5, to the user doing the one job), complexity (1–5, the work and risk it adds; \
    for a removal, the work it saves), keep (true only if it fixes a real gap or replaces something clumsier, and is \
    worth its cost) and reason (one sentence). Reject scope creep. Return:
    - verdicts: one per change, in order.
    """ + Prompts.untrustedData

    /// The request for either call: the spec, the lens, and (for the critic) the proposed changes.
    static func prompt(_ spec: Spec, lens: Lens, title: String, changes: [Change]? = nil) -> String {
        var lines = ["Idea: \(title)", "Lens: \(lens.label): \(lens.brief)", "User: \(spec.user)", "One job: \(spec.oneJob)",
                     "Features:"] + spec.features.map { "- \($0)" }
        if !spec.edgeCases.isEmpty { lines += ["Edge cases handled:"] + spec.edgeCases.map { "- \($0)" } }
        if !spec.leftOut.isEmpty { lines += ["Left out on purpose:"] + spec.leftOut.map { "- \($0)" } }
        if let changes {
            lines += ["Proposed changes:"] + changes.enumerated().map { "\($0.offset + 1). \($0.element.kind.rawValue): \($0.element.text) (\($0.element.why))" }
        }
        return lines.joined(separator: "\n")
    }

    static var expanderSchema: [String: Any] { [
        "type": "object",
        "properties": ["changes": ["type": "array", "items": [
            "type": "object",
            "properties": ["kind": ["type": "string", "enum": ["add_feature", "add_edge_case", "remove"]],
                           "text": ["type": "string"], "why": ["type": "string"]],
            "required": ["kind", "text", "why"], "additionalProperties": false,
        ] as [String: Any]]],
        "required": ["changes"], "additionalProperties": false,
    ] }

    static var criticSchema: [String: Any] { [
        "type": "object",
        "properties": ["verdicts": ["type": "array", "items": [
            "type": "object",
            "properties": ["value": ["type": "integer"], "complexity": ["type": "integer"], "keep": ["type": "boolean"],
                           "reason": ["type": "string"]],
            "required": ["value", "complexity", "keep", "reason"], "additionalProperties": false,
        ] as [String: Any]]],
        "required": ["verdicts"], "additionalProperties": false,
    ] }

    // MARK: - Parsing (AI output is untrusted: clamp and clean everything)

    /// The expander's changes, cleaned; unknown kinds and empty texts dropped, at most `maxChanges`.
    static func parseChanges(_ data: Data) throws -> [Change] {
        struct Wire: Decodable { struct C: Decodable { let kind, text, why: String }; let changes: [C] }
        let wire = try JSONDecoder().decode(Wire.self, from: try LLMSummarizer.extractJSON(data))
        let kinds: [String: Change.Kind] = ["add_feature": .addFeature, "add_edge_case": .addEdgeCase, "remove": .remove]
        let changes = wire.changes.compactMap { c -> Change? in
            guard let kind = kinds[c.kind] else { return nil }
            let text = clean(c.text, 200)
            return text.isEmpty ? nil : Change(kind: kind, text: text, why: clean(c.why, 240))
        }
        guard !changes.isEmpty else { throw SummarizerError.badResponse("no changes were proposed") }
        return Array(changes.prefix(maxChanges))
    }

    /// The critic's verdicts, clamped to 1–5; one per change (missing ones count as "don't keep").
    static func parseVerdicts(_ data: Data, count: Int) throws -> [Verdict] {
        struct Wire: Decodable { struct V: Decodable { let value, complexity: Int; let keep: Bool; let reason: String }; let verdicts: [V] }
        let wire = try JSONDecoder().decode(Wire.self, from: try LLMSummarizer.extractJSON(data))
        let verdicts = wire.verdicts.prefix(count).map {
            Verdict(value: min(max($0.value, 1), 5), complexity: min(max($0.complexity, 1), 5), keep: $0.keep,
                    reason: clean($0.reason, 240))
        }
        return verdicts + Array(repeating: Verdict(value: 1, complexity: 5, keep: false, reason: "No verdict given."),
                                count: max(count - verdicts.count, 0))
    }

    private static func clean(_ text: String, _ max: Int) -> String { StarterKit.clean(text, max) }
    private static func list(_ items: [String], max: Int) -> [String] {
        Array(items.map { clean($0, 200) }.filter { !$0.isEmpty }.prefix(max))
    }
}

extension KillerIdea {
    /// The saved shaping run, or `nil` when the idea hasn't been shaped (or the saved text can't be read).
    var shapeRun: IdeaShaper.Run? {
        get {
            guard !shapeJSON.isEmpty else { return nil }
            return try? JSONDecoder().decode(IdeaShaper.Run.self, from: Data(shapeJSON.utf8))
        }
        set {
            // Encoding plain text can't fail in practice; if it did, no run would be stored.
            shapeJSON = newValue.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
    }
}
