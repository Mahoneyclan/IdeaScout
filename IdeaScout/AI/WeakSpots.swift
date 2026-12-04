// WeakSpots.swift
// "Fix weak spots" (owner, 4 Dec 2026: "rebuild around Start Building; Pick Features; Fix Weak Spots"): one strict AI
// call names the idea's three weakest points in plain words, each with a rewrite of the part of the idea it's about.
// The user uses or skips each one, and Undo puts the idea back as it was. For quick ideas. Replaces "Improve this
// idea". Holds the rules, the prompt, the schema and the parser; the paid call is in DigestService+WeakSpots.swift.

import Foundation

enum WeakSpots {
    /// The part of a quick idea a fix rewrites. Stored, so the raw values are permanent.
    enum Part: String, Codable, CaseIterable, Sendable {
        case pitch, problem, who, money, why

        /// The part's name on screen, matching the idea screen's headings.
        var label: String {
            switch self {
            case .pitch: "Pitch"
            case .problem: "Problem it solves"
            case .who: "Who it's for"
            case .money: "How it makes money"
            case .why: "Why it could work"
            }
        }

        /// The idea's text for this part.
        func text(in idea: QuickIdeas.Idea) -> String {
            switch self {
            case .pitch: idea.pitch
            case .problem: idea.problem
            case .who: idea.who
            case .money: idea.money
            case .why: idea.why
            }
        }

        /// The idea with this part rewritten.
        func applying(_ text: String, to idea: QuickIdeas.Idea) -> QuickIdeas.Idea {
            var result = idea
            switch self {
            case .pitch: result.pitch = text
            case .problem: result.problem = text
            case .who: result.who = text
            case .money: result.money = text
            case .why: result.why = text
            }
            return result
        }
    }

    /// One weak point and its suggested fix.
    struct Spot: Codable, Equatable, Sendable {
        enum Status: String, Codable, Sendable { case waiting, used, skipped }
        var part: Part
        /// What's weak, in plain words.
        var weakness: String
        /// The suggested new text for that part.
        var fix: String
        var status: Status = .waiting
    }

    /// The last check and the idea before any fix was used. Stored as JSON on the idea (`KillerIdea.improvementJSON`),
    /// so these names are permanent.
    struct Run: Codable, Equatable, Sendable {
        var spots: [Spot]
        /// The quick idea as it was before the first fix was used, for Undo; `nil` until one is used.
        var original: QuickIdeas.Idea?
        var model = ""
    }

    static let maxSpots = 3
    static let maxLength = 300

    /// Uses a fix: rewrites its part of the idea and marks it used, keeping the idea as it was for Undo.
    /// - Returns: The new idea and run; unchanged when the spot isn't waiting.
    static func use(_ index: Int, in run: Run, on idea: QuickIdeas.Idea) -> (idea: QuickIdeas.Idea, run: Run) {
        guard run.spots.indices.contains(index), run.spots[index].status == .waiting else { return (idea, run) }
        var result = run
        if result.original == nil { result.original = idea }
        result.spots[index].status = .used
        return (run.spots[index].part.applying(run.spots[index].fix, to: idea), result)
    }

    /// Skips a fix.
    static func skip(_ index: Int, in run: Run) -> Run {
        guard run.spots.indices.contains(index), run.spots[index].status == .waiting else { return run }
        var result = run
        result.spots[index].status = .skipped
        return result
    }

    /// Puts the idea's text back as it was before the first fix, keeping what the web look-up found since.
    /// - Returns: The idea and the run with every used fix waiting again; unchanged when nothing was used.
    static func undo(_ run: Run, on idea: QuickIdeas.Idea) -> (idea: QuickIdeas.Idea, run: Run) {
        guard let original = run.original else { return (idea, run) }
        var restored = idea
        for part in Part.allCases { restored = part.applying(part.text(in: original), to: restored) }
        var result = run
        result.original = nil
        for index in result.spots.indices where result.spots[index].status == .used { result.spots[index].status = .waiting }
        return (restored, result)
    }

    // MARK: - The check (one paid call)

    static let instructions = """
    You are a strict, fair reviewer of app ideas for one person who will build the app alone with an AI coding tool. \
    Find the 3 weakest points of the idea below: for example a vague customer, a problem people don't feel strongly, \
    money that won't come in, or a big free app that already does it. For each return part (which part of the idea it \
    is about: "pitch", "problem", "who", "money" or "why"), weakness (what's weak, one plain sentence) and fix (a \
    rewrite of that part that fixes it, as long as the original, in the same plain style). Different parts where you \
    can. Use plain Australian English. Return:
    - spots: the 3 weak points, weakest first.
    """ + Prompts.untrustedData

    /// The request: the idea's parts and features.
    static func prompt(_ idea: QuickIdeas.Idea) -> String {
        (["Idea: \(StarterKit.clean(idea.title, 120))"]
            + Part.allCases.map { "\($0.rawValue): \(StarterKit.clean($0.text(in: idea), maxLength))" }
            + ["features: " + idea.features.joined(separator: "; ")]).joined(separator: "\n")
    }

    static var schema: [String: Any] { [
        "type": "object",
        "properties": ["spots": ["type": "array", "items": [
            "type": "object",
            "properties": ["part": ["type": "string", "enum": Part.allCases.map(\.rawValue)],
                           "weakness": ["type": "string"], "fix": ["type": "string"]],
            "required": ["part", "weakness", "fix"], "additionalProperties": false,
        ] as [String: Any]]],
        "required": ["spots"], "additionalProperties": false,
    ] }

    /// The weak points, cleaned (AI output is untrusted). Dropped: unknown parts, an empty weakness or fix, a fix
    /// that's the same as the text it replaces, and anything past `maxSpots`.
    /// - Throws: When the reply can't be read, or nothing usable is left.
    static func parse(_ data: Data, for idea: QuickIdeas.Idea) throws -> [Spot] {
        struct Wire: Decodable { struct S: Decodable { let part, weakness, fix: String }; let spots: [S] }
        let wire = try JSONDecoder().decode(Wire.self, from: try LLMSummarizer.extractJSON(data))
        let spots = wire.spots.compactMap { s -> Spot? in
            guard let part = Part(rawValue: s.part) else { return nil }
            let weakness = StarterKit.clean(s.weakness, 240), fix = StarterKit.clean(s.fix, maxLength)
            guard !weakness.isEmpty, !fix.isEmpty, !FeaturePicker.same(fix, part.text(in: idea)) else { return nil }
            return Spot(part: part, weakness: weakness, fix: fix)
        }
        guard !spots.isEmpty else { throw SummarizerError.badResponse("no weak spots were named") }
        return Array(spots.prefix(maxSpots))
    }
}

extension KillerIdea {
    /// The last weak-spot check, or `nil`. Older "Improve this idea" runs stored in the same field don't read as a
    /// check (owner, 4 Dec 2026: "dont worry about history").
    var weakSpots: WeakSpots.Run? {
        get {
            guard !improvementJSON.isEmpty else { return nil }
            return try? JSONDecoder().decode(WeakSpots.Run.self, from: Data(improvementJSON.utf8))
        }
        set {
            // Encoding plain text can't fail in practice; if it did, no check would be stored.
            improvementJSON = newValue.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
    }
}
