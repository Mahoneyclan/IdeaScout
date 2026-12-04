# IdeaScout

## About the app

IdeaScout is a free iPhone and iPad app that helps you find an app idea you'd actually enjoy building yourself with an AI coding tool.

- Type an area you know and get 5 ideas in a few seconds: the problem each solves, who it's for, key features, how it could make money, how big a job it is and which tool suits it.
- With Claude, it searches the web for the closest app already out there and what real people say about the problem, with links. If nothing turns up, it says so.
- Pick features and Fix weak spots help you tweak an idea, then Plan the build gives you a first prompt to paste into your coding tool. IdeaScout doesn't build the app itself.
- It uses the AI you choose, with your own key, shows the cost before every scan and has a daily spending limit.

## Get help

Questions, problems or ideas? Email **[mahoneyclanapps+ideascout@gmail.com](mailto:mahoneyclanapps+ideascout@gmail.com)**.

If you're reporting a problem, please include:

- what you were doing and what happened
- your iPhone or iPad model and iOS version
- the app version (shown in the app's Settings or About screen, or in the App Store)
- a screenshot, if it helps

**Please note:** I'm a novice developer and make this app as a hobby, in my spare time. I'm happy to help and I read every message, but replies and fixes may take a while, and some problems may be beyond what I can fix.

## Support the app

My apps are free. I make them as a hobby, so I can't promise regular updates or new features. If an app is useful to you and you'd like to say thanks, you can shout me a coffee from the Support section in the app's Settings. It's completely optional, and the app works the same either way.

## Privacy

See the [privacy policy](PRIVACY.md).

---

# How it works (for developers)

An iPhone and iPad app (Swift, SwiftUI, SwiftData) that helps someone find an app idea they can build themselves with an AI coding tool. Inspiration comes first: a scan gives 5 ideas in seconds, and anything heavier is optional. No backend: everything runs on the device, and AI calls go straight to the provider the user chose, with their own key. [ARCHITECTURE.md](ARCHITECTURE.md) has the full map.

## What it does

- **Ideas tab** (Google-search style): the app's name, one search box, the user's saved areas (up to 4) as round tiles, **Reimagine**, **Scan all** (one scan covering every saved area) and the last few scans under **Recent**. Without a cloud AI key, the box is replaced by **Set up your AI**, and three made-up **example ideas**, marked "Example", show what a scan gives (fixed text, never saved).
- **Quick scan:** type an area and tap the magnifying glass (the cost is shown first; scanning the same area again today asks first). Step 1: one AI call writes 5 ideas: the problem, who it's for, key features, how it makes money, why it could work, size and the coding tool that suits it. They're saved at once, marked "Not checked yet". Step 2 (Claude only): a web search looks each idea up for the **closest app** (with its price if found) and **what people say**: real people's words from forums, Reddit and review sites, never an app maker's own text. A link is kept only if it's a page the search really returned. Nothing found is said plainly, and never removes an idea.
- **Plan the build:** IdeaScout doesn't build the app; it plans it. A first prompt worded for the user's coding tool (Claude Code or Cursor for iPhone and iPad apps, Lovable or Replit for web apps), then a build loop: build one slice, try it, use the fix prompt if a check fails, move to the next slice. It's planned once by the AI (the starter kit, cost shown first) and worded on the phone for free.
- **Pick features:** the idea's features, each switched on or off; a box to add your own; and optional AI suggestions to add or cut features, each accepted or skipped by the user. The picked features go into Plan the build.
- **Fix weak spots** (quick ideas): a strict AI names the idea's three weakest points in plain words, each with a suggested rewrite of that part. The user uses or skips each, and Undo puts the idea back.
- **Reimagine an app:** name an app or paste its link. Claude's web search explains it (what it does, plans, what people like and complain about, the alternatives), suggests up to 4 groups it serves badly, each backed by two different sources, then writes one idea for the group the user picks.
- **Saved:** bookmarked ideas and starred projects.
- **Settings:** About me, interest areas, what you'll build and your coding tool; under **Advanced**, the AI provider, model, key, costs and daily spending limit. The source and scan settings there belong to the older full scan (below).

The **older full scan** (read public sources such as App Store and WordPress reviews and Hacker News, group them into complaints and trends, write ideas, have a devil's advocate score them on four tests, check competitor prices on the web, cap the price at 25% of the cheapest competitor) is still in the code. It runs only when a quick scan can't (see `DigestService.quickWriter`), and ideas it checked show a score instead of "Not checked yet".

## AI providers

Claude (Anthropic), ChatGPT (OpenAI), Gemini (Google), Grok (xAI), DeepSeek, Qwen (Alibaba), GLM (Z.ai), Kimi (Moonshot AI) and MiMo (Xiaomi), each with its own key in the Keychain and consent per provider; or any other model name with its own price. Claude uses Anthropic's API; the others share one OpenAI-compatible client. Models and prices are hand-maintained in `AI/AIProviders.swift`. Only Claude can search the web, so only Claude adds the closest app and what people say, and runs Reimagine. Apple's on-device AI is free but can't write ideas. The app never switches to a different paid provider. A daily spending limit applies to all of them.

## Free, tips and privacy

- **Free**, with no trial, unlock or locked features. An optional **"Shout me a coffee"** section at the bottom of Settings offers three consumable tips (StoreKit 2). They unlock nothing, and the section hides itself when Apple can't supply them. `IdeaScout/IdeaScout.storekit` lets them be tested from Xcode without real money.
- A **welcome flow** on first launch and a **consent screen** before any data goes to a cloud AI (per provider, withdrawable in Settings).
- **Works across your iPhone and iPad:** scans, ideas, saved items, the main settings and AI spending sync through the user's own iCloud account. API keys stay on each device.
- The privacy policy is [`PRIVACY.md`](PRIVACY.md); App Store screenshots are in `store/screenshots/`.

## Reliability

- Claude replies are streamed; dropped connections, timeouts and busy-server errors are retried twice for every provider.
- Claude requests use Anthropic's server-side fallback: if the chosen Claude model declines, Anthropic may answer with another Claude model (same company, key and consent).
- Scans run only when the user asks and confirms the cost: never on opening the app or in the background.
- Quick ideas are saved before the web look-up, so a failed look-up keeps them, with a note.
- If the database can't save, the app shows a plain message instead of failing silently.

## Secrets and configuration

See [SECURITY.md](SECURITY.md) for what data the app holds, how it's protected and the remaining risks.

API keys are **never** stored in source. Each AI provider's key is entered by the user in the app (Settings → Advanced → AI & costs, or the welcome screens) and saved in the device Keychain.

**No configuration file is required to build.** The project has no `.xcconfig` keys today. If one is ever needed (for example a signing override), put it in an untracked `*.xcconfig` file: `.gitignore` already excludes `*.xcconfig` and `.env`. Never commit key values.

## Building

Requirements: Xcode 27+, iOS 26+, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate        # creates IdeaScout.xcodeproj from project.yml (the project file isn't committed)
open IdeaScout.xcodeproj
```

Set your own signing team in `project.yml` (`DEVELOPMENT_TEAM`) if you aren't the original author, then build to a device. Running from Xcode uses `IdeaScout/IdeaScout.storekit`, so the tips can be tested without real purchases. Without it (or before the products exist in App Store Connect) the Support section simply doesn't appear.

## Tests

Swift Testing tests in `IdeaScoutTests/` (shared stand-ins in `TestSupport.swift`; no network calls; recorded samples of each AI reply format). They cover the quick scan and its web look-up check, the example ideas, Plan the build, Pick features, Fix weak spots, Reimagine, the Claude and OpenAI-style clients with streaming and retries, the provider and model list, costs and the daily limit, interest areas, consent, iCloud housekeeping, the tips, and the older full scan's rules.

**Screen (UI) tests** in `IdeaScoutUITests/` are kept to three, run before a release: first launch with consent; the main action (a scan shows its ideas, and a second scan of the same area asks first); and "Delete all my data". `ScreenshotTests` takes the App Store screenshots and runs only when asked (`TEST_RUNNER_IDEASCOUT_SCREENSHOTS=1`). They run the app in a sealed test mode (`IdeaScout/Support/TestMode.swift`, Debug builds only) with an in-memory database, a separate settings store and Keychain area and a scripted AI, so they never touch real data, the network or AI costs. Keep the device unlocked while they run.

Run them in Xcode with ⌘U, or on a connected iPhone or iPad:

```sh
xcodebuild -project IdeaScout.xcodeproj -scheme IdeaScout -destination 'id=<device-id>' build-for-testing
xcodebuild -project IdeaScout.xcodeproj -scheme IdeaScout -destination 'id=<device-id>' test-without-building
```

(The iOS simulator on the development Mac has hung in the past; since 31 Oct 2026 the shared "iPhone 17" simulator and the iPad Pro 13-inch simulator have worked. Use a physical device if a simulator run hangs.)

## Project layout

```
IdeaScout/
  App/        IdeaScoutApp (entry point), DigestService (runs a scan) and its extensions: +Quick (the quick scan),
              +StarterKit, +Features, +WeakSpots, +Undercut (Reimagine), +Housekeeping (delete all, starring); the older
              full scan's steps (+Steps, +Selection, +Ideas, +PriceCheck, +Targets); LiveRefresh (scan progress);
              SyncHousekeeping (merging iCloud copies)
  AI/         QuickIdeas (ideas and the web look-up's check), ClaudeClient, ClaudeWebSearch, OpenAICompatibleClient,
              LLMRetry, AIProviders (providers, models, prices), StarterKit, StarterKitPrompts, BuildLoop, FeaturePicker,
              WeakSpots, Reimagine, Undercut; the older full scan's engine (Prompts, LLMSummarizer, ThemeBuilder,
              KillerEngine, FiveTests, PaybackSums, PriceCheck, TargetFinder, AppleSummarizer, KeywordSummarizer)
  Sources/    Public source readers for the older full scan
  Models/     SwiftData models (Digest, Theme, Item, Idea, KillerIdea) and value types
  Store/      TipStore (optional tips)
  Support/    AppSettings (+Costs), InterestAreas, ExampleIdeas, Keychain, UsageTracker, CloudSync, Persistence,
              ReimagineStore, SecureClipboard, TestMode (Debug builds only)
  Views/      SwiftUI screens
  PrivacyInfo.xcprivacy, IdeaScout.storekit (test only, not shipped)
IdeaScoutTests/    Unit tests (Swift Testing)
IdeaScoutUITests/  Screen tests and the screenshot test (XCUITest)
PRIVACY.md, ARCHITECTURE.md, SECURITY.md
store/        App Store screenshots
project.yml   XcodeGen project definition
```

## Status and open items

Version 1.0, build 8: all 273 unit tests and the screen tests pass, with no compiler warnings.

Still to do:
- **"More like this":** 5 more ideas in the same direction as one you like.
- **Web look-up for ChatGPT**, so the closest app and what people say aren't Claude-only.
- **Check this idea:** an optional, labelled check of one quick idea.
- **Model list upkeep:** models and prices are hand-maintained in `AI/AIProviders.swift`.

## Licence

© 2026 Mahoneyclan. This is free software, released under the [GNU General Public License v3.0](LICENSE)
(GPL-3.0). You may share and change it under that licence; it comes with no warranty.
