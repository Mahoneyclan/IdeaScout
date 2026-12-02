// DigestService+Quick.swift
// The quick scan (plan `docs/plans/quick-ideas.md`, "Q1 now"; owner, 2 Dec 2026: "Yes, ideas + labels"): step 1 thinks
// up 5 ideas for the area in one call and saves them at once; step 2 (Claude only) looks each up on the web for the
// closest app and what people say. Nothing found never removes an idea; a failed look-up keeps the ideas.

import Foundation
import SwiftData

@MainActor
extension DigestService {
    /// The AI for a quick scan, or `nil` when the scan should be the older kind: no area, quick scans switched off
    /// (tests of the older scans), consent missing, or no cloud AI.
    func quickWriter(area: String) -> LLMSummarizer? {
        guard dependencies.quickIdeas(), !AppSettings.areaParts(area).isEmpty, !dependencies.needsConsent() else { return nil }
        return dependencies.makeSummarizer() as? LLMSummarizer
    }

    /// Runs a quick scan and saves it, replacing today's earlier scans of the same area.
    /// - Parameters:
    ///   - area: The area searched.
    ///   - writer: The AI from `quickWriter`.
    ///   - existing: Today's earlier scans of this area, replaced once the new ideas are in.
    ///   - day: The start of today.
    ///   - context: The database.
    func runQuickScan(area: String, writer: LLMSummarizer, replacing existing: [Digest], day: Date, context: ModelContext) async {
        live.startQuick()
        begin(.fetching)
        guard !dependencies.isOverDailyCap() else { return stopQuick(at: 1, "today's spending limit is reached") }
        let client = dependencies.stepClient(.writing) ?? writer.client
        let ideas: [QuickIdeas.Idea]
        do {
            let data = try await client.complete(system: QuickIdeas.instructions, prompt: QuickIdeas.prompt(area: area),
                                                 schema: QuickIdeas.schema, effort: "low", feature: "Quick ideas")
            ideas = try QuickIdeas.parse(data)
        } catch {
            if Self.isCancellation(error) || Task.isCancelled { return }
            return stopQuick(at: 1, DigestWarning.describe(error).message)
        }
        guard !ideas.isEmpty else { return stopQuick(at: 1, "the AI gave no ideas. Try other words") }

        // Saved straight away, so a failed look-up (or iOS stopping the app) can't lose them.
        existing.forEach(context.delete)
        let digest = saveDigest([], day: day, area: area, summarizer: writer.name, warnings: [], in: context)
        let saved = saveQuickIdeas(ideas, area: area, context: context)
        if let message = context.saveOrReport("today's ideas") { lastError = message }
        live.set(1, .done("\(ideas.count) ideas: " + ideas.prefix(3).map(\.title).joined(separator: ", ") + (ideas.count > 3 ? "…" : "")))

        begin(.trends)
        guard let searcher = dependencies.priceChecker() else { return live.set(2, .skipped("only Claude can search the web")) }
        guard !dependencies.isOverDailyCap() else { return live.set(2, .skipped("today's spending limit is reached")) }
        do {
            let reply = try await searcher.searchWeb(system: QuickIdeas.lookUpInstructions,
                                                     prompt: QuickIdeas.lookUpPrompt(area: area, ideas: ideas),
                                                     maxSearches: QuickIdeas.lookUpSearches,
                                                     blockedDomains: Undercut.blockedDomains, feature: "Look up ideas")
            var found = ideas.map { idea -> QuickIdeas.Idea in var idea = idea; idea.looked = true; return idea }
            if !reply.sources.isEmpty {
                let data = try await searcher.complete(system: QuickIdeas.lookUpFormatInstructions,
                                                       prompt: QuickIdeas.lookUpFormatPrompt(reply), schema: QuickIdeas.lookUpSchema,
                                                       effort: "low", feature: "Look up ideas")
                found = try QuickIdeas.addLookUp(data, sources: reply.sources, to: ideas)
            }
            for idea in found { if let stored = saved[KillerIdea.key(for: idea.title)] { stored.quick = idea } }
            live.set(2, .done(Self.lookUpLine(found)))
        } catch {
            if Self.isCancellation(error) || Task.isCancelled { return }
            let failure = DigestWarning.describe(error)
            digest.warnings.append(DigestWarning.make("The web look-up didn't work: \(failure.message)", details: failure.details))
            live.set(2, .failed(failure.message))
        }
        if let message = context.saveOrReport("the web look-up") { lastError = message }
    }

    /// "Closest app found for 3 of 5 ideas; what people say for 4".
    nonisolated static func lookUpLine(_ ideas: [QuickIdeas.Idea]) -> String {
        let apps = ideas.filter { $0.closest != nil }.count, voices = ideas.filter { !$0.voices.isEmpty }.count
        guard apps + voices > 0 else { return "Nothing found on the web for these ideas" }
        return "Closest app found for \(apps) of \(ideas.count) ideas; what people say for \(voices)"
    }

    /// Saves the ideas: new ones are added; a quick idea seen before is updated; an idea that already had the full
    /// check keeps its check and is only marked as seen again.
    /// - Returns: The quick ideas saved, by key (checked ideas aren't included, so the look-up never changes them).
    private func saveQuickIdeas(_ ideas: [QuickIdeas.Idea], area: String, context: ModelContext) -> [String: KillerIdea] {
        let keys = ideas.map { KillerIdea.key(for: $0.title) }
        let earlier = context.fetchOrLog(FetchDescriptor<KillerIdea>(predicate: #Predicate { keys.contains($0.key) }),
                                         "matching earlier ideas") ?? []
        var saved: [String: KillerIdea] = [:]
        for (key, quick) in zip(keys, ideas) {
            let idea: KillerIdea
            if let existing = earlier.first(where: { $0.key == key }) {
                idea = existing
                if !Calendar.current.isDateInToday(existing.lastSeen) { idea.timesSeen += 1 }
            } else {
                idea = KillerIdea(key: key, title: quick.title)
                idea.checked = false
                context.insert(idea)
            }
            idea.area = area
            idea.recordSeen()
            idea.lastSeen = .now
            guard !idea.checked else { continue }
            idea.title = quick.title
            idea.pitch = quick.pitch
            idea.buyer = quick.who
            idea.quick = quick
            saved[key] = idea
        }
        return saved
    }

    /// Marks quick step `number` failed with `reason` and skips the rest; nothing new is saved.
    private func stopQuick(at number: Int, _ reason: String) {
        lastError = "This scan stopped: \(reason)."
        live.set(number, .failed(reason))
        live.skip(from: number + 1, "an earlier step didn't work")
    }
}
