// PickFeaturesView.swift
// "Pick features" (owner, 4 Dec 2026): the idea's features, each with a switch to keep or cut it; a box to add your
// own; and optional AI suggestions, each added or skipped by the user. The picked features feed "Plan the build".

import SwiftUI

struct PickFeaturesView: View {
    @Bindable var idea: KillerIdea
    @Environment(DigestService.self) private var service
    @State private var newFeature = ""
    /// Estimated cost of a suggestion request; `nil` when no paid cloud AI is set up. Read when the screen appears.
    @State private var cost: Double?
    @State private var failure: (message: String, details: String?)?
    @FocusState private var typing: Bool

    private var picks: FeaturePicker.Picks { idea.picks ?? FeaturePicker.start(idea) }
    private var isSuggesting: Bool { service.suggestingFeaturesFor == idea.key }

    var body: some View {
        let picks = picks
        Form {
            Section {
                ForEach(picks.features, id: \.self) { feature in toggleRow(feature, kept: true) }
                if picks.features.isEmpty { Text("No features yet. Add one below.").foregroundStyle(.secondary) }
            } header: {
                Text("In your app")
            } footer: {
                Text("Switch a feature off to leave it out of the first version.")
            }
            Section("Add your own") {
                HStack {
                    TextField("A feature, in a few words", text: $newFeature)
                        .focused($typing)
                        .submitLabel(.done)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(newFeature.trimmingCharacters(in: .whitespaces).isEmpty
                                  || picks.features.count >= FeaturePicker.maxFeatures)
                }
                .frame(minHeight: 44)
            }
            if !picks.leftOut.isEmpty {
                Section("Not in the first version") {
                    ForEach(picks.leftOut, id: \.self) { feature in toggleRow(feature, kept: false) }
                }
            }
            suggestionSections(picks)
            if idea.starterKit != nil {
                Section {
                    Text("Your build plan was made before these changes. Make it again in Plan the build to use them.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .readableList()
        .onAppear { cost = AppSettings.suggestFeaturesCost() }
        .navigationTitle("Pick features")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// A feature with a switch: on to build it, off to leave it out. The words say which, not colour alone.
    private func toggleRow(_ feature: String, kept: Bool) -> some View {
        Toggle(isOn: Binding(get: { kept }, set: { _ in service.updatePicks(idea) { FeaturePicker.toggle(feature, in: $0) } })) {
            Text(feature).foregroundStyle(kept ? .primary : .secondary)
        }
        .frame(minHeight: 44)
        .accessibilityHint(kept ? "Leaves it out of the first version" : "Puts it back in")
    }

    /// The AI's suggestions waiting for Add or Skip, then the button to ask for more.
    @ViewBuilder private func suggestionSections(_ picks: FeaturePicker.Picks) -> some View {
        if !picks.suggestions.isEmpty {
            Section("Suggestions") {
                ForEach(Array(picks.suggestions.enumerated()), id: \.offset) { _, suggestion in
                    VStack(alignment: .leading, spacing: 6) {
                        Text((suggestion.kind == .add ? "Add: " : "Cut: ") + suggestion.text).font(.body.bold())
                        Text(suggestion.why).font(.footnote).foregroundStyle(.secondary)
                        HStack {
                            Button(suggestion.kind == .add ? "Add it" : "Cut it") {
                                service.updatePicks(idea) { FeaturePicker.accept(suggestion, in: $0) }
                            }
                            .buttonStyle(.bordered)
                            Button("Skip") { service.updatePicks(idea) { FeaturePicker.skip(suggestion, in: $0) } }
                                .buttonStyle(.borderless)
                        }
                        .frame(minHeight: 44)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        Section {
            if isSuggesting {
                HStack(spacing: 12) { ProgressView(); Text("Thinking of features…") }.frame(minHeight: 44)
            } else {
                Button { suggest() } label: {
                    Label("Suggest features" + (cost.map { " · " + AppSettings.approximateCostText($0) } ?? ""),
                          systemImage: "sparkles")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(service.suggestingFeaturesFor != nil || cost == nil)
            }
            if let failure {
                Label(failure.message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                if let details = failure.details { ErrorDetailsDisclosure(details: details) }
            }
        } footer: {
            Text(cost == nil
                 ? "Suggestions need a cloud AI with its API key (Settings → Advanced → AI & costs). You can still pick and add features yourself."
                 : "The AI suggests features to add or cut; you decide each one. It's a paid request and counts towards your daily spending limit.")
        }
    }

    private func add() {
        service.updatePicks(idea) { FeaturePicker.add(newFeature, to: $0) }
        newFeature = ""
        typing = false
    }

    /// Runs in its own task, so leaving the screen doesn't waste a paid call; errors show on screen.
    private func suggest() {
        failure = nil
        Task {
            do {
                try await service.suggestFeatures(idea)
            } catch {
                guard !DigestService.isCancellation(error) else { return }
                let described = DigestWarning.describe(error)
                failure = (described.message, described.details)
            }
        }
    }
}
