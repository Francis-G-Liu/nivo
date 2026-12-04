import CryptoKit
import Foundation
import UIKit

/// What the model's two replies become. Nothing the model wrote about sources is trusted: pages,
/// addresses, titles and dates come from the fetched evidence, and a story that cites a page Nivo did
/// not read is dropped. The rules here are what keeps the feed calibrated.
enum FeedValidation {
    struct AuthorResult {
        var stories: [FeedStory]
        var brief: String
        var problems: [String]
    }

    // MARK: The stories

    static func author(from raw: String, evidence: FeedEvidence, profile: InterestProfile,
                       language: String, hidden: Set<String>, now: Date) -> AuthorResult {
        guard let wire = decode(WireAuthor.self, from: raw), let wireStories = wire.stories else {
            return AuthorResult(stories: [], brief: "", problems: ["The reply was not valid JSON."])
        }
        var problems: [String] = []
        var stories: [FeedStory] = []
        var usedURLs = Set<String>()
        var usedHeadlines: [String] = []

        for (index, wrapped) in wireStories.enumerated() {
            let number = index + 1
            // One story the model wrote in the wrong shape is dropped; the rest are still read.
            guard let item = wrapped.value else {
                problems.append("Story \(number): it could not be read.")
                continue
            }
            guard let token = item.source?.evidence.map(FeedText.clean), let page = evidence.page(for: token) else {
                problems.append("Story \(number): its source is not one of the evidence tokens.")
                continue
            }
            guard !hidden.contains(page.url) else {
                problems.append("Story \(number): its source is hidden.")
                continue
            }
            guard usedURLs.insert(page.url).inserted else {
                problems.append("Story \(number): it cites a source another story already used.")
                continue
            }
            guard let headline = cleanHeadline(item.headline),
                  let lead = cleanLead(item.lead, siteName: page.siteName),
                  let summary = cleanSummary(item.summary) else {
                problems.append("Story \(number): headline, lead or summary missing or too short.")
                continue
            }
            guard FeedText.numbersAppear(claims: "\(headline) \(lead) \(summary)", evidence: page.text) else {
                problems.append("Story \(number): a number in it is not on its source page.")
                continue
            }
            guard !usedHeadlines.contains(where: { HomeShortcuts.similar($0, headline) }) else {
                problems.append("Story \(number): too close to another story's headline.")
                continue
            }

            var body: [FeedBlock] = []
            var usedImageTokens = Set<String>()
            var inlineImages = 0
            for (blockIndex, wrapped) in (item.body ?? []).enumerated() {
                let id = "b\(blockIndex + 1)"
                guard let block = wrapped.value else { continue }
                switch block.type?.lowercased() {
                case "paragraph":
                    guard let text = block.text.map(FeedText.sanitize),
                          (40...1_200).contains(text.count) else { continue }
                    body.append(FeedBlock(id: id, kind: .paragraph, text: text, imageID: nil))
                case "heading":
                    guard let text = block.text.map(FeedText.sanitize),
                          (2...80).contains(text.count) else { continue }
                    body.append(FeedBlock(id: id, kind: .heading, text: text, imageID: nil))
                case "quote":
                    guard let text = block.text.map(FeedText.sanitize),
                          (8...240).contains(text.count),
                          FeedText.quotes(text, from: page.text) else { continue }
                    body.append(FeedBlock(id: id, kind: .quote, text: text, imageID: nil))
                case "image":
                    guard inlineImages < 2, let token = block.image,
                          let image = evidence.image(for: token),
                          usedImageTokens.insert(token).inserted else { continue }
                    inlineImages += 1
                    body.append(FeedBlock(id: id, kind: .image, text: nil, imageID: token))
                default:
                    continue
                }
                if body.count == 8 { break }
            }
            if !body.contains(where: { $0.kind == .paragraph }) {
                body.insert(FeedBlock(id: "b0", kind: .paragraph, text: summary, imageID: nil), at: 0)
            }

            var images: [FeedImage] = []
            var seenImageURLs = Set<String>()
            if let token = item.heroImage, let image = evidence.image(for: token),
               seenImageURLs.insert(image.url).inserted {
                images.append(FeedImage(id: token, remoteURL: image.url, localFile: nil,
                                        alt: image.alt, isHero: true))
            }
            for block in body where block.kind == .image {
                guard let token = block.imageID, let image = evidence.image(for: token),
                      seenImageURLs.insert(image.url).inserted else { continue }
                images.append(FeedImage(id: token, remoteURL: image.url, localFile: nil,
                                        alt: image.alt, isHero: false))
            }
            body.removeAll { block in
                guard block.kind == .image, let imageID = block.imageID else { return false }
                return !images.contains { $0.id == imageID }
            }

            let kind = item.source?.kind.flatMap { FeedSourceKind(rawValue: $0.lowercased()) }
                ?? FeedSourceKind.detect(page.title)
            let pills = cleanPills(item.source?.extraPills ?? [], pageText: page.text)
            var topics: [FeedTopicRef] = []
            for token in item.topics ?? [] {
                guard let topic = evidence.topic(for: token) else { continue }
                guard !topics.contains(where: { $0.id == topic.topicID }) else { continue }
                topics.append(FeedTopicRef(id: topic.topicID, name: topic.name))
                if topics.count == 3 { break }
            }
            if topics.isEmpty, let fallback = evidence.topics.first {
                topics = [FeedTopicRef(id: fallback.topicID, name: fallback.name)]
            }

            let siteName = page.siteName.isEmpty ? FeedURL.siteName(page.url) : page.siteName
            let source = FeedSource(url: page.url, siteName: siteName, title: page.title, kind: kind,
                                    publishedAt: page.publishedAt, updatedAt: page.updatedAt,
                                    extraPills: pills, iconFile: nil)
            stories.append(FeedStory(id: FeedURL.storyID(url: page.url), emoji: cleanEmoji(item.emoji),
                                     symbol: cleanSymbol(item.symbol), headline: headline,
                                     leadSourceName: siteName, leadText: lead, summary: summary,
                                     source: source, images: images, body: body, topics: topics,
                                     generatedAt: now, liked: false, read: false))
            usedHeadlines.append(headline)
            if stories.count == 6 { break }
        }

        if stories.count < 3 {
            problems.append("Only \(stories.count) stories survived the checks; write 4 to 6 again.")
        }
        let brief = FeedText.truncated(FeedText.sanitize(wire.brief ?? ""), limit: 240)
        return AuthorResult(stories: stories, brief: brief, problems: problems)
    }

    // MARK: The interests

    /// `existingGoals` and `existingSpaces` let a suggestion be checked against what the owner already
    /// keeps. They default to empty so every earlier call site still compiles; the extra words of a
    /// space (its title and its sentence) can be passed together.
    static func profile(from raw: String, existing: InterestProfile?, signals: FeedSignals,
                        language: String, now: Date,
                        existingGoals: [String] = [], existingSpaces: [String] = []) -> InterestProfile? {
        guard let wire = decode(WireProfile.self, from: raw), let wireTopics = wire.topics else { return nil }
        var suppressed = existing?.suppressed ?? []
        var topics = existing?.topics.filter { $0.origin == .owner || $0.ownerEdited } ?? []
        let modelTopics = existing?.topics ?? []

        for item in wireTopics {
            guard topics.count < 8 else { break }
            guard let name = item.name.map(FeedText.sanitize), (2...40).contains(name.count),
                  !HomeShortcuts.isPrivate(name) else { continue }
            let normalized = HomeShortcuts.normalize(name)
            guard !suppressed.contains(where: { HomeShortcuts.similar($0, normalized) }) else { continue }
            guard !topics.contains(where: { HomeShortcuts.similar($0.name, name) }) else { continue }
            let keywords = cleanedKeywords(item.keywords ?? [])
            let match = modelTopics.first { HomeShortcuts.similar($0.name, name) }
            topics.append(InterestTopic(id: match?.id ?? topicID(name), name: name,
                                        keywords: keywords.isEmpty ? (match?.keywords ?? []) : keywords,
                                        weight: min(1, max(0.1, item.weight ?? 0.5)),
                                        feedback: match?.feedback ?? 0,
                                        evidenceCount: max(1, match?.evidenceCount ?? 0),
                                        origin: .model, ownerEdited: false,
                                        dampenedAt: match?.dampenedAt))
        }
        guard topics.count >= 2 else { return nil }

        let brief: String
        if existing?.briefEdited == true {
            brief = existing?.brief ?? ""
        } else {
            brief = FeedText.truncated(FeedText.sanitize(wire.brief ?? ""), limit: 240)
        }
        let suggestions = cleanSuggestions(wire.suggestions, existing: existing,
                                           existingGoals: existingGoals, existingSpaces: existingSpaces,
                                           language: language, signals: signals, now: now)
        return InterestProfile(version: 1, updatedAt: now, language: language, brief: brief,
                               briefEdited: existing?.briefEdited ?? false,
                               signalsDigest: signals.digest, topics: Array(topics.prefix(8)),
                               suppressed: suppressed, suggestions: suggestions,
                               dismissedSuggestions: existing?.dismissedSuggestions ?? [])
    }

    // MARK: The suggestions

    /// Model suggestions are untrusted: every card is sanitized, capped, kept out of private and
    /// personal territory, deduplicated against the owner's goals and spaces and against each other,
    /// and its idea ids must come from the compiled catalog. Bad cards disappear; the profile itself
    /// is unaffected.
    private static func cleanSuggestions(_ wire: WireSuggestions?, existing: InterestProfile?,
                                         existingGoals: [String], existingSpaces: [String],
                                         language: String, signals: FeedSignals,
                                         now: Date) -> SuggestedPlan? {
        guard let wire else { return nil }
        let dismissed = Set(existing?.dismissedSuggestions ?? [])
        // The pages pass the live stores; a feed-triggered build only has the capped signal lines,
        // which carry the owner's goals and spaces too. Either way a suggestion must not repeat them.
        let knownGoals = existingGoals.isEmpty
            ? signals.lines.compactMap { $0.hasPrefix("[goal] ") ? String($0.dropFirst(7)) : nil }
            : existingGoals
        let knownSpaces = existingSpaces.isEmpty
            ? signals.lines.compactMap { $0.hasPrefix("[space] ") ? String($0.dropFirst(8)) : nil }
            : existingSpaces
        var takenTitles = knownGoals + knownSpaces
        var takenPrompts = knownSpaces
        var goals: [SuggestedGoal] = []
        var spaces: [SuggestedSpace] = []
        var ideaIDs: [String] = []

        for item in wire.goals {
            guard goals.count < SuggestedPlan.limit else { break }
            guard let title = suggestionText(item.title, range: 2...60, limit: 60),
                  !takenTitles.contains(where: { HomeShortcuts.similar($0, title) }) else { continue }
            var steps: [String] = []
            for raw in item.steps ?? [] {
                guard steps.count < 4 else { break }
                guard let step = suggestionText(raw, range: 2...80, limit: 80),
                      !steps.contains(where: { HomeShortcuts.similar($0, step) }) else { continue }
                steps.append(step)
            }
            guard steps.count >= 2 else { continue }
            let id = SuggestedPlan.goalID(title)
            guard !dismissed.contains(id) else { continue }
            goals.append(SuggestedGoal(id: id, title: title, steps: steps,
                                       why: suggestionWhy(item.why)))
            takenTitles.append(title)
        }

        for item in wire.spaces {
            guard spaces.count < SuggestedPlan.limit else { break }
            guard let title = suggestionText(item.title, range: 2...40, limit: 40),
                  let prompt = suggestionText(item.prompt, range: 8...160, limit: 160),
                  !takenTitles.contains(where: { HomeShortcuts.similar($0, title) }),
                  !takenPrompts.contains(where: { HomeShortcuts.similar($0, prompt) }) else { continue }
            let id = SuggestedPlan.spaceID(title)
            guard !dismissed.contains(id) else { continue }
            spaces.append(SuggestedSpace(id: id, title: title, prompt: prompt,
                                         why: suggestionWhy(item.why)))
            takenTitles.append(title)
            takenPrompts.append(prompt)
        }

        let catalog = Set(HomeIdeas.all.map(\.id))
        for raw in wire.ideaIDs {
            guard ideaIDs.count < SuggestedPlan.limit else { break }
            let id = FeedText.clean(raw).lowercased()
            guard catalog.contains(id), !dismissed.contains(id), !ideaIDs.contains(id) else { continue }
            ideaIDs.append(id)
        }

        guard !goals.isEmpty || !spaces.isEmpty || !ideaIDs.isEmpty else { return nil }
        return SuggestedPlan(goals: goals, spaces: spaces, ideaIDs: ideaIDs,
                             generatedAt: now, language: language, signalsDigest: signals.digest)
    }

    private static func suggestionText(_ raw: String?, range: ClosedRange<Int>, limit: Int) -> String? {
        guard let text = raw.map(FeedText.sanitize), range.contains(text.count) else { return nil }
        guard !HomeShortcuts.isPrivate(text), !looksLinked(text), !mentionsAPerson(text) else { return nil }
        return FeedText.truncated(text, limit: limit)
    }

    private static func suggestionWhy(_ raw: String?) -> String? {
        guard let text = raw.map(FeedText.sanitize), (2...120).contains(text.count) else { return nil }
        guard !HomeShortcuts.isPrivate(text), !looksLinked(text), !mentionsAPerson(text) else { return nil }
        return FeedText.truncated(text, limit: 120)
    }

    private static func looksLinked(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.contains("http") || lower.contains("www.") || lower.contains("@") { return true }
        return lower.range(of: #"\b[a-z0-9-]+\.(com|org|net|io|ai|app|dev|cn|me)\b"#,
                           options: .regularExpression) != nil
    }

    /// Best effort. The prompt already forbids naming people, and `isPrivate` hides messages and
    /// contacts; this catches the shape left over — a person introduced by one of these verbs. Bare
    /// prepositions are not checked because "a trip to Japan" is a place, not a person. Chinese names
    /// carry no capital letter, so those rely on the prompt and `isPrivate`.
    private static func mentionsAPerson(_ text: String) -> Bool {
        let pattern = #"\b(?:[Ww]ith|[Mm]eet|[Cc]all|[Tt]ext|[Ee]mail|[Aa]sk|[Tt]ell|[Tt]hank|[Hh]elp)\s+\p{Lu}\p{Ll}+"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    // MARK: JSON

    /// The first balanced JSON object in a reply, with markdown fences and prose around it removed.
    static func stripFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fence = text.range(of: "```") {
            var rest = text[fence.upperBound...]
            if let newline = rest.firstIndex(of: "\n") { rest = rest[rest.index(after: newline)...] }
            if let end = rest.range(of: "```") { rest = rest[..<end.lowerBound] }
            text = String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let start = text.firstIndex(of: "{") else { return text }
        var depth = 0
        var inString = false
        var escaped = false
        var end: String.Index?
        var index = start
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { inString = false }
            } else if character == "\"" {
                inString = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { end = text.index(after: index); break }
            }
            index = text.index(after: index)
        }
        if let end { return String(text[start..<end]) }
        return String(text[start...])
    }

    private static func decode<T: Decodable>(_ type: T.Type, from raw: String) -> T? {
        guard let data = stripFences(raw).data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    // MARK: Pieces

    private static func cleanHeadline(_ raw: String?) -> String? {
        guard let text = raw.map(FeedText.sanitize), text.count >= 8 else { return nil }
        return FeedText.truncated(text, limit: 120)
    }

    private static func cleanLead(_ raw: String?, siteName: String) -> String? {
        guard var text = raw.map(FeedText.sanitize), !text.isEmpty else { return nil }
        let lower = text.lowercased()
        let site = siteName.lowercased()
        if !site.isEmpty, lower.hasPrefix(site) {
            text = String(text.dropFirst(siteName.count))
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: " —–-—:：,，.。"))
        }
        guard text.count >= 40 else { return nil }
        return FeedText.truncated(text, limit: 240)
    }

    private static func cleanSummary(_ raw: String?) -> String? {
        guard let text = raw.map(FeedText.sanitize), text.count >= 80 else { return nil }
        return FeedText.truncated(text, limit: 600)
    }

    private static func cleanEmoji(_ raw: String?) -> String? {
        guard let text = raw.map(FeedText.sanitize), text.count == 1 else { return nil }
        return text
    }

    private static func cleanSymbol(_ raw: String?) -> String? {
        guard let text = raw.map(FeedText.clean), !text.isEmpty, text.count <= 48,
              text.range(of: #"^[A-Za-z0-9_.]+$"#, options: .regularExpression) != nil,
              UIImage(systemName: text) != nil else { return nil }
        return text
    }

    private static func cleanPills(_ raw: [String], pageText: String) -> [String] {
        var pills: [String] = []
        for item in raw {
            let text = FeedText.sanitize(item)
            guard (1...40).contains(text.count) else { continue }
            guard !text.lowercased().contains("http"), !text.contains("@") else { continue }
            guard FeedText.numbersAppear(claims: text, evidence: pageText) else { continue }
            guard !pills.contains(where: { HomeShortcuts.similar($0, text) }) else { continue }
            pills.append(text)
            if pills.count == 2 { break }
        }
        return pills
    }

    private static func cleanedKeywords(_ raw: [String]) -> [String] {
        var kept: [String] = []
        for item in raw {
            let clean = FeedText.clean(item)
            guard (1...30).contains(clean.count) else { continue }
            guard !kept.contains(where: { HomeShortcuts.similar($0, clean) }) else { continue }
            kept.append(clean)
            if kept.count == 4 { break }
        }
        return kept
    }

    private static func topicID(_ name: String) -> String {
        let digest = SHA256.hash(data: Data(HomeShortcuts.normalize(name).utf8))
        return "t-" + digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Wire shapes

private struct WireAuthor: Decodable {
    var version: Int?
    var brief: String?
    var stories: [Failable<WireStory>]?

    private enum CodingKeys: String, CodingKey { case version, brief, stories }

    /// The reply as a whole is read tolerantly: a wrong-typed `version`, `brief` or `stories` costs
    /// that field, not the stories that are readable.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decodeIfPresent(Int.self, forKey: .version)) ?? nil
        brief = try? container.decodeIfPresent(String.self, forKey: .brief)
        stories = try? container.decodeIfPresent([Failable<WireStory>].self, forKey: .stories)
    }
}

private struct WireStory: Decodable {
    var emoji: String?
    var symbol: String?
    var headline: String?
    var lead: String?
    var summary: String?
    var source: WireSource?
    var heroImage: String?
    var body: [Failable<WireBlock>]?
    var topics: [String]?
}

private struct WireSource: Decodable {
    var evidence: String?
    var kind: String?
    var extraPills: [String]?
}

private struct WireBlock: Decodable {
    var type: String?
    var text: String?
    var image: String?
}

private struct WireProfile: Decodable {
    var version: Int?
    var brief: String?
    var topics: [WireTopic]?
    var suggestions: WireSuggestions?

    private enum CodingKeys: String, CodingKey { case version, brief, topics, suggestions }

    /// Topics and suggestions are decoded tolerantly: one topic or `suggestions` value the model
    /// wrote wrong is dropped, not a reason for the whole profile to fail.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try? container.decodeIfPresent(Int.self, forKey: .version)
        brief = try? container.decodeIfPresent(String.self, forKey: .brief)
        topics = (try? container.decodeIfPresent([Failable<WireTopic>].self, forKey: .topics))?
            .compactMap(\.value)
        suggestions = try? container.decodeIfPresent(WireSuggestions.self, forKey: .suggestions)
    }
}

private struct WireTopic: Decodable {
    var name: String?
    var keywords: [String]?
    var weight: Double?
}

/// One array element the model may have written wrong: dropping it keeps the rest of the list.
private struct Failable<Wrapped: Decodable>: Decodable {
    var value: Wrapped?

    init(from decoder: Decoder) throws {
        value = try? Wrapped(from: decoder)
    }
}

private struct WireSuggestions: Decodable {
    var goals: [WireSuggestedGoal] = []
    var spaces: [WireSuggestedSpace] = []
    var ideaIDs: [String] = []

    private enum CodingKeys: String, CodingKey { case goals, spaces, ideaIDs }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        goals = Self.values(container, .goals)
        spaces = Self.values(container, .spaces)
        ideaIDs = Self.values(container, .ideaIDs)
    }

    private static func values<T: Decodable>(_ container: KeyedDecodingContainer<CodingKeys>,
                                             _ key: CodingKeys) -> [T] {
        guard let wrapped = try? container.decodeIfPresent([Failable<T>].self, forKey: key) else { return [] }
        return wrapped.compactMap(\.value)
    }
}

private struct WireSuggestedGoal: Decodable {
    var title: String?
    var steps: [String]?
    var why: String?
}

private struct WireSuggestedSpace: Decodable {
    var title: String?
    var prompt: String?
    var why: String?
}
