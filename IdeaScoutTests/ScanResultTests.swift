// ScanResultTests.swift
// The results page's wording (plan `docs/plans/google-style-ideas.md`, stage G2): the green line under each idea and
// the scanning line that says a scan takes minutes and costs money.

import Testing
@testable import IdeaScout

struct ScanResultTests {
    @Test(arguments: [
        (IdeaKindTag.Kind?.some(.undercuts("Undercuts Gingr ($100/mo)")), "$9 a month", "4.2 / 5 · $9 a month · Undercuts Gingr ($100/mo)"),
        (.some(.fillsGap), "$24 once", "4.2 / 5 · $24 once · Fills a gap"),
        (.some(.noneNamed), nil, "4.2 / 5"),
        (nil, nil, "4.2 / 5"),
    ])
    func greenLine(kind: IdeaKindTag.Kind?, price: String?, expected: String) {
        #expect(ScanResultCard.line(score: 4.24, price: price, kind: kind) == expected)
    }

    @Test func scanningLineSaysTimeSoFarAndCost() {
        #expect(ScanningLine.text(area: "Dog groomers", elapsed: 80.6, cost: "~$0.45")
                == "Scanning Dog groomers · 1:20 so far · ~$0.45 · keep the app open")
        #expect(ScanningLine.text(area: "Any area", elapsed: -3, cost: "") == "Scanning any area · 0:00 so far · keep the app open",
                "no cost yet, and a clock that's behind never shows a negative time")
    }
}
