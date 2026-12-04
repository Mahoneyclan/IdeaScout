// QuickIdeaViews.swift
// How a quick idea looks (plan `docs/plans/quick-ideas.md`, "Q1 now"): a grey "Not checked yet" tag instead of a
// score, the web look-up's labels on the card, and its details on the idea screen. Links are web links only.

import SwiftUI

/// "Not checked yet": a quick idea has no score until it's checked (owner, 1 Dec 2026).
struct QuickTag: View {
    var body: some View {
        Text("Not checked yet")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(Color.secondary.opacity(0.15)))
            .foregroundStyle(.secondary)
    }
}

/// The card's lines from the web look-up: the closest app and one thing people say, or that nothing was found.
struct QuickLabels: View {
    let quick: QuickIdeas.Idea

    var body: some View {
        ForEach(Self.lines(quick), id: \.self) { line in
            Text(line).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    /// "Closest app: GrowVeg · US$35 a year · growveg.com" and "People say: “…” (reddit.com)"; nothing before the look-up.
    nonisolated static func lines(_ quick: QuickIdeas.Idea) -> [String] {
        guard quick.looked else { return [] }
        var lines: [String] = []
        if let app = quick.closest {
            lines.append((["Closest app: \(app.name)", app.price, QuickIdeas.site(app.url)].filter { !$0.isEmpty }).joined(separator: " · "))
        }
        if let voice = quick.voices.first { lines.append("People say: “\(voice.text)” (\(QuickIdeas.site(voice.url)))") }
        return lines.isEmpty ? ["No close app found on the web"] : lines
    }
}

/// The quick idea's details on the idea screen, then what the web look-up found.
struct QuickIdeaSections: View {
    let quick: QuickIdeas.Idea

    var body: some View {
        Section("The idea") {
            labelled("Problem it solves", quick.problem)
            labelled("Who it's for", quick.who)
            labelled("How it makes money", quick.money)
            labelled("Why it could work", quick.why)
            if !quick.size.isEmpty || !quick.tool.isEmpty {
                // "Size", not "Build": IdeaScout doesn't build the app (owner, 4 Dec 2026).
                labelled("Size", [quick.size.isEmpty ? "" : "a \(quick.size.lowercased()) job", quick.tool.isEmpty ? "" : "suits \(quick.tool)"]
                    .filter { !$0.isEmpty }.joined(separator: ", "))
            }
        }
        if !quick.features.isEmpty {
            Section("Key features") {
                ForEach(quick.features, id: \.self) { Label($0, systemImage: "checkmark") }
            }
        }
        if quick.looked {
            Section {
                if let app = quick.closest {
                    link("Closest app: " + ([app.name, app.price].filter { !$0.isEmpty }).joined(separator: " · "), app.url)
                }
                ForEach(quick.voices, id: \.url) { voice in link("“\(voice.text)” (\(QuickIdeas.site(voice.url)))", voice.url) }
                if quick.closest == nil && quick.voices.isEmpty { Text("Nothing close found on the web.") }
            } header: {
                Text("On the web")
            } footer: {
                Text("Found by a web search, not verified. Tap a link to read the original.")
            }
        }
    }

    @ViewBuilder private func labelled(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.bold())
                Text(text)
            }
        }
    }

    @ViewBuilder private func link(_ title: String, _ address: String) -> some View {
        if let url = URL(string: address), url.isWebLink {   // Security: web links only
            Link(title, destination: url).lineLimit(3).frame(minHeight: 44, alignment: .leading)
        } else {
            Text(title)
        }
    }
}
