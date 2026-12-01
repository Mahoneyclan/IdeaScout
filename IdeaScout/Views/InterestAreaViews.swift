// InterestAreaViews.swift
// Settings → Interest areas: where the user saves up to 4 areas (InterestAreas.swift). They appear as tiles on the
// Ideas home (IdeasHomeView.swift).

import SwiftUI

/// Settings → Interest areas: up to 4 boxes, one area each. The first is the original "Interest area" setting.
struct InterestAreasScreen: View {
    @AppStorage(AppSettings.Keys.interestArea) private var firstArea = ""
    @AppStorage(AppSettings.extraInterestAreasKey) private var extraAreas = ""
    @FocusState private var keyboardOpen: Bool

    var body: some View {
        Form {
            Section {
                TextField("e.g. small trades businesses", text: $firstArea).focused($keyboardOpen)
                ForEach(0..<(AppSettings.maxInterestAreas - 1), id: \.self) { index in
                    TextField(index == 0 ? "e.g. fitness coaching" : "Another area (optional)", text: extra(index))
                        .focused($keyboardOpen)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your areas appear as tiles on the Ideas tab; tap one to scan it. Pulling down there scans the first one. "
                         + "Leave them all blank to scan any area.")
                    Label("Sent to your AI provider and used to search Hacker News, so leave out confidential details, client names and personal information.",
                          systemImage: "exclamationmark.shield")
                }
            }
        }
        .readableList()
        .navigationTitle("Interest areas")
        .navigationBarTitleDisplayMode(.inline)
        .keyboardDone($keyboardOpen)
    }

    /// Area `index + 2`, as one line of the stored text. Blank lines are kept so the boxes don't move while typing.
    private func extra(_ index: Int) -> Binding<String> {
        Binding(get: {
            let lines = extraAreas.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            return lines.indices.contains(index) ? lines[index] : ""
        }, set: { value in
            var lines = extraAreas.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            while lines.count <= index { lines.append("") }
            lines[index] = value.replacingOccurrences(of: "\n", with: " ")
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            extraAreas = lines.joined(separator: "\n")
        })
    }
}
