// ExampleIdeas.swift
// Ready-made example ideas shown on the home page when no cloud AI is set up (owner, 3 Dec 2026: build 8 plan), so a
// new user, and App Review, can see what a quick scan gives before getting a key. They are fixed text, never saved
// to the database or iCloud, and always marked "Example". Made-up apps only: no real companies, prices or links.

import Foundation

enum ExampleIdeas {
    /// One example: a quick idea and a ready-written first prompt for its coding tool.
    struct Example: Identifiable, Sendable {
        let idea: QuickIdeas.Idea
        /// The area it's an example for ("Pet care").
        let area: String
        /// A first prompt to paste into the idea's coding tool.
        let prompt: String
        var id: String { idea.title }
    }

    static let all: [Example] = [
        Example(
            idea: idea(rank: 0, title: "CoatNotes",
                       pitch: "Keeps each dog's cut, blade sizes, behaviour and photos so any groomer can repeat the last groom.",
                       problem: "Small salons keep groom notes on paper or in their heads, so a new groomer can't repeat a cut the owner liked.",
                       who: "Dog groomers who run a small salon with one to four staff",
                       features: ["Dog profiles with photos", "Cut and blade notes per visit", "Behaviour warnings",
                                  "Search by owner or dog"],
                       money: "A small monthly subscription per salon.",
                       why: "Booking apps hold the appointment but not the detail of the groom itself.",
                       size: "Medium", tool: "Lovable"),
            area: "Pet care",
            prompt: """
            Build a web app called CoatNotes for small dog-grooming salons. Each dog has a profile (name, breed, owner, \
            photos). After each groom, the groomer adds a visit note: the cut, the blade or comb size for each part of \
            the body, behaviour (for example "nervous with dryers") and an after photo. Show the last visit at the top \
            of the dog's page so any groomer can repeat it. Add search by dog or owner name. Keep it simple and work \
            well on a tablet. Start with the dog list and the dog's page.
            """),
        Example(
            idea: idea(rank: 1, title: "QuoteMate",
                       pitch: "Turns a tradie's site photos and a few taps into a clear written quote before they leave the job.",
                       problem: "Sole traders write quotes at night from memory, so quotes go out late and jobs are lost.",
                       who: "Sole-trader electricians, plumbers and carpenters",
                       features: ["Photos and notes per job", "Saved prices for common items", "Quote as a PDF",
                                  "Mark quotes accepted or lost"],
                       money: "A low monthly price, with a free tier of a few quotes a month.",
                       why: "Big job-management apps do far more than a one-person business needs.",
                       size: "Medium", tool: "Claude Code"),
            area: "Trades",
            prompt: """
            Build an iPhone app called QuoteMate for sole-trader tradespeople. A job has the client's name and address, \
            photos and notes. The tradie keeps a list of their usual items and prices, picks items for the job, and the \
            app adds them up with GST and makes a tidy PDF quote to share. Each quote can be marked sent, accepted or \
            lost. Store everything on the phone. Start with the job list and adding a job with photos.
            """),
        Example(
            idea: idea(rank: 2, title: "Prep Sheet",
                       pitch: "Tells a small café how much of each item to prep today, based on what sold on similar days.",
                       problem: "Cafés over-prep and throw food away, or run out by lunch, because prep is guesswork.",
                       who: "Owners and cooks of small cafés",
                       features: ["Daily sales entry in a minute", "Suggested prep amounts", "Waste log",
                                  "Weekday and weather patterns"],
                       money: "A monthly subscription per café.",
                       why: "Point-of-sale systems report sales but don't turn them into a prep list.",
                       size: "Small", tool: "Replit"),
            area: "Cafés",
            prompt: """
            Build a web app called Prep Sheet for a small café. Each day the cook enters how many of each menu item sold \
            and how much was thrown away. Each morning the app suggests how much of each item to prep, based on the \
            average for the same weekday over the last four weeks, and shows it as a simple checklist. Keep the screens \
            large and simple for use in a kitchen. Start with the menu items and the daily sales entry.
            """),
    ]

    private static func idea(rank: Int, title: String, pitch: String, problem: String, who: String, features: [String],
                             money: String, why: String, size: String, tool: String) -> QuickIdeas.Idea {
        QuickIdeas.Idea(title: title, pitch: pitch, problem: problem, who: who, features: features, money: money, why: why,
                        size: size, tool: tool, rank: rank, closest: nil, voices: [], looked: false)
    }
}
