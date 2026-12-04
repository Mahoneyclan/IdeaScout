# IdeaScout architecture

A plain-language map of how the app fits together. File names are in `IdeaScout/`.

## What the app does
The user types an area (or taps a saved one) on the Ideas tab and confirms the cost. A **quick scan** then:
1. asks the user's chosen AI for **5 ideas** for that area in one call, and saves them at once, marked "Not checked yet";
2. with Claude only, runs a **web look-up**: a web search for each idea's closest app and what real people say about
   the problem, then a cheap call that formats the findings. A link is kept only if it's a page the search returned.

From an idea, the user can **Pick features** (keep, cut, add their own, or take AI suggestions), **Fix weak spots**
(an AI names three weak points with rewrites the user uses or skips) and **Plan the build** (a plan, a first prompt
and a build loop to paste into their coding tool; the app doesn't build anything itself). Reimagine an app
starts from an existing app instead of an area.

There is **no server**. Everything runs on the iPhone or iPad; AI calls go directly from the device to the provider the
user chose, with the user's own API key.

The **older full scan** (read public sources, group them into complaints and trends, write ideas, a devil's advocate,
a web price check and a 25% price cap) is still in the code and its tests. It runs only when a quick scan can't
(`DigestService.quickWriter` returns `nil`), and its ideas are "checked" and show a score.

## Screens
| Tab / screen | File | What it shows |
|---|---|---|
| **Ideas** (first tab) | `Views/IdeasHomeView.swift` | The search box (or **Set up your AI** and the example ideas, `ExampleIdeaViews.swift`), area tiles, Reimagine, Scan all, Recent |
| Scan results | `Views/ScanResultViews.swift`, `RefreshViews.swift`, `LiveRefreshView.swift` | The scan's progress, its ideas as result cards (`QuickIdeaViews.swift` for the look-up's labels), "How it went" |
| Idea | `Views/KillerIdeaDetailView.swift` | A quick idea's details and what the web look-up found, or a checked idea's tests and evidence; Pick features, Fix weak spots, Plan the build, Dismiss |
| Plan the build | `Views/StarterKitView.swift` | The first prompt, the build loop (`AI/BuildLoop.swift`), the next slices' prompts |
| Pick features / Fix weak spots | `Views/PickFeaturesView.swift`, `FixWeakSpotsView.swift` | Switches, your own features and AI suggestions; weak points with Use, Skip and Undo |
| Reimagine an app | `Views/UndercutView.swift`, `ReimagineSteps.swift` | The three steps, each shown when ready |
| All scans / a scan's day | `Views/RootView.swift`, `DayView.swift` | Earlier scans; a scan's ideas, complaints and trends |
| **Saved** | `Views/IdeasView.swift` | Bookmarked ideas, then starred projects |
| **Settings** | `Views/SettingsView.swift`, `InterestAreaViews.swift`, `AdvancedSettingsViews.swift`, `SettingsControls.swift` | About me, interest areas, what you'll build and the coding tool; Advanced: AI and costs, and the older scan's sources and ranking |
| Welcome / consent | `Views/WelcomeView.swift` | First launch, guided AI key setup, consent per cloud provider |
| Support / About | `Views/StoreViews.swift`, `Views/AboutView.swift` | Optional tips; version, privacy, Delete all my data |

**iPhone and iPad:** one universal app with the same screens. iPhone is portrait-only; iPad supports every
orientation, Split View, Slide Over and Stage Manager. `Views/ReadableWidth.swift` keeps wide windows readable
(`readableList()` caps content at a 700-point column; bottom buttons at 480 points). On iPad the tabs can show as a
sidebar.

## Data model (`Models/StoredModels.swift` and `Models/KillerIdea.swift`, SwiftData; value types in `Models/Values.swift`)
```
Digest (one per day) ──owns──▶ Theme (trend, pain cluster or "Other projects") ──owns──▶ Item (post, review, contract…)
Idea        – a starred Item, copied so it outlives the digest (Saved projects)
KillerIdea  – an idea: a quick idea (checked = false, its details in quickJSON) or one the older scan checked
```
- A quick idea stores a `QuickIdeas.Idea` as JSON in `quickJSON` (its property names are stored too), with `checked` false, its `area` and the scan it came from. The example ideas (`Support/ExampleIdeas.swift`) are fixed text and never stored. Picked features are saved in `shapeJSON` (`FeaturePicker.Picks`) and the last weak-spot check in `improvementJSON` (`WeakSpots.Run`, with the idea before the first fix, for Undo); both fields held the older Shape and Improve runs, which no longer read.
- Deleting or replacing a Digest deletes its Themes and their Items (cascade). Idea and KillerIdea are independent and survive.
- A KillerIdea can hold one starter kit: `starterKitJSON` (a `StarterKit` as JSON, whose property names are stored too), `starterKitMadeAt` and `starterKitModel`. The chosen coding tool is the setting `starterKit.tool`.
- The principles (owner, 11 Nov 2026; four since 16 Nov, when the half-price test was replaced by a 25% price cap) are worked out in code by `AI/FiveTests.swift` from the devil's advocate's scores and the idea's prices. `FiveTests.capped` lowers a price above 25% of the cheapest paid competitor's plan; `KillerEngine.Result.price` applies it after the web price check; `KillerEngine.swift` holds the types and rules, `KillerEngine+Prompts.swift` the instructions, schemas and parsers. A KillerIdea judged on them has `engineVersion` 1 and stores `oneJob`, `keepFeatures`, `leaveOutFeatures`, `monthlyPrice`, `fillsGap`, `competitorsJSON` (`Competitor` as JSON), `buildDays`, `likelyCustomers`, `builderToolRaw`, `followRisk`, `copyRisk` and `keepPaying` (all stored names are permanent). Older ideas have `engineVersion` 0 and keep the older weighted score. The principles are shown by `Views/PrinciplesViews.swift`. The payback test runs a first year of sales in `AI/PaybackSums.swift` from the idea's `salesPlanJSON` (a `SalesPlan`: one-off or subscription, the reason, running cost per customer, other yearly costs, monthly churn; stored names are permanent) and `appTypeRaw`; ideas without a plan keep the older build-cost-only payback until a scan proposes them again. The devil's advocate's prompt and parser are in `KillerEngine+Critique.swift`.
- A KillerIdea records every day it was proposed (`daysSeen`), so History can show each day's ideas. Dismissing hides it (it returns only with new evidence, flagged `backWithNewEvidence`); saving bookmarks it. Ranking uses the killer score alone, with no bonus for returning.
- Settings live in UserDefaults (`Support/AppSettings.swift`); API keys live in the Keychain (`Support/Keychain.swift`); the cost ledger is JSON in UserDefaults (`Support/UsageTracker.swift`).

## Services
| Service | File | Role |
|---|---|---|
| `DigestService` | `App/DigestService.swift` and its extensions | Runs scans and the paid actions on an idea, saves results |
| Quick scan | `App/DigestService+Quick.swift`, `AI/QuickIdeas.swift` | The 5 ideas, the web look-up and its one check (`QuickIdeas.linkKey`) |
| Web search | `AI/ClaudeWebSearch.swift` | Claude's server-side web search tool; returns the text and the pages it really visited |
| AI clients | `AI/ClaudeClient.swift`, `AI/OpenAICompatibleClient.swift`, `AI/LLMRetry.swift` | Claude (streamed) and every other provider; shared retries |
| Model per step | `AI/ScanStep.swift`, `AppSettings.stepClient` | Claude's "Mixed": Haiku reads and searches, Sonnet writes, Opus judges |
| Provider catalogue | `AI/AIProviders.swift` | Providers, models, prices, countries, API details |
| Plan the build, Pick features, Fix weak spots | `AI/StarterKit.swift`, `BuildLoop.swift`, `FeaturePicker.swift`, `WeakSpots.swift` | The rules, prompts and parsers; the paid calls are in the matching `DigestService+` files |
| `TipStore` | `Store/TipStore.swift` | Optional consumable tips (StoreKit 2); the app is free |
| `UsageTracker` | `Support/UsageTracker.swift` | Cost per call, daily limit |

## How data flows in one quick scan
```
Trigger: the user scans an area and confirms the cost (never automatic or in the background)
   │
   ▼
Daily spending limit checked ─▶ one call on the writing model: 5 ideas (QuickIdeas.parse: at most 5, no repeats or
ideas already shown, unknown sizes and tools dropped, links stripped)
   │
   ▼
Save the ideas and the scan at once (today's earlier scan of the same area is replaced)
   │
   ▼
Claude only: web search (up to QuickIdeas.lookUpSearches searches) ─▶ a cheap format call ─▶ QuickIdeas.addLookUp keeps a
closest app or a voice only if its link is a page the search returned; every idea is marked as looked up
   │   other providers: skipped ("only Claude can search the web"); failure: ideas kept, with a note
   ▼
Screens update automatically (SwiftData @Query)
```

The older full scan's flow (sources ─▶ trends and complaints ─▶ ideas ─▶ devil's advocate ─▶ web price check ─▶ 25% cap)
is in `DigestService+Steps.swift` and `KillerEngine.swift`.

**Reimagine an app** (on demand, Claude only; rebuilt in steps 16 Nov 2026; first built as "Undercut an app", so the code keeps
`Undercut`, `DigestService+Undercut`, `UndercutView` and the stored `KillerIdea.undercutApp`): the app's name (and, for an App Store
link, its id and store country) is read from the link on the phone ─▶ **step 1** `reimagineResearch`: web search on Haiku 5.5 (up to 7
searches, Apple's and Replit's sites blocked), then a format call into a `Reimagine.Profile`, kept only with returned links; plus the
app's 1–2 star reviews from Apple's public review feed (`Dependencies.httpGet`) and the user's note as a "My pain points" item ─▶ a
`Reimagine.Run` saved on the device by `ReimagineStore` (JSON in Application Support, last 10, removed by "Delete all my data") ─▶
**step 2** `reimagineDirections`: one writing-model call; `Reimagine.parseDirections` keeps directions backed by two different pages
of demand evidence ─▶ **step 3** `reimagineBuild`: a 3-search web check of the chosen group (`Undercut.parse`), one idea with
`Reimagine.ideaInstructions` (sharing `KillerEngine.ideaFields` and `candidateSchema`), the devil's advocate, the price check and the
25% cap ─▶ `saveReimagined` merges it (a backed idea at once, a rejected one only on "Save anyway"). Screens: `UndercutView`,
`ReimagineSteps`.

## Key rules and why
- **Inspiration first:** a scan gives ideas in seconds; checking is light and never hides an idea. Nothing found is said plainly.
- **Only real links:** the web look-up's one check is that a link is a page the search returned. "What people say" must be real people's words, not an app maker's or store's text.
- **Never a paid fallback:** if the chosen provider isn't usable, the app doesn't switch to another paid provider. (Claude requests allow Anthropic's own server-side fallback to another Claude model; see SECURITY.md.)
- **Consent first:** no personal data goes to a cloud provider until the user agrees for that provider.
- **Save early:** ideas are saved before the look-up, so a failure or iOS ending the app can't lose them.
- **Daily spending limit:** checked before every paid call; every scan shows its cost first.

## Testing seams
- `DigestService.Dependencies` holds everything a refresh needs from outside (sources, AI, spending limit, consent, topics). The app uses `.live`; unit tests pass stand-ins, so the whole refresh runs offline in `RefreshRoutineTests`.
- `TestMode` (Debug builds only) seals the app for UI tests: in-memory database, separate UserDefaults suite (`AppSettings.defaults`, also applied to `@AppStorage` via `.defaultAppStorage`), separate Keychain service, fake sources and a scripted AI.

## Threading
`DigestService` and `StoreManager` are `@MainActor` and `@Observable` (they drive the UI and use the main SwiftData context; views read them with `@Environment`). Network and AI work is `async` and awaited, so the UI stays responsive. Pure helpers that tests call are marked `nonisolated`.

## iCloud sync (12 Nov 2026)
- The database syncs through SwiftData's CloudKit support to the user's private iCloud database (`IdeaScoutApp.openDatabase`; falls back to device-only, with a note in About & privacy, if iCloud can't be opened). iCloud needs every stored field to have a default, relationships to be optional (`Digest.themes`, `Theme.items`: read through `themeList`, `itemList`) and no unique fields.
- Because iCloud can't enforce "one per key", `SyncHousekeeping` merges copies of the same idea, starred project or day's scan at launch, when the app returns, and when changes arrive.
- `CloudSync` uses iCloud key-value storage for the shared settings, each device's recent AI spending (added together for the daily limit). API keys and consents never sync. Tests never touch iCloud.
