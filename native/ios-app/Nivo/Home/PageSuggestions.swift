import CryptoKit
import Foundation

/// One goal Nivo suggests for the Tasks page. It is only a card: nothing is written to `GoalStore`
/// until the owner accepts it.
struct SuggestedGoal: Codable, Hashable, Identifiable, Sendable {
    /// Stable across rebuilds: `SuggestedPlan.goalID`, not a random value, so a dismissal keeps
    /// suppressing the same card.
    var id: String
    var title: String
    var steps: [String]
    /// One short sentence about why this was suggested, when the signals support it.
    var why: String?
}

/// One space Nivo suggests for the Spaces page: a title and the one sentence a run would send.
struct SuggestedSpace: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var prompt: String
    var why: String?
}

/// What Nivo suggests across the Tasks, Spaces and Ideas pages, written once from the same
/// interest-profile call that feeds the reading feed. Suggestions are starting points, never facts
/// about the owner, and nothing here runs or is saved until the owner taps it.
struct SuggestedPlan: Codable, Hashable, Sendable {
    /// The most of each kind a plan shows.
    static let limit = 3
    /// Suggestions older than this are hidden rather than rebuilt on every page open.
    static let ttl: TimeInterval = 24 * 3_600

    var goals: [SuggestedGoal]
    var spaces: [SuggestedSpace]
    /// Ids from the compiled `HomeIdeas.all` catalog only.
    var ideaIDs: [String]
    var generatedAt: Date
    var language: String
    var signalsDigest: String

    init(goals: [SuggestedGoal] = [], spaces: [SuggestedSpace] = [], ideaIDs: [String] = [],
         generatedAt: Date, language: String, signalsDigest: String) {
        self.goals = Array(goals.prefix(Self.limit))
        self.spaces = Array(spaces.prefix(Self.limit))
        self.ideaIDs = Array(ideaIDs.prefix(Self.limit))
        self.generatedAt = generatedAt
        self.language = language
        self.signalsDigest = signalsDigest
    }

    // MARK: Ids

    /// A dismissal is stored by id, so a rebuild has to give the same card the same id: the kind and
    /// the normalized title decide it, never the build.
    static func goalID(_ title: String) -> String { id(kind: "g", title: title) }

    static func spaceID(_ title: String) -> String { id(kind: "s", title: title) }

    private static func id(kind: String, title: String) -> String {
        let digest = SHA256.hash(data: Data((kind + "|" + HomeShortcuts.normalize(title)).utf8))
        return kind + "-" + digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Showing

    /// The cards still worth showing: none after `ttl`, and never one the owner dismissed.
    func visible(now: Date = Date(), dismissed: Set<String> = []) -> SuggestedPlan? {
        guard now.timeIntervalSince(generatedAt) < Self.ttl else { return nil }
        var plan = self
        plan.goals.removeAll { dismissed.contains($0.id) }
        plan.spaces.removeAll { dismissed.contains($0.id) }
        plan.ideaIDs.removeAll { dismissed.contains($0) }
        guard !plan.goals.isEmpty || !plan.spaces.isEmpty || !plan.ideaIDs.isEmpty else { return nil }
        return plan
    }

    // MARK: The sample

    /// Demo content for page tests and screenshots. Its words come from strings the app already
    /// localizes, so it adds nothing to the catalogs; it is never generated, never sent, and never
    /// written over a real plan. The titles avoid the sample goals and spaces the owner already has,
    /// so a screenshot never shows the same card twice.
    static func sample(now: Date = Date(), language: String = AppLocalization.language) -> SuggestedPlan {
        func text(_ key: String) -> String {
            AppLocalization.text(LocalizedStringResource(stringLiteral: key))
        }
        let bookTitle = text("Finish the book on my desk")
        let focusTitle = text("Focus hour")
        let shareTitle = text("Share the day’s screenshots")
        return SuggestedPlan(
            goals: [
                SuggestedGoal(id: goalID(bookTitle), title: bookTitle,
                              steps: [text("Read the last two chapters"), text("Write three notes")],
                              why: nil),
            ],
            spaces: [
                SuggestedSpace(id: spaceID(focusTitle), title: focusTitle,
                               prompt: text("Turn on Do Not Disturb and start a 25-minute timer."),
                               why: nil),
                SuggestedSpace(id: spaceID(shareTitle), title: shareTitle,
                               prompt: text("Save today’s screenshots into a new album."),
                               why: nil),
            ],
            ideaIDs: ["screen", "remember"],
            generatedAt: now,
            language: language,
            signalsDigest: "sample")
    }
}
