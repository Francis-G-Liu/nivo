import XCTest
@testable import Poki

/// The feed's one file: what is kept between launches, what a refresh carries over, and what the
/// sample feed must never write.
@MainActor
final class FeedStoreTests: XCTestCase {
    private var folder: URL!
    private var suite: String!
    private var defaults: UserDefaults!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("feed-store-\(UUID().uuidString)")
        suite = "feed-store-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    private func story(url: String = "https://example.com/a", title: String = "A page") -> FeedStory {
        let source = FeedSource(url: url, siteName: "Example", title: title, kind: .article,
                                publishedAt: t0, updatedAt: nil, extraPills: [], iconFile: nil)
        return FeedStory(id: FeedURL.storyID(url: url), emoji: "🤖", symbol: nil,
                         headline: "A headline", leadSourceName: "Example", leadText: "A lead",
                         summary: "A summary", source: source, images: [], body: [], topics: [],
                         generatedAt: t0, liked: false, read: false)
    }

    func testABuildAndItsMarksSurviveRelaunch() {
        let store = FeedStore(folder: folder, defaults: defaults, sample: false)
        store.replace(stories: [story()], brief: "Today's brief", language: "en", now: t0)
        XCTAssertTrue(store.toggleLike(store.stories[0].id))
        store.markRead(store.stories[0].id)

        let reopened = FeedStore(folder: folder, defaults: defaults, sample: false)
        XCTAssertEqual(reopened.stories.count, 1)
        XCTAssertEqual(reopened.brief, "Today's brief")
        XCTAssertEqual(reopened.generatedLanguage, "en")
        XCTAssertEqual(reopened.lastRefreshAt, t0)
        XCTAssertTrue(reopened.stories[0].liked)
        XCTAssertTrue(reopened.stories[0].read)

        // The same source comes back after a refresh with the owner's marks, even though the new
        // story object says it is neither liked nor read.
        let again = story(title: "A page, updated")
        reopened.replace(stories: [again], brief: "New brief", language: "en", now: t0.addingTimeInterval(60))
        XCTAssertEqual(reopened.stories.count, 1)
        XCTAssertTrue(reopened.stories[0].liked)
        XCTAssertTrue(reopened.stories[0].read)
        XCTAssertEqual(reopened.stories[0].source.title, "A page, updated")
    }

    func testAHiddenStoryDoesNotComeBack() {
        let store = FeedStore(folder: folder, defaults: defaults, sample: false)
        store.replace(stories: [story()], brief: "", language: "en", now: t0)
        store.hide(store.stories[0].id)
        XCTAssertTrue(store.stories.isEmpty)

        let reopened = FeedStore(folder: folder, defaults: defaults, sample: false)
        XCTAssertTrue(reopened.hiddenURLs["https://example.com/a"] != nil)
        reopened.replace(stories: [story()], brief: "", language: "en", now: t0.addingTimeInterval(60))
        XCTAssertTrue(reopened.stories.isEmpty, "a hidden source came back on refresh")
    }

    func testDuplicateSourcesKeepTheFirstStory() {
        let store = FeedStore(folder: folder, defaults: defaults, sample: false)
        store.replace(stories: [story(title: "First"), story(title: "Second")], brief: "", language: "en", now: t0)
        XCTAssertEqual(store.stories.count, 1)
        XCTAssertEqual(store.stories[0].source.title, "First")
    }

    func testTheSampleFeedNeverWrites() {
        let store = FeedStore(folder: folder, defaults: defaults, sample: true)
        XCTAssertFalse(store.stories.isEmpty)
        store.replace(stories: [story()], brief: "Sample", language: "en", now: t0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("feed.json").path))
        XCTAssertTrue(store.toggleLike(store.stories[0].id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("feed.json").path))
    }

    func testACorruptedFileReadsAsAnEmptyFeed() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: folder.appendingPathComponent("feed.json"))
        let store = FeedStore(folder: folder, defaults: defaults, sample: false)
        XCTAssertTrue(store.stories.isEmpty)
        XCTAssertNil(store.lastRefreshAt)
    }

    func testRefreshIsDueOnlyWhenStaleInTheAppLanguageAndSwitchedOn() {
        let store = FeedStore(folder: folder, defaults: defaults, sample: false)
        XCTAssertTrue(store.needsRefresh(now: t0, language: "en", autoRefresh: true))
        XCTAssertFalse(store.needsRefresh(now: t0, language: "en", autoRefresh: false))

        store.replace(stories: [story()], brief: "", language: "en", now: t0)
        XCTAssertFalse(store.needsRefresh(now: t0.addingTimeInterval(5 * 3_600), language: "en", autoRefresh: true))
        XCTAssertTrue(store.needsRefresh(now: t0.addingTimeInterval(7 * 3_600), language: "en", autoRefresh: true))
        XCTAssertTrue(store.needsRefresh(now: t0.addingTimeInterval(60), language: "zh-Hans", autoRefresh: true))
    }

    func testAnEmptyStoreHasNotBeenBuiltButIsDue() {
        let store = FeedStore(folder: folder, defaults: defaults, sample: false)
        XCTAssertFalse(store.hasBuilt)
        XCTAssertTrue(store.needsRefresh(now: t0, language: "en", autoRefresh: true),
                      "an empty feed is always due, so the page can build it itself")
    }

    func testAFailedFirstAttemptCountsAsBuilt() {
        let store = FeedStore(folder: folder, defaults: defaults, sample: false)
        store.recordAttempt(at: t0)
        XCTAssertTrue(store.hasBuilt, "an attempt that failed still counts as an attempt")
        XCTAssertTrue(store.stories.isEmpty)
        XCTAssertEqual(store.lastAttemptAt, t0)
    }

    func testRecordAttemptMarksTheFeedAsTriedWithoutReplacingIt() {
        let store = FeedStore(folder: folder, defaults: defaults, sample: false)
        store.replace(stories: [story()], brief: "Brief", language: "en", now: t0)
        let later = t0.addingTimeInterval(600)
        store.recordAttempt(at: later)
        XCTAssertEqual(store.lastAttemptAt, later)
        XCTAssertEqual(store.brief, "Brief")
        XCTAssertEqual(store.stories.count, 1)
    }

    func testClearForgetsTheFileAndEveryMark() {
        let store = FeedStore(folder: folder, defaults: defaults, sample: false)
        store.replace(stories: [story()], brief: "Brief", language: "en", now: t0)
        store.toggleLike(store.stories[0].id)
        store.clear()
        XCTAssertTrue(store.stories.isEmpty)
        XCTAssertTrue(store.likedURLs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("feed.json").path))
    }

    func testTheAutoRefreshSwitchIsStored() {
        defaults.set(true, forKey: FeedStore.autoRefreshKey)
        XCTAssertTrue(FeedStore(folder: folder, defaults: defaults, sample: false).autoRefresh)
        defaults.set(false, forKey: FeedStore.autoRefreshKey)
        XCTAssertFalse(FeedStore(folder: folder, defaults: defaults, sample: false).autoRefresh)
    }
}
