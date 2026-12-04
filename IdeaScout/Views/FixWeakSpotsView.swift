// FixWeakSpotsView.swift
// "Fix weak spots" (owner, 4 Dec 2026): a strict AI names the idea's three weakest points, each with a suggested
// rewrite; the user uses or skips each one, and Undo puts the idea back as it was. Quick ideas only.

import SwiftUI

struct FixWeakSpotsView: View {
    @Bindable var idea: KillerIdea
    @Environment(DigestService.self) private var service
    /// Estimated cost of a check; `nil` when no paid cloud AI is set up. Read when the screen appears.
    @State private var cost: Double?
    @State private var failure: (message: String, details: String?)?
    @State private var confirmUndo = false

    private var isChecking: Bool { service.checkingWeakSpotsOf == idea.key }

    var body: some View {
        let run = idea.weakSpots
        Form {
            Section {
                Text("A strict AI looks for the three weakest points of this idea and suggests a better way to put each. "
                     + "You decide which to use.")
            }
            if let run, let quick = idea.quick {
                ForEach(Array(run.spots.enumerated()), id: \.offset) { index, spot in
                    spotSection(spot, index: index, now: spot.part.text(in: quick))
                }
            }
            actionSection(run)
        }
        .readableList()
        .onAppear { cost = AppSettings.weakSpotsCost() }
        .confirmationDialog("Undo the fixes?", isPresented: $confirmUndo, titleVisibility: .visible) {
            Button("Undo fixes", role: .destructive) { service.changeWeakSpots(idea, undo: true) }
        } message: {
            Text("The idea goes back to how it was before the first fix.")
        }
        .navigationTitle("Fix weak spots")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// One weak point: what's weak, the suggested rewrite, and Use or Skip (or what happened to it, in words).
    private func spotSection(_ spot: WeakSpots.Spot, index: Int, now: String) -> some View {
        Section {
            Label(spot.weakness, systemImage: "exclamationmark.triangle")
            VStack(alignment: .leading, spacing: 4) {
                Text(spot.status == .used ? "Now reads" : "Suggested").font(.subheadline.bold())
                Text(spot.status == .used ? now : spot.fix)
            }
            switch spot.status {
            case .waiting:
                HStack {
                    Button("Use this") { service.changeWeakSpots(idea, use: index) }.buttonStyle(.bordered)
                    Button("Skip") { service.changeWeakSpots(idea, skip: index) }.buttonStyle(.borderless)
                }
                .frame(minHeight: 44)
            case .used:
                Label("Used", systemImage: "checkmark.circle").foregroundStyle(.green)
            case .skipped:
                Label("Skipped", systemImage: "minus.circle").foregroundStyle(.secondary)
            }
        } header: {
            Text(spot.part.label)
        }
    }

    /// The check button with its cost, progress while it runs, and Undo once a fix is used.
    @ViewBuilder private func actionSection(_ run: WeakSpots.Run?) -> some View {
        Section {
            if isChecking {
                HStack(spacing: 12) { ProgressView(); Text("Looking for weak spots…") }.frame(minHeight: 44)
            } else {
                Button { check() } label: {
                    Label((run == nil ? "Find weak spots" : "Look again")
                          + (cost.map { " · " + AppSettings.approximateCostText($0) } ?? ""), systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(service.checkingWeakSpotsOf != nil || cost == nil)
            }
            if run?.original != nil {
                Button("Undo fixes", systemImage: "arrow.uturn.backward", role: .destructive) { confirmUndo = true }
                    .frame(minHeight: 44)
                    .disabled(isChecking)
            }
            if let failure {
                Label(failure.message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                if let details = failure.details { ErrorDetailsDisclosure(details: details) }
            }
        } footer: {
            Text(cost == nil
                 ? "This needs a cloud AI with its API key. See Settings → Advanced → AI & costs."
                 : "A paid request that counts towards your daily spending limit. If you've made a build plan, make it "
                    + "again in Plan the build to use the fixes.")
        }
    }

    /// Runs in its own task, so leaving the screen doesn't waste a paid call; errors show on screen.
    private func check() {
        failure = nil
        Task {
            do {
                try await service.findWeakSpots(idea)
            } catch {
                guard !DigestService.isCancellation(error) else { return }
                let described = DigestWarning.describe(error)
                failure = (described.message, described.details)
            }
        }
    }
}
