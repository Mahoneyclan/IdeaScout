// ExampleIdeaViews.swift
// The example ideas on the home page when no cloud AI is set up (ExampleIdeas.swift), and an example's screen: the
// same details as a real quick idea, a ready-written first prompt to copy, and a way to set up an AI. Nothing here is
// saved, and every example is marked "Example".

import SwiftUI

/// "Example ideas" on the home page: each opens its screen.
struct ExampleIdeasSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Example ideas").font(.headline)
            Text("What a scan gives you. Set up your AI to get ideas for your own area.")
                .font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
            ForEach(ExampleIdeas.all) { example in
                NavigationLink { ExampleIdeaView(example: example) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(example.idea.title).font(.body.bold())
                            ExampleTag()
                        }
                        Text(example.idea.pitch).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens this example idea")
                Divider()
            }
        }
    }
}

/// "Example": an idea made up to show the app, not from a scan.
struct ExampleTag: View {
    var body: some View {
        Text("Example")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
            .foregroundStyle(Color.accentColor)
    }
}

/// An example idea's screen: its details, a first prompt to copy, and "Set up your AI".
struct ExampleIdeaView: View {
    let example: ExampleIdeas.Example
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Text(example.idea.title).font(.title3.bold())
                    Spacer()
                    ExampleTag()
                }
                Text(example.idea.pitch)
            } footer: {
                Text("An example for \"\(example.area)\", made up to show what a scan gives you.")
            }
            QuickIdeaSections(quick: example.idea)
            Section {
                DisclosureGroup("Preview prompt") {
                    Text(example.prompt).font(.caption.monospaced()).textSelection(.enabled)
                }
                Button {
                    SecureClipboard.copy(example.prompt)   // Security: this device only, expires after 10 minutes
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy prompt", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(minHeight: 44)
                }
            } header: {
                Text("First prompt")
            } footer: {
                Text("Paste it into \(example.idea.tool) to start building. With your own AI set up, Plan the build "
                     + "writes this for your ideas.")
            }
            Section {
                NavigationLink { AISettings() } label: {
                    Label("Set up your AI to get your own ideas", systemImage: "key").frame(minHeight: 44)
                }
            }
        }
        .readableList()
        .navigationTitle("Example")
        .navigationBarTitleDisplayMode(.inline)
    }
}
