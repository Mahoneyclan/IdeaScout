// StarterKitView.swift
// "Plan the build" for one idea (owner, 29 Nov 2026: "shape the initial prompt/loop"; renamed from "Start building" on
// 4 Dec 2026, because the app plans the build and gives prompts, it doesn't build): make the build plan (the
// starter kit; cost shown first), then the first slice, the build loop with its fix and next-slice prompts, and the
// plan itself. The first prompt is worded for the coding tool chosen in Settings. Making it again asks first, because
// it's another paid AI request.

import SwiftUI
import SwiftData

/// Shows or makes the idea's build plan (its starter kit).
struct StarterKitView: View {
    @Bindable var idea: KillerIdea
    @Environment(DigestService.self) private var service
    @AppStorage(AppSettings.Keys.starterKitTool) private var toolRaw = BuilderTool.claudeCode.rawValue
    @AppStorage(AppSettings.Keys.appType) private var appTypeRaw = ""
    @AppStorage(AppSettings.Keys.dailyCap) private var dailyCap = AppSettings.defaultDailyCap
    /// Estimated cost of one kit; `nil` when no paid cloud AI is set up. Read when the screen appears.
    @State private var cost: Double?
    /// The last error: a plain message and any technical detail.
    @State private var failure: (message: String, details: String?)?
    /// Shows the "Make it again?" confirmation.
    @State private var confirmAgain = false

    private var choice: (appType: BuilderTool.AppType, tool: BuilderTool) {
        AppSettings.choice(toolRaw: toolRaw, appTypeRaw: appTypeRaw)
    }
    private var tool: BuilderTool { choice.tool }
    private var isMaking: Bool { service.makingStarterKitFor == idea.key }
    private var costText: String { cost.map { " · " + AppSettings.approximateCostText($0) } ?? "" }

    var body: some View {
        Form {
            if let kit = idea.starterKit {
                Section {
                    LabeledContent("Worded for", value: "\(tool.label) · \(choice.appType.label)")
                } footer: {
                    Text("Change what you'll build, or the tool, in Settings. A plan made for another kind of app may need "
                         + "making again.")
                }
                loopSections(kit)
                kitSections(kit)
                Section {
                    makeButton(title: "Make it again")
                } footer: {
                    Text(madeText)
                }
            } else {
                Section {
                    Text("One AI request plans the first version of \(idea.title): a short spec, the screens, the data it "
                         + "stores, a cheap stack for one person and what to leave out. Then you get the first prompt for "
                         + "your AI coding tool and a loop to build it one small slice at a time.")
                    makeButton(title: "Make build plan")
                } footer: {
                    Text(cost == nil
                         ? "Build plans need a cloud AI with its API key. See Settings → Advanced → AI & costs."
                         : "The cost is an upper guide and counts towards your daily AI spending limit.")
                }
            }
            if let failure {
                Section {
                    Label(failure.message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    if let details = failure.details { ErrorDetailsDisclosure(details: details) }
                }
            }
        }
        .readableList()
        .safeAreaInset(edge: .bottom) {
            if let kit = idea.starterKit {
                let prompt = StarterKitPrompts.shareText(kit, title: idea.title, tool: tool)
                VStack(spacing: 6) {
                    // Share, not the app's own Copy: that is this-device-only, so it can't reach the Mac where most
                    // coding tools run; the Share sheet's Copy, AirDrop and Notes can (owner, 30 Nov 2026).
                    shareButton("Share first prompt", text: prompt)
                        .buttonStyle(.borderedProminent)
                    Text("Use Copy, AirDrop or Notes to get it to \(tool.label), then paste it in.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: Layout.buttonWidth)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
        .confirmationDialog("Make the build plan again?", isPresented: $confirmAgain, titleVisibility: .visible) {
            Button("Make it again" + costText) { make() }
        } message: {
            Text(repeatMessage)
        }
        .onAppear { cost = AppSettings.starterKitCost() }
        .navigationTitle("Plan the build")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The make button, or progress while the kit is being made.
    @ViewBuilder private func makeButton(title: String) -> some View {
        if isMaking {
            HStack(spacing: 12) {
                ProgressView()
                Text("Making your build plan… this can take a minute.")
            }
            .frame(minHeight: 44)
        } else {
            Button {
                // Money: a repeat paid request asks first, like a second refresh does.
                if idea.starterKit != nil && cost != nil { confirmAgain = true } else { make() }
            } label: {
                Label(title + costText, systemImage: "hammer")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(service.makingStarterKitFor != nil)
        }
    }

    /// A Share button for one prompt. The prompts hold no keys or About me, so the Share sheet's normal Copy is fine.
    private func shareButton(_ title: String, text: String) -> some View {
        ShareLink(item: text, subject: Text(idea.title)) {
            Label(title, systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    /// The first slice, the build loop with its fix prompt, and the next slices with their prompts.
    @ViewBuilder private func loopSections(_ kit: StarterKit) -> some View {
        Section("Build this first") {
            Text(kit.firstSlice)
            ForEach(Array(kit.doneWhen.enumerated()), id: \.offset) { _, text in Label(text, systemImage: "checkmark.circle") }
        }
        Section {
            ForEach(Array(BuildLoop.steps(tool, choice.appType).enumerated()), id: \.offset) { index, step in
                Label(step, systemImage: "\(index + 1).circle")
            }
            shareButton("Share fix prompt", text: BuildLoop.fixPrompt(choice.appType))
                .buttonStyle(.bordered)
        } header: {
            Text("Your build loop")
        } footer: {
            Text("After pasting the fix prompt, describe what happened in your own words.")
        }
        if let next = kit.nextSlices, !next.isEmpty {
            Section("Next slices") {
                ForEach(Array(next.enumerated()), id: \.offset) { index, slice in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(index + 2). \(slice)")
                        shareButton("Share prompt for slice \(index + 2)",
                                    text: BuildLoop.nextSlicePrompt(slice, appType: choice.appType))
                            .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    /// The plan's contents, as plain text.
    @ViewBuilder private func kitSections(_ kit: StarterKit) -> some View {
        Section("What it is") { Text(kit.spec) }
        Section("Screens") {
            ForEach(Array(kit.screens.enumerated()), id: \.offset) { _, screen in
                VStack(alignment: .leading, spacing: 4) {
                    Text(screen.name).font(.subheadline.bold())
                    Text(screen.purpose)
                }
            }
        }
        Section("Data it stores") {
            ForEach(Array(kit.dataModel.enumerated()), id: \.offset) { _, entity in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entity.name).font(.subheadline.bold())
                    Text(entity.fields.joined(separator: ", "))
                    if !entity.notes.isEmpty { Text(entity.notes).foregroundStyle(.secondary) }
                }
            }
        }
        Section {
            ForEach(Array(kit.stack.enumerated()), id: \.offset) { _, part in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(part.part): \(part.choice)").font(.subheadline.bold())
                    if !part.why.isEmpty { Text(part.why) }
                }
            }
        } header: {
            Text("Tools to use")
        } footer: {
            if !kit.monthlyCost.isEmpty { Text("Running cost: \(kit.monthlyCost)") }
        }
        if !kit.leaveOut.isEmpty {
            Section("Leave out of the first version") {
                ForEach(Array(kit.leaveOut.enumerated()), id: \.offset) { _, text in Label(text, systemImage: "minus.circle") }
            }
        }
        if !kit.projectRules.isEmpty {
            Section("Rules for your AI coding tool") {
                ForEach(Array(kit.projectRules.enumerated()), id: \.offset) { _, text in Text(text) }
            }
        }
    }

    /// When and with which model the kit was made.
    private var madeText: String {
        let date = idea.starterKitMadeAt.map { " on " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
        let model = idea.starterKitModel.isEmpty ? "" : " with \(idea.starterKitModel)"
        return "Made\(date)\(model). Making it again replaces this plan."
    }

    /// The repeat request's cost and today's spending against the daily limit.
    private var repeatMessage: String {
        let spent = UsageTracker.summary().today.cost.formatted(.currency(code: "USD"))
        let limit = dailyCap > 0 ? " of \(dailyCap.formatted(.currency(code: "USD")))" : ""
        let price = cost.map { " (\(AppSettings.approximateCostText($0)))" } ?? ""
        return "This makes another paid AI request\(price) and replaces the current plan. Spent today: \(spent)\(limit)."
    }

    /// Makes the kit; errors show on screen. Runs in its own task, so leaving the screen doesn't waste a paid call.
    private func make() {
        failure = nil
        Task {
            do {
                try await service.makeStarterKit(for: idea)
            } catch {
                guard !DigestService.isCancellation(error) else { return }
                let described = DigestWarning.describe(error)
                failure = (described.message, described.details)
            }
        }
    }
}
