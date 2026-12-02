// ScanResultTests.swift
// The results page's wording (plan `docs/plans/google-style-ideas.md`, stage G2): the green line under each idea and
// the scanning line that says a scan takes minutes and costs money.

import Foundation
import Testing
@testable import IdeaScout

struct ScanResultTests {
    private static let gingr = Competitor(name: "Gingr", plan: "Pro", monthlyPrice: 100)

    @Test(arguments: [
        ([Competitor]?.some([gingr]), false, "US$9 a month", "4.2 / 5 · US$9 a month · vs Gingr US$100/mo"),
        (.some([gingr, Competitor(name: "MoeGo", plan: "", monthlyPrice: 29.5)]), false, "US$24 once",
         "4.2 / 5 · US$24 once · vs 2 apps from US$29.50/mo"),
        (.some([Competitor(name: "Notes", plan: "", monthlyPrice: 0)]), false, nil, "4.2 / 5 · vs Notes"),
        (.some([]), true, "US$24 once", "4.2 / 5 · US$24 once · Fills a gap"),
        (nil, true, nil, "4.2 / 5"),
    ])
    func greenLine(competitors: [Competitor]?, fillsGap: Bool, price: String?, expected: String) {
        #expect(ScanResultCard.line(score: 4.24, price: price, competitors: competitors, fillsGap: fillsGap) == expected)
    }

    @Test func scanningLineSaysTimeSoFarAndCost() {
        #expect(ScanningLine.text(area: "Dog groomers", elapsed: 80.6, cost: "~$0.45")
                == "Scanning Dog groomers · 1:20 so far · ~$0.45 · keep the app open")
        #expect(ScanningLine.text(area: "Any area", elapsed: -3, cost: "") == "Scanning any area · 0:00 so far · keep the app open",
                "no cost yet, and a clock that's behind never shows a negative time")
    }
}

/// A scan that stopped saves nothing, so its results page must not show an older scan instead (owner, 1 Dec 2026).
@MainActor
struct ScanResultsPickTests {
    @Test func olderScanIsNeverShownForAStoppedScan() {
        let now = Date.now
        let older = Digest(day: now, summarizer: "Claude")
        older.createdAt = now.addingTimeInterval(-600)
        #expect(ScanResultsView.current([older], startedAt: now) == nil, "the latest scan stopped: show its reason instead")
        #expect(ScanResultsView.current([older], startedAt: now.addingTimeInterval(-700)) === older, "saved by the latest scan")
        #expect(ScanResultsView.current([older], startedAt: nil) === older, "no scan this session: show the newest")
        #expect(ScanResultsView.current([], startedAt: now) == nil)
    }
}
