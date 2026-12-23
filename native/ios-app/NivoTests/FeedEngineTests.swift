import XCTest
import NivoCore
@testable import Nivo

/// The build, from interests to stored stories, with the web, the model, the pictures and the clock in
/// test hands: one build at a time, the old feed kept on every failure, and automatic refreshes held
/// back until they are both due and rare.
@MainActor
final class FeedEngineTests: XCTestCase {
    private var folder: URL!
    private var profileFolder: URL!
    private var suite: String!
    private var defaults: UserDefaults!
    private var store: FeedStore!
    private var clock: Clock!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feed-engine-\(UUID().uuidString)")
        folder = root.appendingPathComponent("feed")
        profileFolder = root.appendingPathComponent("profile")
        suite = "feed-engine-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        store = FeedStore(folder: folder, defaults: defaults, sample: false)
        clock = Clock(t0)
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        if let suite { defaults.removePersistentDomain(forName: suite) }
    }

    // MARK: The normal build

    func testABuildStoresStoriesABriefAndTheLanguage() async {
        let world = World()
        world.configureSuccess()
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        XCTAssertTrue(engine.isRunning)
        XCTAssertEqual(engine.stage, .interests)
        await engine.waitForFinish()

        XCTAssertFalse(engine.isRunning)
        XCTAssertNil(engine.stage)
        XCTAssertNil(engine.problem)
        XCTAssertEqual(store.stories.count, 3)
        XCTAssertEqual(store.brief, World.brief)
        XCTAssertEqual(store.generatedLanguage, "en")
        XCTAssertEqual(store.lastRefreshAt, t0)
        XCTAssertGreaterThanOrEqual(world.web.searches.count, 1)
        XCTAssertEqual(world.web.fetches.count, 3)
        XCTAssertEqual(world.model.prompts.count, 1, "a healthy build should need only the authoring call")
        XCTAssertEqual(world.model.toolRounds, 0, "a build that read enough pages should not offer the gathering tools")
    }

    func testWithoutAModelNothingIsSearched() {
        let world = World()
        world.model.canRun = false
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")

        XCTAssertEqual(engine.problem, .noModel)
        XCTAssertFalse(engine.isRunning)
        XCTAssertTrue(world.web.searches.isEmpty)
        XCTAssertTrue(world.model.prompts.isEmpty)
    }

    // MARK: Search and reading failures

    func testAnEmptySearchIsReported() async {
        let world = World()
        world.web.searchResults = []
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertEqual(engine.problem, .noResults)
        XCTAssertTrue(store.stories.isEmpty)
    }

    func testAHumanCheckIsReported() async {
        let world = World()
        world.web.searchError = .humanCheck
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertEqual(engine.problem, .humanCheck)
    }

    func testPagesThatTurnOutTheSameSourceAreTooFew() async {
        let world = World()
        world.configureSuccess()
        let same = World.page("https://same.example.com/one")
        world.web.pages = world.web.pages.mapValues { _ in same }
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertEqual(engine.problem, .sources(read: 1, of: 3))
        XCTAssertTrue(store.stories.isEmpty)
    }

    /// The searches answered — so the web was reachable — and the pages did not. The page used to say
    /// the connection was down, which sent the owner to their Wi-Fi settings for no reason; it says
    /// how many sources could be read instead.
    func testUnreadablePagesAreNotReportedAsNoNetwork() async {
        let world = World()
        world.configureSuccess()
        for url in World.hitURLs.prefix(3) { world.web.fetchErrors[url] = .timeout }
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertEqual(engine.problem, .sources(read: 0, of: 3))
        XCTAssertTrue(store.stories.isEmpty)
    }

    // MARK: Gathering when the pages ran short

    /// The reported dead end: the search answers, too many of its pages cannot be read, and the feed
    /// used to stop with "Not enough sources could be read". The author model now gets the feed's own
    /// search and page tools, opens a page of its own and writes from it — through the same evidence
    /// tokens the validator checks every story against.
    func testWhenTooFewPagesCouldBeReadTheModelReadsAnotherPageItself() async {
        let world = World()
        world.configureSuccess()
        world.web.fetchErrors["https://gamma.example.com/c"] = .timeout
        var offered: [String] = []
        world.model.gather = { tools, perform in
            offered = tools.map(\.name)
            world.web.searchResults = [
                FeedSearchHit(title: "Another field guide", url: "https://delta.example.com/d",
                              snippet: "A guide to small agents", topicID: nil)
            ]
            world.web.pages["https://delta.example.com/d"] = World.page("https://delta.example.com/d")
            let found = await perform(ToolCall(id: "g1", name: "feed_search",
                                               arguments: #"{"query":"small agents"}"#))
            XCTAssertFalse(found.isError, found.text)
            XCTAssertTrue(found.text.contains("https://delta.example.com/d"), found.text)
            let opened = await perform(ToolCall(id: "g2", name: "feed_open",
                                                arguments: #"{"url":"https://delta.example.com/d"}"#))
            XCTAssertFalse(opened.isError, opened.text)
            XCTAssertTrue(opened.text.hasPrefix("[E3]"),
                          "the page it read should join the evidence as E3: \(opened.text)")
            let again = await perform(ToolCall(id: "g3", name: "feed_open",
                                               arguments: #"{"url":"https://delta.example.com/d"}"#))
            XCTAssertFalse(again.isError, again.text)
            XCTAssertTrue(again.text.contains("already open"),
                          "opening the same page twice must not add a second source: \(again.text)")
            return world.authorReply(count: 3)
        }
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertNil(engine.problem)
        XCTAssertEqual(offered, ["feed_search", "feed_open"])
        XCTAssertEqual(store.stories.map(\.source.url).sorted(),
                       ["https://alpha.example.com/a", "https://beta.example.com/b", "https://delta.example.com/d"])
    }

    /// A gathering call that finds nothing still ends with the sources answer, counting what was
    /// actually read: it never claims the network was down when the pages were the problem.
    func testGatheringThatFindsNothingKeepsTheSourcesAnswer() async {
        let world = World()
        world.configureSuccess()
        world.web.fetchErrors["https://gamma.example.com/c"] = .timeout
        world.model.gather = { _, _ in world.authorReply(count: 3) }
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertEqual(engine.problem, .sources(read: 2, of: 3))
        XCTAssertTrue(store.stories.isEmpty)
    }

    /// Every search failing is the case the connection message is for.
    func testSearchesThatAllFailAreReportedAsNoNetwork() async {
        let world = World()
        world.web.searchError = .navigation
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertEqual(engine.problem, .network)
    }

    /// WebKit can drop one navigation on its own — a redirect replaced, a page torn down. That is one
    /// failed page, not the owner stopping the build: the other pages are still read and the feed
    /// lands. Before the fix this was treated as a stop, so the build vanished without a word.
    func testAPageCancelledByTheBrowserDoesNotEndTheBuild() async {
        let world = World()
        world.configureSuccess(hits: 4)
        world.web.fetchErrors = ["https://alpha.example.com/a": .cancelled]
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertNil(engine.problem, "one dropped page was treated as the owner stopping the build")
        XCTAssertEqual(store.stories.count, 3)
    }

    /// The same for the searches: one query WebKit dropped leaves the next queries their turn.
    func testASearchCancelledByTheBrowserDoesNotEndTheBuild() async {
        let world = World()
        world.configureSuccess()
        world.web.searchErrorOnce = .cancelled
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertNil(engine.problem, "one dropped search was treated as the owner stopping the build")
        XCTAssertEqual(store.stories.count, 3)
    }

    func testAFailedBuildKeepsTheSavedStories() async {
        let world = World()
        world.web.searchError = .navigation
        store.replace(stories: [TestStory.make()], brief: "Old brief", language: "en", now: t0)
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertEqual(engine.problem, .network)
        XCTAssertEqual(store.stories.count, 1)
        XCTAssertEqual(store.brief, "Old brief")
        XCTAssertEqual(world.model.prompts.count, 0)
    }

    // MARK: Writing failures and repair

    func testAShortReplyIsRepairedOnce() async {
        let world = World()
        world.configureSuccess()
        world.model.replies = [world.authorReply(count: 1), world.authorReply(count: 3)]
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertNil(engine.problem)
        XCTAssertEqual(store.stories.count, 3)
        XCTAssertEqual(world.model.prompts.count, 2)
    }

    func testARepairThatStillFallsShortKeepsTheOldFeed() async {
        let world = World()
        world.configureSuccess()
        world.model.replies = [world.authorReply(count: 1), world.authorReply(count: 1)]
        store.replace(stories: [TestStory.make()], brief: "Old brief", language: "en", now: t0)
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertEqual(engine.problem, .unverified)
        XCTAssertEqual(world.model.prompts.count, 2)
        XCTAssertEqual(store.stories.count, 1)
        XCTAssertEqual(store.brief, "Old brief")
    }

    func testAProfileFailureFallsBackToTheExistingInterests() async throws {
        let world = World()
        world.configureSuccess()
        world.model.replies = ["I could not read the notes today.", world.authorReply(count: 3)]
        let profiles = InterestProfileStore(folder: profileFolder, defaults: defaults, sample: false)
        profiles.apply(World.existingProfile(now: t0))
        let engine = world.engine(store: store, profiles: profiles, clock: clock)

        engine.refresh(language: "en", rebuildProfile: true)
        await engine.waitForFinish()

        XCTAssertNil(engine.problem)
        XCTAssertEqual(store.stories.count, 3)
        XCTAssertEqual(world.model.prompts.count, 2, "the profile call and the authoring call")
        XCTAssertEqual(profiles.profile?.topics.count, 2)
    }

    // MARK: Pictures

    func testAPictureThatWillNotLoadLeavesTheStory() async {
        let world = World()
        world.configureSuccess(withPicture: true)
        var images = FakeFeedImages()
        images.stripImages = true
        let engine = world.engine(store: store, clock: clock, images: images)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertNil(engine.problem)
        XCTAssertEqual(store.stories.count, 3)
        XCTAssertTrue(store.stories.allSatisfy { $0.images.isEmpty })
    }

    // MARK: Stopping

    func testStoppingKeepsTheOldFeedAndSaysNothing() async {
        let world = World()
        world.configureSuccess()
        world.model.slow = true
        store.replace(stories: [TestStory.make()], brief: "Old brief", language: "en", now: t0)
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        engine.cancel()
        await Task.yield()

        XCTAssertFalse(engine.isRunning)
        XCTAssertNil(engine.problem)
        XCTAssertEqual(store.stories.count, 1)
    }

    // MARK: The first build

    func testAnEmptyFeedWithAModelBuildsWhenItOpens() async {
        let world = World()
        world.configureSuccess()
        let engine = world.engine(store: store, clock: clock)

        engine.autoRefreshIfNeeded(language: "en")

        XCTAssertTrue(engine.isRunning, "an empty feed with a model did not build when it opened")
        XCTAssertEqual(store.lastAttemptAt, t0)
        XCTAssertTrue(store.stories.isEmpty)
        await engine.waitForFinish()

        XCTAssertNil(engine.problem)
        XCTAssertEqual(store.stories.count, 3)
        XCTAssertEqual(world.web.searches.count, 3, "one search for each of the profile's top interests")
        XCTAssertEqual(world.model.prompts.count, 1, "a healthy first build should need only the authoring call")
    }

    func testAnEmptyFeedWithoutAModelKeepsTheSetupCard() {
        let world = World()
        world.model.canRun = false
        let engine = world.engine(store: store, clock: clock)

        engine.autoRefreshIfNeeded(language: "en")

        XCTAssertFalse(engine.isRunning)
        XCTAssertNil(engine.problem, "without a model the page must show the setup card, not a problem")
        XCTAssertNil(store.lastAttemptAt)
        XCTAssertTrue(world.web.searches.isEmpty)
        XCTAssertTrue(world.model.prompts.isEmpty)
    }

    func testTheSampleFeedNeverBuildsAutomatically() {
        let world = World()
        world.configureSuccess()
        let sample = FeedStore(sample: true)
        let engine = world.engine(store: sample, clock: clock)

        engine.autoRefreshIfNeeded(language: "en")

        XCTAssertFalse(engine.isRunning)
        XCTAssertNil(sample.lastAttemptAt)
        XCTAssertTrue(world.web.searches.isEmpty)
        XCTAssertTrue(world.model.prompts.isEmpty)
    }

    func testAnAutomaticFirstBuildWaitsAfterAFailedAttempt() async {
        let world = World()
        world.web.searchError = .navigation
        let engine = world.engine(store: store, clock: clock)

        engine.autoRefreshIfNeeded(language: "en")
        XCTAssertTrue(engine.isRunning)
        await engine.waitForFinish()
        XCTAssertEqual(engine.problem, .network)
        let searches = world.web.searches.count
        let prompts = world.model.prompts.count

        clock.now = t0.addingTimeInterval(600)
        engine.autoRefreshIfNeeded(language: "en")

        XCTAssertFalse(engine.isRunning, "a failed first build was retried within the hour")
        XCTAssertEqual(world.web.searches.count, searches)
        XCTAssertEqual(world.model.prompts.count, prompts)
    }

    func testASecondOpenDuringAFirstBuildDoesNotStartAnother() async {
        let world = World()
        world.configureSuccess()
        let engine = world.engine(store: store, clock: clock)

        engine.autoRefreshIfNeeded(language: "en")
        engine.autoRefreshIfNeeded(language: "en")
        await engine.waitForFinish()

        XCTAssertEqual(store.stories.count, 3)
        XCTAssertEqual(world.web.searches.count, 3, "the second open started another search")
        XCTAssertEqual(world.model.prompts.count, 1, "the second open started another build")
    }

    func testAFirstBuildWithoutSignalsDoesNotConsumeTheAttemptFloor() {
        let world = World()
        world.configureSuccess()
        let profiles = InterestProfileStore(folder: profileFolder, defaults: defaults, sample: false)
        let empty = FeedSignals(lines: [], digest: "", sessionCount: 0, noteCount: 0, characterCount: 0)
        let engine = world.engine(store: store, profiles: profiles, clock: clock, signals: empty)

        engine.autoRefreshIfNeeded(language: "en")

        XCTAssertFalse(engine.isRunning)
        XCTAssertNil(engine.problem)
        XCTAssertNil(store.lastAttemptAt, "a try with nothing to learn from spent the hour")
        XCTAssertTrue(world.web.searches.isEmpty)
        XCTAssertTrue(world.model.prompts.isEmpty)
    }

    // MARK: Automatic refreshes

    func testAFreshFeedIsNotRebuiltOnOpening() {
        let world = World()
        world.configureSuccess()
        store.replace(stories: [TestStory.make()], brief: "Old brief", language: "en", now: t0)
        clock.now = t0.addingTimeInterval(5 * 3_600)
        let engine = world.engine(store: store, clock: clock)

        engine.autoRefreshIfNeeded(language: "en")

        XCTAssertFalse(engine.isRunning)
        XCTAssertTrue(world.web.searches.isEmpty)
    }

    func testTheSwitchStopsAutomaticRefreshes() {
        let world = World()
        world.configureSuccess()
        store.replace(stories: [TestStory.make()], brief: "Old brief", language: "en", now: t0)
        store.autoRefresh = false
        clock.now = t0.addingTimeInterval(7 * 3_600)
        let engine = world.engine(store: store, clock: clock)

        engine.autoRefreshIfNeeded(language: "en")

        XCTAssertFalse(engine.isRunning)
    }

    func testAStaleFeedIsRebuiltOnOpening() async {
        let world = World()
        world.configureSuccess()
        store.replace(stories: [TestStory.make()], brief: "Old brief", language: "en", now: t0)
        clock.now = t0.addingTimeInterval(7 * 3_600)
        let engine = world.engine(store: store, clock: clock)

        engine.autoRefreshIfNeeded(language: "en")
        XCTAssertTrue(engine.isRunning)
        await engine.waitForFinish()

        XCTAssertEqual(store.stories.count, 3)
        XCTAssertEqual(store.lastRefreshAt, clock.now)
    }

    func testAFailedAutomaticRefreshIsNotRetriedWithinTheHour() async {
        let world = World()
        world.web.searchError = .navigation
        store.replace(stories: [TestStory.make()], brief: "Old brief", language: "en", now: t0)
        clock.now = t0.addingTimeInterval(7 * 3_600)
        let engine = world.engine(store: store, clock: clock)

        engine.autoRefreshIfNeeded(language: "en")
        await engine.waitForFinish()
        XCTAssertEqual(engine.problem, .network)
        let prompts = world.model.prompts.count
        let searches = world.web.searches.count

        clock.now = t0.addingTimeInterval(7 * 3_600 + 600)
        engine.autoRefreshIfNeeded(language: "en")
        XCTAssertFalse(engine.isRunning, "a failed attempt was retried within the hour")
        XCTAssertEqual(world.model.prompts.count, prompts)
        XCTAssertEqual(world.web.searches.count, searches)
    }

    func testAnotherAppLanguageRebuildsOnOpening() async {
        let world = World()
        world.configureSuccess()
        store.replace(stories: [TestStory.make()], brief: "Old brief", language: "en", now: t0)
        clock.now = t0.addingTimeInterval(2 * 3_600)
        let engine = world.engine(store: store, clock: clock)

        engine.autoRefreshIfNeeded(language: "zh-Hans")
        await engine.waitForFinish()

        XCTAssertEqual(store.generatedLanguage, "zh-Hans")
        XCTAssertEqual(store.stories.count, 3)
    }

    // MARK: Hidden sources

    func testAHiddenSourceIsNotFetchedAgain() async {
        let world = World()
        world.configureSuccess(hits: 4)
        let hiddenURL = "https://alpha.example.com/a"
        store.replace(stories: [TestStory.make(url: hiddenURL)], brief: "Old brief", language: "en", now: t0)
        store.hide(store.stories[0].id)
        let engine = world.engine(store: store, clock: clock)

        engine.refresh(language: "en")
        await engine.waitForFinish()

        XCTAssertFalse(world.web.fetches.contains(hiddenURL))
        XCTAssertEqual(store.stories.count, 3)
    }

}

/// A build's moving parts, wired to fakes, with one successful world to start from.
@MainActor
private final class World {
    let web = FakeFeedWeb()
    let model = FakeFeedModel()

    static let brief = "A quiet week in agents, tools and the night sky"

    static let headlines = [
        "A small agent with big ambitions",
        "A quiet week of tools and notes",
        "A wider window on the night sky",
    ]
    static let leads = [
        "The magazine walks through how small agents handle everyday tool use, one careful step at a time.",
        "A maker looks back at the tools that stayed on the desk and the ones that quietly left after a week.",
        "An observer spends a clear night watching the sky and writes down what a wider window changes.",
    ]
    static let summaries = [
        "The piece follows a single agent through a week of small chores, showing where it helps and where a person still needs to step in with judgment.",
        "The writer compares a crowded shelf of tools with the few that survived daily use, and explains why simple ones keep their place while clever ones fade.",
        "A patient night of watching turns into a short essay about what better instruments change and what they cannot, with notes on the quiet between discoveries.",
    ]

    static let pageText = """
    The quick brown fox jumps over the lazy dog while the quiet river keeps running through the old \
    town. Small agents handle everyday tool use in careful steps, one after another, and the people \
    who watch them learn where judgment still matters more than speed. A small agent with a list of \
    quiet chores can finish a surprising amount of work, though a person still needs to check the \
    final result before it leaves the desk. The week ends with fewer open tabs and a calmer morning, \
    which the guide treats as the real measure of a good tool. The tools that stayed are the ones \
    that asked for the least attention and gave the most back, and the night sky rewards whoever \
    keeps watching long enough to notice the small changes between one clear evening and the next.
    """

    static let hitURLs = [
        "https://alpha.example.com/a",
        "https://beta.example.com/b",
        "https://gamma.example.com/c",
        "https://delta.example.com/d",
    ]

    static func page(_ url: String, picture: Bool = false) -> FeedPageContent {
        let images = picture
            ? [FeedPageImage(url: "https://cdn.example.com/pic.jpg", alt: "A desk",
                             width: 1_200, height: 800, isLead: false)]
            : []
        return FeedPageContent(url: url, canonicalURL: url, title: "A field guide to small agents",
                               siteName: "Example Review", siteIconURL: nil, publishedAt: nil,
                               updatedAt: nil, paragraphs: [pageText], images: images,
                               text: pageText, topicID: nil)
    }

    func configureSuccess(hits: Int = 3, withPicture: Bool = false) {
        let urls = Array(Self.hitURLs.prefix(hits))
        web.searchResults = urls.enumerated().map { index, url in
            FeedSearchHit(title: "A field guide number \(index + 1)", url: url, snippet: "", topicID: nil)
        }
        for url in urls { web.pages[url] = Self.page(url, picture: withPicture) }
        model.replies = [authorReply(count: 3, hero: withPicture ? "I1" : nil)]
    }

    func authorReply(count: Int = 3, hero: String? = nil) -> String {
        let stories: [[String: Any]] = (0..<count).map { index in
            var story: [String: Any] = [
                "emoji": "🤖",
                "headline": Self.headlines[index % Self.headlines.count],
                "lead": Self.leads[index % Self.leads.count],
                "summary": Self.summaries[index % Self.summaries.count],
                "source": ["evidence": "E\(index + 1)"],
                "body": [],
                "topics": [],
            ]
            if index == 0, let hero { story["heroImage"] = hero }
            return story
        }
        let root: [String: Any] = ["version": 1, "brief": Self.brief, "stories": stories]
        let data = try! JSONSerialization.data(withJSONObject: root)
        return String(decoding: data, as: UTF8.self)
    }

    static func existingProfile(now: Date) -> InterestProfile {
        let agents = InterestTopic(id: "t-agents", name: "Agents", keywords: ["agents"], weight: 0.8,
                                   feedback: 0, evidenceCount: 2, origin: .model, ownerEdited: false,
                                   dampenedAt: nil)
        let space = InterestTopic(id: "t-space", name: "Space", keywords: ["astronomy"], weight: 0.6,
                                  feedback: 0, evidenceCount: 2, origin: .model, ownerEdited: false,
                                  dampenedAt: nil)
        return InterestProfile(updatedAt: now, language: "en", brief: "What I follow", briefEdited: false,
                               signalsDigest: "d", topics: [agents, space], suppressed: [])
    }

    func engine(store: FeedStore, profiles: InterestProfileStore? = nil, clock: Clock,
                images: any FeedImageFilling = FakeFeedImages(),
                signals: FeedSignals? = nil) -> FeedEngine {
        FeedEngine(store: store,
                   profiles: profiles ?? InterestProfileStore(sample: true),
                   web: web,
                   model: model,
                   images: images,
                   signals: { signals ?? FeedSignals(lines: ["[goal] Ship the reading app"], digest: "d",
                                                     sessionCount: 0, noteCount: 0, characterCount: 20) },
                   now: { clock.now })
    }
}

private final class Clock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@MainActor
final class FakeFeedWeb: FeedWebReading {
    var searchResults: [FeedSearchHit] = []
    var pages: [String: FeedPageContent] = [:]
    var searchError: FeedWebError?
    /// Fails the next search once, then searches normally.
    var searchErrorOnce: FeedWebError?
    var fetchErrors: [String: FeedWebError] = [:]
    private(set) var searches: [String] = []
    private(set) var fetches: [String] = []

    func search(_ query: String, language: String) async throws -> [FeedSearchHit] {
        searches.append(query)
        if let error = searchErrorOnce {
            searchErrorOnce = nil
            throw error
        }
        if let searchError { throw searchError }
        return searchResults
    }

    func fetch(_ url: String, topicID: String?) async throws -> FeedPageContent {
        fetches.append(url)
        if let error = fetchErrors[url] { throw error }
        guard let page = pages[url] else { throw FeedWebError.emptyPage }
        return page
    }

    func cancel() {}
}

@MainActor
final class FakeFeedModel: FeedModelCompleting {
    var canRun = true
    var replies: [String] = []
    var slow = false
    private(set) var prompts: [String] = []
    /// How many tool-enabled calls were made, and the tools each one offered: a build that read enough
    /// pages must never take the gathering path.
    private(set) var toolRounds = 0
    private(set) var offeredTools: [[String]] = []
    /// What a tool-enabled call does before it answers. The test drives the feed's real tools through
    /// `perform`, so the pages it opens are the pages the validator will check the stories against.
    var gather: (@MainActor ([ToolSpec], @MainActor (ToolCall) async -> NivoCore.ToolAnswer) async -> String)?

    func complete(_ prompt: String, instructions: String, timeout: TimeInterval) async throws -> String {
        prompts.append(prompt)
        if slow { try await Task.sleep(nanoseconds: 60_000_000_000) }
        guard !replies.isEmpty else { throw FeedModelClient.Failure.failed("No reply was queued.") }
        return replies.removeFirst()
    }

    func complete(_ prompt: String, instructions: String, timeout: TimeInterval, maxTurns: Int,
                  tools: [ToolSpec],
                  perform: @escaping @MainActor (ToolCall) async -> NivoCore.ToolAnswer) async throws -> String {
        toolRounds += 1
        offeredTools.append(tools.map(\.name))
        prompts.append(prompt)
        if slow { try await Task.sleep(nanoseconds: 60_000_000_000) }
        if let gather { return await gather(tools, perform) }
        guard !replies.isEmpty else { throw FeedModelClient.Failure.failed("No reply was queued.") }
        return replies.removeFirst()
    }

    func cancel() {}
}

private struct FakeFeedImages: FeedImageFilling {
    var stripImages = false

    func prepare(stories: [FeedStory], cache: URL) async -> [FeedStory] {
        guard stripImages else { return stories }
        return stories.map { original in
            var story = original
            story.images = []
            story.body.removeAll { $0.kind == .image }
            return story
        }
    }
}

private enum TestStory {
    static func make(url: String = "https://old.example.com/a", title: String = "The saved page") -> FeedStory {
        let source = FeedSource(url: url, siteName: "Example", title: title, kind: .article,
                                publishedAt: nil, updatedAt: nil, extraPills: [], iconFile: nil)
        return FeedStory(id: FeedURL.storyID(url: url), emoji: "🤖", symbol: nil,
                         headline: "The saved headline", leadSourceName: "Example",
                         leadText: "The saved lead", summary: "The saved summary", source: source,
                         images: [], body: [], topics: [], generatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                         liked: false, read: false)
    }
}
