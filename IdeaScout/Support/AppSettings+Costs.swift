// AppSettings+Costs.swift
// Cost estimates shown before paid AI actions (a refresh, "Suggest variants", a starter kit, "Improve this idea",
// "Reimagine an app"), and the cost text on buttons and confirmations.

import Foundation

extension AppSettings {
    /// Rough cost range of one full refresh (trends, ideas, devil's advocate), in US dollars, shown in Settings and on
    /// the refresh button. Fitted to measured Claude Opus costs (about $0.29 at 150 items, $0.40–0.45 at 300) so the
    /// high end isn't below them (owner's choice, 31 Oct 2026), and scaled by how the model's price compares with
    /// Opus's, so dearer models show more and cheaper ones less.
    /// With "Mixed", the reading share (per item) is priced as Haiku, and the fixed share is split evenly between
    /// writing (Sonnet) and judging (Opus).
    /// - Parameters:
    ///   - items: Items the AI reads per refresh.
    ///   - price: The chosen model's price.
    ///   - mixed: Whether Claude's "Mixed" is chosen (`price` is then ignored).
    ///   - priceCheck: Whether the web price check runs (Claude only); adds up to `PriceCheck.estimatedCostPerScan`.
    /// - Returns: Low and high estimates; the high end is 1.5× the low, plus the full price check.
    static func estimatedRefreshCost(items: Int, price: ModelPrice, mixed: Bool = false,
                                     priceCheck: Bool = false) -> ClosedRange<Double> {
        let perItem = Double(items) * 0.00064
        let base = mixed
            ? perItem * refreshPriceScale(stepPrice(.reading))
                + 0.055 * (refreshPriceScale(stepPrice(.writing)) + refreshPriceScale(stepPrice(.judging)))
            : (0.11 + perItem) * refreshPriceScale(price)
        let check = priceCheck ? PriceCheck.estimatedCostPerScan : 0
        return (base + check / 2)...(base * 1.5 + check)
    }

    /// The list price of the model "Mixed" uses for a step.
    /// - Parameter step: The scan step.
    /// - Returns: That model's price.
    static func stepPrice(_ step: ScanStep) -> ModelPrice {
        price(for: .claude, model: step.mixedModelID)
    }

    /// Claude Opus's price when the refresh costs above were measured (the 4.x and 5.5 list price).
    static let refreshReferencePrice = ModelPrice(input: 4, output: 20)

    /// How a model's price compares with `refreshReferencePrice`, for a refresh's token mix. A refresh reads far
    /// more than it writes; 5 input tokens per output token is a round figure close to the measured runs. Priced
    /// as one call under 100,000 prompt tokens, the size of a refresh's calls, so a long-prompt rate doesn't apply.
    /// - Parameter price: The model's price.
    /// - Returns: The multiplier: 1 for Opus, 2.5 for a model at $10/$50, 0 for a free model.
    static func refreshPriceScale(_ price: ModelPrice) -> Double {
        price.cost(input: 50_000, output: 10_000) / refreshReferencePrice.cost(input: 50_000, output: 10_000)
    }

    /// The price of the cloud model a refresh would use: the chosen provider when it has a key. Consent isn't
    /// checked because the refresh button asks for it before running.
    /// - Returns: The model's price, or `nil` when the refresh would be free (Apple on-device or keywords).
    /// - Note: Reads the Keychain, so call it on demand rather than in every view update.
    static func chosenModelPrice() -> ModelPrice? {
        guard provider.isCloud, provider.keychainKey.flatMap({ Keychain.get($0) }) != nil else { return nil }
        return price(for: provider, model: model(for: provider))
    }

    /// The refresh cost for buttons and confirmations.
    /// - Parameters:
    ///   - items: Items the AI reads per refresh.
    ///   - price: The chosen model's price, or `nil` when the refresh is free.
    /// - Returns: "Free", or the high estimate as in `approximateCostText` ("~$0.45").
    static func refreshCostText(items: Int, price: ModelPrice?, mixed: Bool = false, priceCheck: Bool = false) -> String {
        guard let price else { return "Free" }
        return approximateCostText(estimatedRefreshCost(items: items, price: price, mixed: mixed, priceCheck: priceCheck).upperBound)
    }

    /// Rough cost of one "Suggest variants" request, in US dollars. Assumes 1,500 input tokens (instructions,
    /// the project and the user's notes) and 1,500 output tokens (4–6 suggestions plus any reasoning), which
    /// is generous for a typical project, so treat it as an upper guide.
    /// - Parameter price: The chosen model's price.
    /// - Returns: The estimated cost.
    static func estimatedSuggestionCost(price: ModelPrice) -> Double {
        price.cost(input: 1_500, output: 1_500)
    }

    /// The estimated cost of "Suggest variants" with the current settings.
    /// - Returns: The cost when the request would go to a paid cloud provider (chosen, agreed to and with a
    ///   key, the same test `makeSummarizer` uses), or `nil` when it would be free (Apple on-device or keywords).
    /// - Note: Reads the Keychain, so call it on demand rather than in every view update.
    static func suggestionCost() -> Double? {
        guard hasConsent(provider), let price = chosenModelPrice() else { return nil }
        return estimatedSuggestionCost(price: price)
    }

    /// Rough cost of one starter kit, in US dollars. Assumes 2,500 input tokens (instructions and the idea) and
    /// 6,000 output tokens (the kit plus the model's thinking, which is billed as output), so treat it as an upper guide.
    /// - Parameter price: The chosen model's price.
    /// - Returns: The estimated cost.
    static func estimatedStarterKitCost(price: ModelPrice) -> Double {
        price.cost(input: 2_500, output: 6_000)
    }

    /// The estimated cost of a starter kit with the current settings.
    /// - Returns: The cost when a paid cloud AI is chosen, agreed to and has a key; `nil` when kits can't be made.
    /// - Note: Reads the Keychain, so call it on demand rather than in every view update.
    static func starterKitCost() -> Double? {
        guard hasConsent(provider), let price = chosenModelPrice() else { return nil }
        return estimatedStarterKitCost(price: price)
    }

    /// Rough cost of a full "Improve this idea" run (every round), in US dollars. Each round assumes 3,000 input
    /// tokens (instructions and the idea, sent twice) and 5,000 output tokens (the rewrite and the review, plus the
    /// model's thinking, billed as output). Most runs stop early, so treat it as an upper guide.
    /// - Parameter price: The chosen model's price.
    /// - Returns: The estimated cost.
    static func estimatedImproveCost(price: ModelPrice) -> Double {
        // Each round is a rewrite and a review; the original's re-score is one more review (about half a round).
        price.cost(input: 3_000, output: 5_000) * (Double(IdeaImprover.maxRounds) + 0.5)
    }

    /// The estimated cost of improving an idea with the current settings.
    /// - Returns: The cost when a paid cloud AI is chosen, agreed to and has a key; `nil` when it can't run.
    /// - Note: Reads the Keychain, so call it on demand rather than in every view update.
    static func improveCost() -> Double? {
        guard hasConsent(provider), let price = chosenModelPrice() else { return nil }
        // With "Mixed", Sonnet rewrites and Opus judges: about half the run at each price.
        guard usesMixedModels else { return estimatedImproveCost(price: price) }
        return (estimatedImproveCost(price: stepPrice(.writing)) + estimatedImproveCost(price: stepPrice(.judging))) / 2
    }

    /// Rough cost of one two-layer scan for one area: layer 1's searches, five targets' research searches, about
    /// seven Haiku 5.5 calls (~$0.002 each at $0.10/$0.50 per million tokens), then the idea and devil's advocate
    /// steps (the same part of `estimatedRefreshCost`, without the reading step) and the price check. An upper guide;
    /// the blind test measures the real cost.
    static func estimatedTwoLayerCost(price: ModelPrice, mixed: Bool = false, priceCheck: Bool = true) -> ClosedRange<Double> {
        let searches = Double(TargetFinder.maxSearches + TargetFinder.maxTargets * TargetFinder.researchSearches)
        let research = searches * PriceCheck.pricePerSearch + 0.02
        let ideas = mixed ? 0.055 * (refreshPriceScale(stepPrice(.writing)) + refreshPriceScale(stepPrice(.judging)))
                          : 0.11 * refreshPriceScale(price)
        let check = priceCheck ? PriceCheck.estimatedCostPerScan : 0
        return (research + ideas + check / 2)...((research + ideas) * 1.5 + check)
    }

    /// Rough cost of one quick scan: the 5 ideas (about 1,000 tokens in and 3,000 out on the writing model), then with
    /// Claude the web look-up (its searches, and about 40,000 tokens of search results read by Haiku 5.5 at
    /// $0.10/$0.50 per million). An upper guide.
    static func estimatedQuickCost(writer: ModelPrice, lookUp: Bool) -> Double {
        writer.cost(input: 1_000, output: 3_000)
            + (lookUp ? Double(QuickIdeas.lookUpSearches) * PriceCheck.pricePerSearch + 0.01 : 0)
    }

    /// Rough cost of one "Shape this idea" round: the expander and the critic, each about 1,500 input tokens and
    /// 2,000 output tokens (including thinking). An upper guide.
    static func estimatedShapeRoundCost(price: ModelPrice) -> Double {
        price.cost(input: 1_500, output: 2_000) * 2
    }

    /// The estimated cost of one shaping round with the current settings.
    /// - Returns: The cost when a paid cloud AI is chosen, agreed to and has a key; `nil` when it can't run.
    /// - Note: Reads the Keychain, so call it on demand rather than in every view update.
    static func shapeRoundCost() -> Double? {
        guard hasConsent(provider), let price = chosenModelPrice() else { return nil }
        // With "Mixed", the expander writes on the writing model and the critic judges on the judging model.
        guard usesMixedModels else { return estimatedShapeRoundCost(price: price) }
        return (estimatedShapeRoundCost(price: stepPrice(.writing)) + estimatedShapeRoundCost(price: stepPrice(.judging))) / 2
    }

    /// Upper cost guides for "Reimagine an app", step by step: `research` is steps 1 and 2 (the web research and
    /// format call, then the directions call on the writing model); `build` is step 3 for one direction (a short web
    /// check of the group, one idea and its review, priced at 0.6× a refresh's idea step, and one idea's price check).
    /// - Returns: The costs when Claude is chosen, agreed to and has a key; `nil` when it can't run (it needs Claude's
    ///   web search).
    /// - Note: Reads the Keychain, so call it on demand rather than in every view update.
    static func reimagineCosts() -> (research: Double, build: Double)? {
        guard provider == .claude, hasConsent(.claude), let price = chosenModelPrice() else { return nil }
        let ideas = usesMixedModels
            ? 0.055 * (refreshPriceScale(stepPrice(.writing)) + refreshPriceScale(stepPrice(.judging)))
            : 0.11 * refreshPriceScale(price)
        let directions = 0.03 * refreshPriceScale(usesMixedModels ? stepPrice(.writing) : price)
        return (Undercut.estimatedResearchCost + directions,
                Reimagine.estimatedGroupCheckCost + ideas * 0.6 + PriceCheck.estimatedCostPerScan / Double(KillerEngine.maxPerDay))
    }

    /// A cost for buttons and confirmations: "~$0.02", or "<$0.01" when it would round to nothing.
    /// - Parameter cost: US dollars.
    /// - Returns: The text to show.
    static func approximateCostText(_ cost: Double) -> String {
        cost < 0.01 ? "<$0.01" : "~" + cost.formatted(.currency(code: "USD"))
    }
}
