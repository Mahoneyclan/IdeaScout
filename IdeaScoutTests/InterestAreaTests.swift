// InterestAreaTests.swift
// The saved interest areas (up to 4; owner, 29 Nov 2026): how they're read from settings, and how a scan's area
// is matched (scans saved before areas existed count as the first area's), and which ideas the Ideas tab shows for
// a scan or an area filter (flow review, 29 Nov 2026).

import Foundation
import Testing
@testable import IdeaScout

struct InterestAreaTests {
    @Test(arguments: [
        ("Bookkeeping", "", ["Bookkeeping"]),
        ("  Bookkeeping ", "Dog groomers\n\n  Cafés  ", ["Bookkeeping", "Dog groomers", "Cafés"]),
        ("", "Dog groomers", ["Dog groomers"]),
        ("Bookkeeping", "bookkeeping\nDog groomers", ["Bookkeeping", "Dog groomers"]),
        ("A", "B\nC\nD\nE", ["A", "B", "C", "D"]),
        ("", "", []),
    ])
    func savedAreasAreTrimmedWithoutRepeatsAndAtMostFour(first: String, extra: String, expected: [String]) {
        #expect(AppSettings.areas(first: first, extra: extra) == expected)
    }

    @Test func olderScansCountAsTheFirstArea() {
        #expect(AppSettings.areaKey("", firstArea: " Bookkeeping") == "bookkeeping")
        #expect(AppSettings.areaKey("Dog Groomers ", firstArea: "Bookkeeping") == "dog groomers")
        #expect(AppSettings.areaName("", firstArea: "") == "Any area")
        #expect(AppSettings.areaName("", firstArea: "Bookkeeping") == "Bookkeeping")
    }

    @Test(arguments: [
        ("Dog groomers", "", "", ("Dog groomers", "") as (String, String)?),
        ("Cafés", "Bookkeeping", "", ("Bookkeeping", "Cafés")),
        ("Cafés", "Bookkeeping", "Dog groomers\n", ("Bookkeeping", "Dog groomers\nCafés")),
        (" bookkeeping ", "Bookkeeping", "", nil),
        ("   ", "Bookkeeping", "", nil),
        ("E", "A", "B\nC\nD", nil),
        ("Dog groomers + Cafés", "Bookkeeping", "", nil),
    ])
    func savingATypedAreaAddsItOnceWhileThereIsRoom(area: String, first: String, extra: String, expected: (String, String)?) {
        let added = AppSettings.adding(area, first: first, extra: extra)
        #expect(added?.first == expected?.0 && added?.extra == expected?.1)
    }

    @Test func aScanShowsOnlyItsAreasIdeasFromItsDayWithNewOnesMarked() {
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let earlier = day.addingTimeInterval(-3 * 24 * 60 * 60)
        let scan = Digest(day: day, summarizer: "Claude")
        scan.area = "Dog groomers"
        func idea(_ key: String, area: String, first: Date, last: Date, reimagine: Bool = false) -> KillerIdea {
            let idea = KillerIdea(key: key, title: key)
            idea.area = area; idea.firstSeen = first; idea.lastSeen = last
            if reimagine { idea.undercutApp = "Some app" }
            return idea
        }
        let fresh = idea("fresh", area: "dog groomers ", first: day, last: day)
        let back = idea("back", area: "Dog groomers", first: earlier, last: day)
        let ideas = [fresh, back,
                     idea("other area", area: "Cafés", first: day, last: day),
                     idea("old day", area: "Dog groomers", first: earlier, last: earlier),
                     idea("reimagined", area: "Dog groomers", first: day, last: day, reimagine: true)]
        #expect(Set(KillerIdea.proposed(by: scan, in: ideas, firstArea: "Bookkeeping").map(\.key)) == ["fresh", "back"])
        #expect(fresh.isNew(in: scan) && !back.isNew(in: scan))
    }

    @Test func areaFiltersListEachAreaOnceAndOlderIdeasUnderTheFirst() {
        func idea(_ key: String, _ area: String) -> KillerIdea {
            let idea = KillerIdea(key: key, title: key); idea.area = area; return idea
        }
        let reimagined = idea("r", "")
        reimagined.undercutApp = "Some app"
        let ideas = [idea("a", "Cafés"), idea("b", ""), idea("c", "cafés"), idea("d", "Bookkeeping"), reimagined]
        let filters = KillerIdea.areaFilters(ideas, firstArea: "Bookkeeping")
        #expect(filters.map(\.name) == ["Cafés", "Bookkeeping"])
        #expect(KillerIdea.inArea("bookkeeping", ideas, firstArea: "Bookkeeping").map(\.key) == ["b", "d"])
        #expect(KillerIdea.inArea(nil, ideas, firstArea: "Bookkeeping").count == 5, "All includes Reimagine ideas")
    }

    /// Removing the first area blanks box 1 (older scans count as the first area's); others just go.
    @Test func removingAnAreaKeepsTheRestInPlace() {
        #expect(AppSettings.removing("cafés", first: "Bookkeeping", extra: "Dog groomers\nCafés") == ("Bookkeeping", "Dog groomers"))
        #expect(AppSettings.removing(" bookkeeping", first: "Bookkeeping", extra: "Dog groomers") == ("", "Dog groomers"))
        #expect(AppSettings.areas(first: "", extra: "Dog groomers") == ["Dog groomers"])
    }

    @Test func scanAllIsOneAreaThatIsSearchedPerPart() {
        let combined = AppSettings.combinedArea(["Dog groomers", "Cafés"])
        #expect(combined == "Dog groomers + Cafés")
        #expect(AppSettings.areaParts(combined) == ["Dog groomers", "Cafés"])
        #expect(AppSettings.areaParts(" Bookkeeping ") == ["Bookkeeping"] && AppSettings.areaParts("  ").isEmpty)
    }

    /// Money: a tap on one of my areas scans at once, but never twice in a day without asking.
    @Test(arguments: [(false, false, false), (false, true, true), (true, false, true), (true, true, true)])
    func areaTapsScanAtOnceButRepeatsAskFirst(askFirst: Bool, scannedToday: Bool, popUp: Bool) {
        #expect(PullToRefresh.showsPopUp(askFirst: askFirst, scannedToday: scannedToday) == popUp)
    }

    @Test func scanPopUpTitleNamesTheArea() {
        #expect(PullToRefresh.title(area: "Dog groomers", again: false) == "Scan Dog groomers?")
        #expect(PullToRefresh.title(area: "Any area", again: true) == "Scan any area again today?")
    }

    /// The classic scan keeps only items about the area: the user's own pain points, the area search, and items that
    /// mention the area's words (plurals and "-ing" forms count).
    @Test func classicScanKeepsOnlyItemsAboutTheArea() {
        func item(_ key: String, _ kind: SourceKind, _ title: String) -> FetchedItem {
            FetchedItem(key: key, source: kind, title: title, detail: "", url: URL(string: "https://example.com/\(key)")!,
                        score: 0, postedAt: .now)
        }
        let items = [item("a", .appReviews, "Booking app for dog groomers crashes"), item("b", .github, "Rust compiler plugin"),
                     item("c", .fieldNotes, "My own note"), item("d", .areaDiscussion, "Ask HN: salon software?"),
                     item("e", .painPoints, "Too expensive for one groomer")]
        #expect(AreaFocus.aboutArea(items, area: "Dog groomers").map(\.key) == ["a", "c", "d", "e"])
        #expect(AreaFocus.aboutArea(items, area: " ").count == 5, "a blank area keeps everything")
    }
}
