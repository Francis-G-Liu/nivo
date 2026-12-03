import CryptoKit
import Foundation
import Observation
import PokiCore

/// One interest Poki keeps for the owner: what it is, the words that find it, how much it matters,
/// and the small local nudges likes and "not interested" leave behind.
struct InterestTopic: Codable, Hashable, Sendable, Identifiable {
    enum Origin: String, Codable, Sendable { case model, owner }

    var id: String
    var name: String
    var keywords: [String]
    var weight: Double
    /// Likes and "not interested", kept locally and clamped to a quarter either way.
    var feedback: Double
    var evidenceCount: Int
    var origin: Origin
    var ownerEdited: Bool
    var dampenedAt: Date?

    /// The weight the feed orders and searches by. A dampened topic stays down for two weeks.
    func effectiveWeight(now: Date = Date()) -> Double {
        var value = weight + feedback
        if let dampenedAt, now.timeIntervalSince(dampenedAt) < 14 * 86_400 { value -= 0.15 }
        return min(1, max(0.05, value))
    }
}

/// What Poki thinks the owner cares about, and the one-line brief the feed is drawn from. Built on
/// this iPhone from a capped, filtered sample of the owner's own words; sent nowhere by itself.
struct InterestProfile: Codable, Hashable, Sendable {
    var version = 1
    var updatedAt: Date
    var language: String
    var brief: String
    var briefEdited: Bool
    var signalsDigest: String
    var topics: [InterestTopic]
    var suppressed: [String]
    /// What Poki suggested for the Tasks, Spaces and Ideas pages during the same build. Nil until a
    /// build has produced any, and after the plan expires.
    var suggestions: SuggestedPlan?
    /// Suggestion ids the owner dismissed, kept here so a rebuild cannot bring them back. Optional
    /// ids for goals and spaces, catalog ids for ideas.
    var dismissedSuggestions: [String] = []
}

/// Old `profile.json` files have no `suggestions` or `dismissedSuggestions`; they stay readable.
/// Decoding lives in an extension so the memberwise initializer above is still generated.
extension InterestProfile {
    private enum CodingKeys: String, CodingKey {
        case version, updatedAt, language, brief, briefEdited, signalsDigest, topics, suppressed
        case suggestions, dismissedSuggestions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        language = try container.decodeIfPresent(String.self, forKey: .language) ?? ""
        brief = try container.decodeIfPresent(String.self, forKey: .brief) ?? ""
        briefEdited = try container.decodeIfPresent(Bool.self, forKey: .briefEdited) ?? false
        signalsDigest = try container.decodeIfPresent(String.self, forKey: .signalsDigest) ?? ""
        topics = try container.decodeIfPresent([InterestTopic].self, forKey: .topics) ?? []
        suppressed = try container.decodeIfPresent([String].self, forKey: .suppressed) ?? []
        suggestions = try container.decodeIfPresent(SuggestedPlan.self, forKey: .suggestions)
        dismissedSuggestions = try container.decodeIfPresent([String].self, forKey: .dismissedSuggestions) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(language, forKey: .language)
        try container.encode(brief, forKey: .brief)
        try container.encode(briefEdited, forKey: .briefEdited)
        try container.encode(signalsDigest, forKey: .signalsDigest)
        try container.encode(topics, forKey: .topics)
        try container.encode(suppressed, forKey: .suppressed)
        try container.encodeIfPresent(suggestions, forKey: .suggestions)
        try container.encode(dismissedSuggestions, forKey: .dismissedSuggestions)
    }
}

/// The filtered lines an interest profile is built from. No assistant text, no tool results, no
/// screen text: only what the owner wrote or named.
struct FeedSignals: Sendable {
    struct Conversation: Sendable {
        var title: String
        var message: String?
        var updated: Date
    }

    struct Space: Sendable {
        var title: String
        var prompt: String
    }

    var lines: [String]
    var digest: String
    var sessionCount: Int
    var noteCount: Int
    var characterCount: Int

    var isEmpty: Bool { lines.isEmpty }
}

/// Reads the owner's signals on this iPhone. The pure `collect` is what the tests exercise; `live`
/// only maps the app's stores into it, on the main actor.
@MainActor
enum FeedSignalCollector {
    static func live(now: Date = Date()) -> FeedSignals {
        let conversations: [FeedSignals.Conversation] = SessionStore.shared.listed
            .filter { $0.kind == .poki && $0.archived == nil }
            .sorted { $0.updated > $1.updated }
            .prefix(24)
            .map { session in
                let first = session.entries.first { entry in
                    if case .you = entry.kind { return true }
                    return false
                }
                var message: String?
                if let first, case .you(let text, _) = first.kind { message = text }
                return FeedSignals.Conversation(title: session.customName ?? session.autoName ?? session.title,
                                                message: message, updated: session.updated)
            }
        let goals = GoalStore.shared.openGoals.prefix(8).map(\.title)
        let spaces = SpaceStore.shared.ordered.prefix(8).map { FeedSignals.Space(title: $0.title, prompt: $0.prompt) }
        let notes = RoutineStore.shared.notes.prefix(12).map(\.text)
        let senses = SensesUse.shared.learning ? SensesMemories.shared.topics.prefix(8).map(\.text) : []
        return collect(conversations: Array(conversations), goals: Array(goals), spaces: Array(spaces),
                       notes: Array(notes), sensesTopics: Array(senses),
                       includeSenses: SensesUse.shared.learning, now: now)
    }

    /// The lines the profile prompt reads, capped and de-duplicated. Private lines never appear.
    static func collect(conversations: [FeedSignals.Conversation], goals: [String],
                        spaces: [FeedSignals.Space], notes: [String], sensesTopics: [String],
                        includeSenses: Bool, now: Date = Date()) -> FeedSignals {
        var lines: [String] = []
        var characters = 0
        let maxLines = 80
        let maxCharacters = 8_000

        func add(_ line: String) {
            guard lines.count < maxLines, characters < maxCharacters else { return }
            let cleaned = FeedText.sanitize(line)
            guard cleaned.count >= 4, !HomeShortcuts.isPrivate(cleaned) else { return }
            guard !lines.contains(where: { HomeShortcuts.similar($0, cleaned) }) else { return }
            let room = maxCharacters - characters
            let kept = FeedText.truncated(cleaned, limit: min(room, 260))
            guard !kept.isEmpty else { return }
            lines.append(kept)
            characters += kept.count
        }

        for conversation in conversations.sorted(by: { $0.updated > $1.updated }).prefix(24) {
            let title = FeedText.clean(conversation.title)
            let message = conversation.message.map { FeedText.truncated(FeedText.clean($0), limit: 200) } ?? ""
            if title.isEmpty, message.isEmpty { continue }
            add("[chat] " + (title.isEmpty ? message : message.isEmpty ? title : "\(title) — \(message)"))
        }
        for goal in goals.prefix(8) { add("[goal] \(goal)") }
        for space in spaces.prefix(8) {
            let prompt = FeedText.truncated(FeedText.clean(space.prompt), limit: 120)
            add("[space] " + (prompt.isEmpty ? space.title : "\(space.title) — \(prompt)"))
        }
        for note in notes.prefix(12) { add("[note] \(note)") }
        if includeSenses {
            for topic in sensesTopics.prefix(8) { add("[senses] \(topic)") }
        }

        let digest = SHA256.hash(data: Data(lines.joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
        return FeedSignals(lines: lines, digest: digest,
                           sessionCount: min(24, conversations.count),
                           noteCount: min(12, notes.count),
                           characterCount: characters)
    }
}

/// The interest profile as one JSON file, out of backups. The owner can edit it; the model's next
/// rebuild merges those edits instead of overwriting them.
@MainActor @Observable
final class InterestProfileStore {
    static let shared = InterestProfileStore()

    private(set) var profile: InterestProfile?
    @ObservationIgnored private let folder: URL
    let isSample: Bool

    init(folder: URL? = nil, defaults: UserDefaults = .standard, sample: Bool? = nil) {
        self.folder = folder ?? FeedPaths.support
        isSample = sample ?? defaults.bool(forKey: "pokiFeedSample")
        if isSample {
            profile = FeedSamples.profile()
        } else {
            load()
        }
    }

    private var file: URL { folder.appendingPathComponent("profile.json") }

    /// A rebuild is due when there is no profile, the app's language changed, the profile is a day
    /// old, or the owner's signals changed and the profile is more than six hours old.
    func needsBuild(signals: FeedSignals, language: String, now: Date, force: Bool) -> Bool {
        guard !isSample else { return false }
        if force { return true }
        guard let profile else { return true }
        if profile.language != language { return true }
        let age = now.timeIntervalSince(profile.updatedAt)
        if age > 24 * 3_600 { return true }
        if signals.digest != profile.signalsDigest, age > 6 * 3_600 { return true }
        return false
    }

    func apply(_ built: InterestProfile) {
        guard !isSample else { return }
        var built = built
        // A dismissal is the owner's, not the model's: a rebuild may only add to the list.
        for id in profile?.dismissedSuggestions ?? [] where !built.dismissedSuggestions.contains(id) {
            built.dismissedSuggestions.append(id)
        }
        profile = built
        save()
    }

    // MARK: Suggestions

    /// What the pages may show now: nothing after a day, and no card the owner dismissed. Expired
    /// suggestions are hidden, not deleted, so the next build at the usual cadence replaces them.
    func visibleSuggestions(now: Date = Date()) -> SuggestedPlan? {
        guard let profile, let plan = profile.suggestions else { return nil }
        return plan.visible(now: now, dismissed: Set(profile.dismissedSuggestions))
    }

    var dismissedSuggestionIDs: Set<String> { Set(profile?.dismissedSuggestions ?? []) }

    /// Hidden for this owner until the profile is cleared. Deliberately leaves `updatedAt` alone:
    /// dismissing a card must not make the interests look fresher than they are.
    func dismissSuggestion(id: String) {
        guard !isSample, !id.isEmpty, var profile else { return }
        guard !profile.dismissedSuggestions.contains(id) else { return }
        profile.dismissedSuggestions.append(id)
        if profile.dismissedSuggestions.count > 100 {
            profile.dismissedSuggestions.removeFirst(profile.dismissedSuggestions.count - 100)
        }
        self.profile = profile
        save()
    }

    @discardableResult
    func addTopic(name: String, keywords: [String] = [], now: Date = Date()) -> InterestTopic? {
        let clean = FeedText.clean(name)
        guard (2...40).contains(clean.count) else { return nil }
        guard var profile else {
            profile = InterestProfile(updatedAt: now, language: AppLocalization.language, brief: "",
                                      briefEdited: false, signalsDigest: "", topics: [], suppressed: [])
            self.profile = profile
            return addTopic(name: name, keywords: keywords, now: now)
        }
        guard !profile.topics.contains(where: { HomeShortcuts.similar($0.name, clean) }) else { return nil }
        let keywords = cleanedKeywords(keywords)
        let topic = InterestTopic(id: topicID(clean), name: clean, keywords: keywords, weight: 0.8,
                                  feedback: 0, evidenceCount: 0, origin: .owner, ownerEdited: true,
                                  dampenedAt: nil)
        profile.topics.append(topic)
        profile.suppressed.removeAll { HomeShortcuts.similar($0, HomeShortcuts.normalize(clean)) }
        profile.updatedAt = now
        self.profile = profile
        save()
        return topic
    }

    func updateTopic(id: String, name: String, keywords: [String], now: Date = Date()) {
        guard var profile, let index = profile.topics.firstIndex(where: { $0.id == id }) else { return }
        let clean = FeedText.clean(name)
        guard (2...40).contains(clean.count) else { return }
        profile.topics[index].name = clean
        profile.topics[index].keywords = cleanedKeywords(keywords)
        profile.topics[index].ownerEdited = true
        profile.suppressed.removeAll { HomeShortcuts.similar($0, HomeShortcuts.normalize(clean)) }
        profile.updatedAt = now
        self.profile = profile
        save()
    }

    func removeTopic(id: String, now: Date = Date()) {
        guard var profile, let index = profile.topics.firstIndex(where: { $0.id == id }) else { return }
        let name = HomeShortcuts.normalize(profile.topics[index].name)
        profile.topics.remove(at: index)
        if !profile.suppressed.contains(where: { HomeShortcuts.similar($0, name) }) {
            profile.suppressed.append(name)
        }
        profile.updatedAt = now
        self.profile = profile
        save()
    }

    func updateBrief(_ text: String, now: Date = Date()) {
        guard var profile else { return }
        profile.brief = FeedText.truncated(FeedText.sanitize(text), limit: 240)
        profile.briefEdited = true
        profile.updatedAt = now
        self.profile = profile
        save()
    }

    /// A heart or a "not interested", on the local weights only: no model call.
    func adjustFeedback(topicIDs: [String], by delta: Double, now: Date = Date()) {
        guard var profile else { return }
        var touched = false
        for id in topicIDs {
            guard let index = profile.topics.firstIndex(where: { $0.id == id }) else { continue }
            profile.topics[index].feedback = min(0.24, max(-0.24, profile.topics[index].feedback + delta))
            touched = true
        }
        guard touched else { return }
        profile.updatedAt = now
        self.profile = profile
        save()
    }

    func dampen(topicIDs: [String], now: Date = Date()) {
        guard var profile else { return }
        var touched = false
        for id in topicIDs {
            guard let index = profile.topics.firstIndex(where: { $0.id == id }) else { continue }
            profile.topics[index].dampenedAt = now
            touched = true
        }
        guard touched else { return }
        profile.updatedAt = now
        self.profile = profile
        save()
    }

    func clear() {
        profile = nil
        guard !isSample else { return }
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: Keeping

    private func load() {
        guard let data = try? Data(contentsOf: file),
              let saved = try? FeedJSON.decoder.decode(InterestProfile.self, from: data) else { return }
        profile = saved
    }

    private func save() {
        guard !isSample, let profile, let data = try? FeedJSON.encoder.encode(profile) else { return }
        FeedPaths.write(data, to: file)
    }

    private func cleanedKeywords(_ keywords: [String]) -> [String] {
        var kept: [String] = []
        for keyword in keywords {
            let clean = FeedText.clean(keyword)
            guard !clean.isEmpty, clean.count <= 30 else { continue }
            guard !kept.contains(where: { HomeShortcuts.similar($0, clean) }) else { continue }
            kept.append(clean)
            if kept.count == 4 { break }
        }
        return kept
    }

    private func topicID(_ name: String) -> String {
        let digest = SHA256.hash(data: Data(HomeShortcuts.normalize(name).utf8))
        return "t-" + digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}
