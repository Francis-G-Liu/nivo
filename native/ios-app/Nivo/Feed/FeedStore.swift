import Foundation
import Observation

/// The feed as this iPhone keeps it: the stories Nivo last wrote, the day's brief, and the owner's
/// hearts, hidden stories and read marks, by source address so they survive a refresh. One JSON file
/// under Application Support, out of backups; the sample (`-nivoFeedSample 1`) is memory only.
@MainActor @Observable
final class FeedStore {
    static let shared = FeedStore()
    static let refreshInterval: TimeInterval = 6 * 60 * 60
    static let autoRefreshKey = "home.feed.autoRefresh"

    private(set) var stories: [FeedStory] = []
    private(set) var brief = ""
    private(set) var generatedAt: Date?
    private(set) var lastRefreshAt: Date?
    private(set) var lastAttemptAt: Date?
    private(set) var generatedLanguage: String?
    private(set) var likedURLs: [String: Date] = [:]
    private(set) var hiddenURLs: [String: Date] = [:]
    private(set) var readURLs: [String: Date] = [:]

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let defaults: UserDefaults
    let isSample: Bool

    init(folder: URL? = nil, defaults: UserDefaults = .standard, sample: Bool? = nil) {
        self.folder = folder ?? FeedPaths.support
        self.defaults = defaults
        isSample = sample ?? defaults.bool(forKey: "nivoFeedSample")
        if isSample {
            let sample = FeedSamples.build()
            stories = sample.stories
            brief = sample.brief
            generatedAt = Date()
            generatedLanguage = AppLocalization.language
        } else {
            load()
        }
    }

    /// Whether the page may build itself when it opens — the first feed included — as long as a model
    /// is ready; the engine keeps the hourly floor between attempts.
    var autoRefresh: Bool {
        get { defaults.object(forKey: Self.autoRefreshKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.autoRefreshKey) }
    }

    var hasBuilt: Bool { lastAttemptAt != nil || !stories.isEmpty }

    private var file: URL { folder.appendingPathComponent("feed.json") }

    func story(id: String) -> FeedStory? { stories.first { $0.id == id } }

    // MARK: Refreshing

    func needsRefresh(now: Date, language: String, autoRefresh: Bool) -> Bool {
        guard !isSample, autoRefresh else { return false }
        if stories.isEmpty { return true }
        if generatedLanguage != language { return true }
        guard let last = lastRefreshAt else { return true }
        return now.timeIntervalSince(last) >= Self.refreshInterval
    }

    /// Records that a build was tried, even if it failed: the page's saved stories stay, and the
    /// automatic refresh does not retry on every visit.
    func recordAttempt(at now: Date) {
        lastAttemptAt = now
        save()
    }

    func replace(stories newStories: [FeedStory], brief newBrief: String, language: String, now: Date) {
        guard !isSample else { return }
        var kept: [FeedStory] = []
        var seen = Set<String>()
        for var story in newStories {
            let url = story.source.url
            if hiddenURLs[url] != nil { continue }
            if !seen.insert(url).inserted { continue }
            story.liked = likedURLs[url] != nil
            story.read = readURLs[url] != nil
            story.generatedAt = now
            kept.append(story)
        }
        stories = kept
        brief = newBrief
        generatedAt = now
        lastRefreshAt = now
        lastAttemptAt = now
        generatedLanguage = language
        save()
    }

    /// Appends unseen stories for continuous cloud pagination (25 -> 50 -> 75...).
    func appendStories(_ newStories: [FeedStory], now: Date = Date()) -> Int {
        guard !isSample, !newStories.isEmpty else { return 0 }
        var seen = Set(stories.map(\.source.url))
        var added = 0
        for var story in newStories {
            let url = story.source.url
            if hiddenURLs[url] != nil { continue }
            if !seen.insert(url).inserted { continue }
            story.liked = likedURLs[url] != nil
            story.read = readURLs[url] != nil
            story.generatedAt = now
            stories.append(story)
            added += 1
        }
        if added > 0 {
            lastRefreshAt = now
            save()
        }
        return added
    }

    // MARK: The owner's marks

    @discardableResult
    func toggleLike(_ id: String) -> Bool {
        guard let index = stories.firstIndex(where: { $0.id == id }) else { return false }
        stories[index].liked.toggle()
        if stories[index].liked {
            likedURLs[stories[index].source.url] = Date()
        } else {
            likedURLs.removeValue(forKey: stories[index].source.url)
        }
        save()
        return stories[index].liked
    }

    func markRead(_ id: String) {
        guard let index = stories.firstIndex(where: { $0.id == id }), !stories[index].read else { return }
        stories[index].read = true
        readURLs[stories[index].source.url] = Date()
        save()
    }

    func hide(_ id: String) {
        guard let index = stories.firstIndex(where: { $0.id == id }) else { return }
        hiddenURLs[stories[index].source.url] = Date()
        stories.remove(at: index)
        save()
    }

    func clear() {
        stories = []
        brief = ""
        generatedAt = nil
        lastRefreshAt = nil
        lastAttemptAt = nil
        generatedLanguage = nil
        likedURLs = [:]
        hiddenURLs = [:]
        readURLs = [:]
        guard !isSample else { return }
        try? FileManager.default.removeItem(at: file)
        FeedPaths.removeImages()
    }

    // MARK: Keeping

    private struct Saved: Codable {
        var version = 1
        var generatedAt: Date?
        var lastRefreshAt: Date?
        var lastAttemptAt: Date?
        var language: String?
        var brief = ""
        var stories: [FeedStory] = []
        var liked: [String: Date] = [:]
        var hidden: [String: Date] = [:]
        var read: [String: Date] = [:]
    }

    private func load() {
        guard let data = try? Data(contentsOf: file),
              let saved = try? FeedJSON.decoder.decode(Saved.self, from: data) else { return }
        stories = saved.stories
        brief = saved.brief
        generatedAt = saved.generatedAt
        lastRefreshAt = saved.lastRefreshAt
        lastAttemptAt = saved.lastAttemptAt
        generatedLanguage = saved.language
        likedURLs = saved.liked
        hiddenURLs = saved.hidden
        readURLs = saved.read
        for index in stories.indices {
            stories[index].liked = likedURLs[stories[index].source.url] != nil
            stories[index].read = readURLs[stories[index].source.url] != nil
        }
    }

    private func save() {
        guard !isSample else { return }
        let cutoff = Date().addingTimeInterval(-180 * 86_400)
        likedURLs = likedURLs.filter { $0.value >= cutoff }
        hiddenURLs = hiddenURLs.filter { $0.value >= cutoff }
        readURLs = readURLs.filter { $0.value >= cutoff }
        let saved = Saved(generatedAt: generatedAt, lastRefreshAt: lastRefreshAt,
                          lastAttemptAt: lastAttemptAt, language: generatedLanguage,
                          brief: brief, stories: stories,
                          liked: newest(likedURLs, limit: 500),
                          hidden: newest(hiddenURLs, limit: 500),
                          read: newest(readURLs, limit: 500))
        guard let data = try? FeedJSON.encoder.encode(saved) else { return }
        FeedPaths.write(data, to: file)
    }

    private func newest(_ marks: [String: Date], limit: Int) -> [String: Date] {
        guard marks.count > limit else { return marks }
        let kept = marks.sorted { $0.value > $1.value }.prefix(limit)
        return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }
}

/// The sample feed (`-nivoFeedSample 1`, page tests, screenshots): four short stories and the
/// interests they are drawn from, in the app's language, with no network and no pictures.
enum FeedSamples {
    struct Built {
        var stories: [FeedStory]
        var brief: String
    }

    private static func text(_ key: String) -> String {
        AppLocalization.text(LocalizedStringResource(stringLiteral: key))
    }

    static func build(now: Date = Date()) -> Built {
        func topic(_ id: String, _ name: String, _ keywords: [String], weight: Double, evidence: Int) -> InterestTopic {
            InterestTopic(id: id, name: name, keywords: keywords, weight: weight, feedback: 0,
                          evidenceCount: evidence, origin: .model, ownerEdited: false, dampenedAt: nil)
        }
        let agents = topic("t-sample-agents", text("AI agents"), ["agents", "automation"], weight: 0.82, evidence: 4)
        let making = topic("t-sample-making", text("Making apps"), ["indie apps", "tools"], weight: 0.71, evidence: 3)
        let space = topic("t-sample-space", text("Space"), ["astronomy", "telescopes"], weight: 0.55, evidence: 2)
        let habits = topic("t-sample-habits", text("Habits"), ["focus", "routines"], weight: 0.44, evidence: 2)
        let topics = [agents, making, space, habits]

        func source(_ slug: String, _ site: String, _ title: String, _ kind: FeedSourceKind, _ hoursAgo: Double) -> FeedSource {
            let url = FeedURL.normalized("https://example.com/\(slug)") ?? "https://example.com/\(slug)"
            return FeedSource(url: url, siteName: site, title: title, kind: kind,
                              publishedAt: now.addingTimeInterval(-hoursAgo * 3600),
                              updatedAt: nil, extraPills: [], iconFile: nil)
        }

        func story(_ emoji: String, _ headline: String, _ lead: String, _ summary: String,
                   _ source: FeedSource, _ topic: InterestTopic, _ body: [String],
                   hero: String) -> FeedStory {
            FeedStory(id: FeedURL.storyID(url: source.url), emoji: emoji, symbol: nil,
                      headline: text(headline), leadSourceName: source.siteName,
                      leadText: text(lead), summary: text(summary), source: source,
                      images: [FeedImage(id: hero, remoteURL: "sample://\(hero)", localFile: nil,
                                         alt: nil, isHero: true)],
                      body: body.enumerated().map { index, key in
                          FeedBlock(id: "b\(index + 1)", kind: .paragraph, text: text(key), imageID: nil)
                      },
                      topics: [FeedTopicRef(id: topic.id, name: topic.name)],
                      generatedAt: now.addingTimeInterval(-40 * 60), liked: false, read: false)
        }

        let stories = [
            story("🤖", "Sample agent headline", "Sample agent lead", "Sample agent summary",
                  source("reading/agents", "Field Notes", text("A small agent, a big weekend"), .guide, 2),
                  agents, ["Sample agent body one", "Sample agent body two"], hero: "sample-hero-agents"),
            story("🧰", "Sample tools headline", "Sample tools lead", "Sample tools summary",
                  source("reading/tools", "Maker Weekly", text("The tools that stayed"), .article, 5),
                  making, ["Sample tools body one", "Sample tools body two"], hero: "sample-hero-tools"),
            story("🔭", "Sample space headline", "Sample space lead", "Sample space summary",
                  source("reading/space", "Orbit", text("A wider window on the sky"), .news, 9),
                  space, ["Sample space body one", "Sample space body two"], hero: "sample-hero-space"),
            story("🌱", "Sample habits headline", "Sample habits lead", "Sample habits summary",
                  source("reading/habits", "Slow Practice", text("Habits for a full week"), .blog, 30),
                  habits, ["Sample habits body one", "Sample habits body two"], hero: "sample-hero-habits"),
        ]
        return Built(stories: stories, brief: text("Sample brief"))
    }

    static func profile(now: Date = Date()) -> InterestProfile {
        let built = build(now: now)
        let topics = built.stories.compactMap { story in
            story.topics.first.map { ref in
                InterestTopic(id: ref.id, name: ref.name, keywords: [], weight: 0.7, feedback: 0,
                              evidenceCount: 2, origin: .model, ownerEdited: false, dampenedAt: nil)
            }
        }
        return InterestProfile(version: 1, updatedAt: now, language: AppLocalization.language,
                               brief: built.brief, briefEdited: false, signalsDigest: "sample",
                               topics: topics, suppressed: [],
                               suggestions: SuggestedPlan.sample(now: now))
    }
}
