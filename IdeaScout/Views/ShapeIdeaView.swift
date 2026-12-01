// ShapeIdeaView.swift
// "Shape this idea": the idea's spec now, each finished round (what was suggested, what the critic kept and why), and
// the button for the next round with its cost. The owner starts every round (29 Nov 2026: "You approve each round").
// The shaped spec feeds "Start building".

import SwiftUI

struct ShapeIdeaView: View {
    @Bindable var idea: KillerIdea
    @Environment(DigestService.self) private var service
    /// Estimated cost of one round; `nil` when no paid cloud AI is set up. Read when the screen appears.
    @State private var cost: Double?
    @State private var failure: (message: String, details: String?)?
    @State private var confirmRestart = false

    private var run: IdeaShaper.Run { idea.shapeRun ?? IdeaShaper.Run(start: IdeaShaper.start(idea)) }
    private var isShaping: Bool { service.shapingIdea == idea.key }

    var body: some View {
        let run = run
        Form {
            Section {
                Text("Up to three short rounds: the core flow, then edge cases and errors, then what to cut. In each, one "
                     + "AI suggests changes and a separate, strict critic keeps only those worth their complexity. You "
                     + "start each round.")
            }
            specSections(run.spec)
            ForEach(Array(run.rounds.enumerated()), id: \.offset) { index, round in roundSection(round, number: index + 1) }
            actionSection(run)
            if let failure {
                Section {
                    Label(failure.message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    if let details = failure.details { ErrorDetailsDisclosure(details: details) }
                }
            }
        }
        .readableList()
        .onAppear { cost = AppSettings.shapeRoundCost() }
        .confirmationDialog("Start shaping again?", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("Start again", role: .destructive) { service.restartShaping(idea) }
        } message: {
            Text("This clears the rounds so far. The idea itself doesn't change.")
        }
        .navigationTitle("Shape this idea")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The spec as it stands.
    @ViewBuilder private func specSections(_ spec: IdeaShaper.Spec) -> some View {
        Section("The idea now") {
            LabeledContent("For", value: spec.user)
            LabeledContent("One job", value: spec.oneJob)
        }
        Section("What it does") {
            if spec.features.isEmpty { Text("No features listed yet.").foregroundStyle(.secondary) }
            ForEach(Array(spec.features.enumerated()), id: \.offset) { _, text in Label(text, systemImage: "checkmark.circle") }
        }
        if !spec.edgeCases.isEmpty {
            Section("Edge cases it handles") {
                ForEach(Array(spec.edgeCases.enumerated()), id: \.offset) { _, text in Label(text, systemImage: "exclamationmark.circle") }
            }
        }
        if !spec.leftOut.isEmpty {
            Section("Left out on purpose") {
                ForEach(Array(spec.leftOut.enumerated()), id: \.offset) { _, text in Label(text, systemImage: "minus.circle") }
            }
        }
    }

    /// One finished round: each suggestion, kept or not, with the critic's reason. Kept and not kept differ by
    /// symbol and words, not colour alone.
    private func roundSection(_ round: IdeaShaper.Round, number: Int) -> some View {
        Section {
            ForEach(Array(zip(round.changes, round.verdicts).enumerated()), id: \.offset) { _, pair in
                let kept = IdeaShaper.isKept(pair.1)
                VStack(alignment: .leading, spacing: 4) {
                    Label((kept ? "Kept: " : "Not kept: ") + pair.0.text, systemImage: kept ? "checkmark.seal" : "xmark.circle")
                        .foregroundStyle(kept ? .primary : .secondary)
                    Text("Critic: \(pair.1.reason) (value \(pair.1.value)/5, complexity \(pair.1.complexity)/5)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Round \(number): \(round.lens.label)")
        } footer: {
            Text(round.kept == 0 ? "Nothing was kept." : "\(round.kept) change\(round.kept == 1 ? "" : "s") kept.")
        }
    }

    /// The next round's button with its cost, progress while it runs, or what to do when shaping is done.
    @ViewBuilder private func actionSection(_ run: IdeaShaper.Run) -> some View {
        Section {
            if isShaping {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(service.shapeStep.isEmpty ? "Shaping…" : service.shapeStep)
                }
                .frame(minHeight: 44)
            } else if let lens = run.nextLens {
                Button { shape() } label: {
                    Label("Round \(run.rounds.count + 1): \(lens.label)" + (cost.map { " · " + AppSettings.approximateCostText($0) } ?? ""),
                          systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(service.shapingIdea != nil || cost == nil)
            } else {
                Label(run.rounds.last?.kept == 0 ? "Done: the last round kept nothing, so the idea has settled."
                      : "Done: all three rounds are finished.", systemImage: "checkmark.circle")
            }
            if !run.rounds.isEmpty {
                NavigationLink { StarterKitView(idea: idea) } label: {
                    Label("Start building with this", systemImage: "hammer").frame(minHeight: 44)
                }
                Button("Start again", systemImage: "arrow.counterclockwise", role: .destructive) { confirmRestart = true }
                    .frame(minHeight: 44)
                    .disabled(isShaping)
            }
        } footer: {
            Text(cost == nil
                 ? "Shaping needs a cloud AI with its API key. See Settings → Advanced → AI & costs."
                 : "Each round is two paid AI requests and counts towards your daily spending limit. If you already "
                    + "made a build plan, make it again to use the shaped idea.")
        }
    }

    /// Runs the next round; errors show on screen. Runs in its own task, so leaving the screen doesn't waste a paid call.
    private func shape() {
        failure = nil
        Task {
            do {
                try await service.shapeNextRound(idea)
            } catch {
                guard !DigestService.isCancellation(error) else { return }
                let described = DigestWarning.describe(error)
                failure = (described.message, described.details)
            }
        }
    }
}
