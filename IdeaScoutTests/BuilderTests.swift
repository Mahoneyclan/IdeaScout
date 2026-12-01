// BuilderTests.swift
// Saving with error reports, solo-builder rules, interest area and coding tool. Split from IdeaScoutTests.swift for size.

import Foundation
import Testing
import SwiftData
@testable import IdeaScout

/// Robustness: database saves report failures instead of ignoring them.
struct PersistenceTests {
    @Test @MainActor func successfulSaveReportsNothing() throws {
        let container = try ModelContainer(for: Digest.self, Theme.self, Item.self, Idea.self, KillerIdea.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        container.mainContext.insert(KillerIdea(key: "k", title: "K"))
        #expect(container.mainContext.saveOrReport("a test") == nil)
        #expect(try container.mainContext.fetchCount(FetchDescriptor<KillerIdea>()) == 1)
    }

    @Test func failureMessageIsPlainAndNamesTheAction() {
        let message = ModelContext.failureMessage(for: "today's ideas")
        #expect(message.contains("couldn't save today's ideas"))
        #expect(!message.contains("Error Domain"))
    }
}

/// Rules for a solo builder who vibe-codes: buildability, sales channel, scoring and the build brief.
struct SoloBuilderTests {
    private func review(build: Int, channel: Int) -> KillerEngine.Review {
        .init(title: "A", survives: true, objection: "", competitors: "", verdict: "", pain: 4, willingToPay: 4,
              timing: 4, gap: 4, fit: 4, buildability: build, channelScore: channel)
    }
    private let candidate = KillerEngine.Candidate(title: "A", pitch: "", buyer: "", pricing: "", whyNow: "",
                                                   oneWeekTest: "", evidenceNumbers: [1], sameAs: "")

    /// Vibe-codable is a must; a weak sales channel only holds back "sales cover the build cost".
    @Test func notVibeCodableIsDroppedButAWeakChannelIsNot() {
        let items = [item("r", .appReviews)]
        #expect(KillerEngine.survivors(candidates: [candidate], reviews: [review(build: 2, channel: 4)], items: items).isEmpty)
        let weakChannel = KillerEngine.survivors(candidates: [candidate], reviews: [review(build: 4, channel: 1)], items: items)
        #expect(weakChannel.count == 1)
        #expect(KillerEngine.survivors(candidates: [candidate], reviews: [review(build: 3, channel: 4)], items: items).count == 1)
    }

    @Test func whyNowCountsHalfAndOlderIdeasKeepTheirScore() {
        // New ideas: six full-weight scores plus timing at half weight.
        let lowTiming = KillerIdea.killerScore(pain: 4, willingToPay: 4, timing: 1, gap: 4, fit: 4, buildability: 4, channel: 4)
        #expect(abs(lowTiming - 24.5 / 6.5) < 0.0001)
        let lowBuild = KillerIdea.killerScore(pain: 4, willingToPay: 4, timing: 4, gap: 4, fit: 4, buildability: 1, channel: 4)
        #expect(lowBuild < lowTiming)
        // Older ideas without the two new scores keep the plain average of five.
        #expect(KillerIdea.killerScore(pain: 5, willingToPay: 4, timing: 3, gap: 4, fit: 4, buildability: 0, channel: 0) == 4)
        let idea = KillerIdea(key: "a", title: "A")
        idea.pain = 4; idea.willingToPay = 4; idea.timing = 4; idea.gap = 4; idea.fit = 4
        #expect(idea.killerScore == 4)
        #expect(KillerEngine.legacyScore(review(build: 4, channel: 4)) == 4)
    }

    @Test func unscoredMeasuresAreLeftOutOfTheWeakestScore() {
        let idea = KillerIdea(key: "a", title: "A")
        idea.pain = 3; idea.willingToPay = 4; idea.timing = 4; idea.gap = 4; idea.fit = 4
        #expect(KillerScoreMetrics.weakest(idea).name == "Pain")
        #expect(KillerScoreMetrics.scored(idea).count == 5)
        idea.buildability = 2; idea.channelScore = 5
        let weakest = KillerScoreMetrics.weakest(idea)
        #expect(weakest.name == "Buildable solo" && weakest.value == 2)
        #expect(KillerScoreMetrics.scored(idea).count == 7)
    }

    @Test func promptsAskForBuildableIdeasWithAChannel() {
        #expect(KillerEngine.generateInstructions.contains("vibe-code"))
        #expect(KillerEngine.generateInstructions.contains("named sales channel"))
        #expect(KillerEngine.generateInstructions.contains("treat them as competition"))
        #expect(KillerEngine.critiqueInstructions.contains("- buildability:"))
        #expect(KillerEngine.critiqueInstructions.contains("- channel_score:"))
        let required = (KillerEngine.reviewSchema["properties"] as? [String: Any])
            .flatMap { $0["reviews"] as? [String: Any] }.flatMap { $0["items"] as? [String: Any] }
            .flatMap { $0["required"] as? [String] } ?? []
        #expect(required.contains("buildability") && required.contains("channel_score"))
        var c = candidate
        c.channel = "Shopify App Store"
        #expect(KillerEngine.critiquePrompt([c], items: [], aboutMe: "").contains("Sales channel: Shopify App Store"))
    }
}

/// Owner's decisions (11 Nov 2026): every idea is in the user's interest area (replacing "at least two in the industry
/// focus"); 12 Nov 2026: the user chooses the kind of app first, then a tool that can build it.
struct InterestAreaAndToolTests {
    @Test(arguments: [(BuilderTool.claudeCode, nil, "runs entirely on the device"), (.cursor, .onDevice, "runs entirely on the device"),
                      (.claudeCode, .web, "web app on low-cost managed hosting"), (.replit, nil, "hosted on Replit"),
                      (.lovable, .web, "hosted on Lovable")] as [(BuilderTool, BuilderTool.AppType?, String)])
    func everyPromptAsksForTheChosenAppType(tool: BuilderTool, appType: BuilderTool.AppType?, phrase: String) {
        let wording = tool.forAI(appType)
        #expect(wording.contains(phrase))
        let generate = KillerEngine.generatePrompt(.init(themes: [], items: [], aboutMe: "", leaderboard: [],
                                                         interestArea: "fitness coaching", tool: tool, appType: appType))
        #expect(generate.contains("Interest area: fitness coaching"))
        #expect(generate.contains("Builder's tool: \(tool.label)") && generate.contains(wording))
        #expect(KillerEngine.critiquePrompt([], items: [], aboutMe: "", tool: tool, appType: appType).contains(wording))
        let idea = KillerIdea(key: "a", title: "A")
        #expect(StarterKitPrompts.prompt(.init(idea, aboutMe: "", tool: tool, appType: appType)).contains(wording))
        let version = IdeaVersion(idea)
        #expect(IdeaImprover.rewritePrompt(version, title: "A", evidence: [], aboutMe: "", tool: tool, appType: appType).contains(wording))
        #expect(IdeaImprover.reviewPrompt(version, title: "A", evidence: [], aboutMe: "", tool: tool, appType: appType).contains(wording))
    }

    /// The app type is chosen first; existing users keep the type their tool gave them; a tool that can't build the
    /// chosen type is swapped for one that can.
    @Test func appTypeComesFirstAndTheToolMustFit() {
        #expect(AppSettings.choice(toolRaw: "replit", appTypeRaw: "") == (.web, .replit), "existing users keep what they had")
        #expect(AppSettings.choice(toolRaw: "", appTypeRaw: "") == (.onDevice, .claudeCode))
        #expect(AppSettings.choice(toolRaw: "lovable", appTypeRaw: "onDevice") == (.onDevice, .claudeCode))
        #expect(AppSettings.choice(toolRaw: "cursor", appTypeRaw: "web") == (.web, .cursor))
        #expect(BuilderTool.AppType.onDevice.tools == [.claudeCode, .cursor])
        #expect(AppSettings.Keys.appType == "builder.appType" && BuilderTool.AppType.onDevice.rawValue == "onDevice"
                && BuilderTool.AppType.web.rawValue == "web", "stored: never rename")
    }

    @Test func interestAreaReplacesTheIndustryRule() {
        #expect(KillerEngine.generateInstructions.contains("every idea must be in it"))
        #expect(!KillerEngine.generateInstructions.contains("focus industry"))
        #expect(!KillerEngine.generatePrompt(.init(themes: [], items: [], aboutMe: "", leaderboard: [])).contains("Interest area:"),
                "blank means any area")
        #expect(AppSettings.Keys.interestArea == "focusIndustry", "stored under its old name: never rename")
        #expect(!KillerEngine.generateInstructions.contains("4 weeks") && !StarterKitPrompts.instructions.contains("4 weeks"),
                "no fixed build time (owner, 11 Nov 2026)")
    }

    /// Source labels in prompts must match SourceKind.label.
    @Test func painPointsLabelMatchesPrompts() {
        #expect(SourceKind.fieldNotes.rawValue == "fieldNotes", "stored: never rename")
        for text in [KillerEngine.generateInstructions, Prompts.themeInstructions, LLMSummarizer.clusterInstruction] {
            #expect(text.contains("\"\(SourceKind.fieldNotes.label)\""))
        }
    }
}
