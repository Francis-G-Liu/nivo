import SwiftUI
import UIKit
import XCTest
@testable import Nivo

/// The feed page, its sheets and its reader, as VoiceOver and the automation tree find them, with the
/// sample feed (memory only, never saved).
@MainActor
final class FeedPageTests: XCTestCase {
    private var model: AppModel!
    private var chat: ChatModel!
    private var sampleStore: FeedStore!
    private var sampleProfiles: InterestProfileStore!
    private var emptyStore: FeedStore!
    private var folder: URL!
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        model = AppModel(launcher: FakeLauncher(), pairer: FakePairing())
        chat = ChatModel(app: model)
        sampleStore = FeedStore(sample: true)
        sampleProfiles = InterestProfileStore(sample: true)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feed-page-\(UUID().uuidString)")
        folder = root
        suite = "feed-page-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        emptyStore = FeedStore(folder: root.appendingPathComponent("feed"), defaults: defaults, sample: false)
    }

    override func tearDown() async throws {
        chat = nil
        model = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        if let suite { defaults.removePersistentDomain(forName: suite) }
    }

    // MARK: The page

    func testThePageShowsTheSampleStreamUnderTheDockMark() async throws {
        let engine = makeEngine(canRun: true)
        let page = FeedPage(canRun: true, run: { _ in }, openModel: {},
                            store: sampleStore, profiles: sampleProfiles, engine: engine)
            .homeDock(selected: .feed, select: { _ in })
        let window = try show(NavigationStack { page })
        defer { window.isHidden = true }

        await waitFor("feed.title", in: window)
        for identifier in ["feed.title", "feed.interests", "feed.interests.button",
                           "feed.refresh", "feed.brief", "home.dock.feed"] {
            XCTAssertNotNil(Self.element(identifier, in: window),
                            "\(identifier) is missing; the page has \(Self.described(window))")
        }

        let first = try XCTUnwrap(sampleStore.stories.first)
        for identifier in ["feed.story.open.\(first.id)",
                           "feed.like.\(first.id)", "feed.discuss.\(first.id)", "feed.info.\(first.id)"] {
            XCTAssertNotNil(Self.element(identifier, in: window),
                            "\(identifier) is missing; the page has \(Self.described(window))")
        }
        XCTAssertNotNil(Self.label(containing: first.headline, in: window), "the sample headline is missing")
        // The whole card is one link, so VoiceOver reads its source facts with it.
        let open = try XCTUnwrap(Self.element("feed.story.open.\(first.id)", in: window))
        XCTAssertTrue(open.accessibilityLabel?.contains(first.source.siteName) == true,
                      "the source site is not read with the story: \(open.accessibilityLabel ?? "-")")
        XCTAssertTrue(open.accessibilityLabel?.contains(first.source.title) == true,
                      "the source title is not read with the story: \(open.accessibilityLabel ?? "-")")
    }

    func testLikingAStoryUpdatesTheStore() async throws {
        let engine = makeEngine(canRun: true)
        let page = FeedPage(canRun: true, run: { _ in }, openModel: {},
                            store: sampleStore, profiles: sampleProfiles, engine: engine)
        let window = try show(NavigationStack { page })
        defer { window.isHidden = true }

        let first = try XCTUnwrap(sampleStore.stories.first)
        await waitFor("feed.like.\(first.id)", in: window)
        let like = try XCTUnwrap(Self.element("feed.like.\(first.id)", in: window))
        XCTAssertTrue(like.accessibilityActivate(), "the heart did not take a tap")
        XCTAssertTrue(sampleStore.stories[0].liked)

        let again = try XCTUnwrap(Self.element("feed.like.\(first.id)", in: window))
        XCTAssertTrue(again.accessibilityActivate())
        XCTAssertFalse(sampleStore.stories[0].liked)
    }

    func testWithNoModelThePageAsksForOne() async throws {
        let engine = makeEngine(canRun: false, store: emptyStore)
        let page = FeedPage(canRun: false, run: { _ in }, openModel: {},
                            store: emptyStore, profiles: sampleProfiles, engine: engine)
        let window = try show(NavigationStack { page })
        defer { window.isHidden = true }

        await waitFor("feed.empty.model", in: window)
        XCTAssertNotNil(Self.element("feed.empty.model", in: window),
                        "the setup card is missing; the page has \(Self.described(window))")
        XCTAssertNil(Self.element("feed.build", in: window))
        XCTAssertNil(Self.element("feed.status", in: window), "a build started without a model")
        XCTAssertNil(engine.problem, "the setup card must not be replaced by a problem card")
    }

    func testWithAModelThePageStartsTheFirstBuildItself() async throws {
        let web = PageWeb()
        let model = PageModel()
        PageSuccess.configure(web, model)
        let engine = makeEngine(canRun: true, store: emptyStore, web: web, model: model)
        let page = FeedPage(canRun: true, run: { _ in }, openModel: {},
                            store: emptyStore, profiles: sampleProfiles, engine: engine)
        let window = try show(NavigationStack { page })
        defer { window.isHidden = true }

        let first = try XCTUnwrap(PageSuccess.urls.first)
        let identifier = "feed.story.open.\(FeedURL.storyID(url: first))"
        await waitFor(identifier, in: window)

        XCTAssertEqual(emptyStore.stories.count, 3, "the page did not build the first feed on its own")
        XCTAssertNotNil(Self.element(identifier, in: window),
                        "the first story is missing; the page has \(Self.described(window))")
        XCTAssertNil(Self.element("feed.build", in: window), "the empty build button is still on the page")
        XCTAssertNil(Self.element("feed.empty.build", in: window))
    }

    func testWithAutomaticRefreshOffThePageOffersBuildMyFeed() async throws {
        emptyStore.autoRefresh = false
        let engine = makeEngine(canRun: true, store: emptyStore)
        let page = FeedPage(canRun: true, run: { _ in }, openModel: {},
                            store: emptyStore, profiles: sampleProfiles, engine: engine)
        let window = try show(NavigationStack { page })
        defer { window.isHidden = true }

        await waitFor("feed.build", in: window)
        XCTAssertNotNil(Self.element("feed.empty.build", in: window),
                        "the first-build card is missing; the page has \(Self.described(window))")
        let build = try XCTUnwrap(Self.element("feed.build", in: window))
        XCTAssertTrue(build.accessibilityActivate(), "Build My Feed did not take a tap")
        XCTAssertTrue(engine.isRunning, "the tap did not start the build")
    }

    /// Automatic refresh waits out an hour after any attempt. While it waits, an empty feed still
    /// offers the tap, so a failed or stopped first build cannot leave the page inert.
    func testAnEmptyFeedWaitingOutTheAttemptFloorStillOffersBuildMyFeed() async throws {
        emptyStore.recordAttempt(at: Date())
        let engine = makeEngine(canRun: true, store: emptyStore)
        let page = FeedPage(canRun: true, run: { _ in }, openModel: {},
                            store: emptyStore, profiles: sampleProfiles, engine: engine)
        let window = try show(NavigationStack { page })
        defer { window.isHidden = true }

        await waitFor("feed.build", in: window)
        XCTAssertNotNil(Self.element("feed.empty.build", in: window),
                        "the first-build card is missing; the page has \(Self.described(window))")
        let build = try XCTUnwrap(Self.element("feed.build", in: window))
        XCTAssertTrue(build.accessibilityActivate(), "Build My Feed did not take a tap")
        XCTAssertTrue(engine.isRunning, "the tap did not start the build")
        engine.cancel()
    }

    // MARK: Status and problem cards

    func testStatusCardShowsStageProgressAndStops() async throws {
        let engine = makeEngine(canRun: true, store: sampleStore)
        let stage = FeedStage.reading(done: 1, total: 6)
        engine.setPreviewState(isRunning: true, stage: stage)
        let page = FeedPage(canRun: true, run: { _ in }, openModel: {}, isActive: false,
                            store: sampleStore, profiles: sampleProfiles, engine: engine)
        let window = try show(NavigationStack { page })
        defer { window.isHidden = true }

        await waitFor("feed.status", in: window)
        XCTAssertNotNil(Self.label(containing: FeedCopy.stage(stage), in: window),
                        "the reading stage text is missing; the page has \(Self.described(window))")
        XCTAssertNotNil(Self.label(containing: "2 / 6", in: window),
                        "the reading progress counter is missing; the page has \(Self.described(window))")

        let stop = try XCTUnwrap(Self.element("feed.stop", in: window))
        XCTAssertTrue(stop.accessibilityActivate(), "Stop did not take a tap")
        XCTAssertFalse(engine.isRunning, "Stop did not end the run")
        XCTAssertNil(engine.stage)
    }

    func testStatusCardOmitsProgressOutsideSearchAndRead() async throws {
        let engine = makeEngine(canRun: true, store: sampleStore)
        let stage = FeedStage.writing
        engine.setPreviewState(isRunning: true, stage: stage)
        let page = FeedPage(canRun: true, run: { _ in }, openModel: {}, isActive: false,
                            store: sampleStore, profiles: sampleProfiles, engine: engine)
        let window = try show(NavigationStack { page })
        defer { window.isHidden = true }

        await waitFor("feed.status", in: window)
        XCTAssertNotNil(Self.label(containing: FeedCopy.stage(stage), in: window),
                        "the writing stage text is missing; the page has \(Self.described(window))")
        XCTAssertNil(Self.label(containing: " / ", in: window),
                     "unexpected progress counter on non-search/read stage")
        engine.cancel()
    }

    func testProblemCardRoutesNoModelToOpenModel() async throws {
        let engine = makeEngine(canRun: false, store: emptyStore)
        engine.setPreviewState(isRunning: false, problem: .noModel)
        var openedModel = false
        let page = FeedPage(canRun: false, run: { _ in }, openModel: { openedModel = true }, isActive: false,
                            store: emptyStore, profiles: sampleProfiles, engine: engine)
        let window = try show(NavigationStack { page })
        defer { window.isHidden = true }

        await waitFor("feed.problem.action", in: window)
        XCTAssertNil(Self.label(containing: "Your saved feed is below.", in: window))
        let action = try XCTUnwrap(Self.element("feed.problem.action", in: window))
        XCTAssertTrue(action.accessibilityLabel?.contains("Open Settings") == true,
                      "unexpected action label: \(action.accessibilityLabel ?? "-")")
        XCTAssertTrue(action.accessibilityActivate(), "Open Settings did not take a tap")
        XCTAssertTrue(openedModel, "Open Settings did not route to openModel")
    }

    func testProblemCardRoutesNoSignalsToInterestsSheet() async throws {
        emptyStore.autoRefresh = false
        let engine = makeEngine(canRun: true, store: emptyStore)
        engine.setPreviewState(isRunning: false, problem: .noSignals)
        let page = FeedPage(canRun: true, run: { _ in }, openModel: {}, isActive: false,
                            store: emptyStore, profiles: sampleProfiles, engine: engine)
        let window = try show(NavigationStack { page })
        defer { window.isHidden = true }

        await waitFor("feed.problem.action", in: window)
        let action = try XCTUnwrap(Self.element("feed.problem.action", in: window))
        XCTAssertTrue(action.accessibilityLabel?.contains("Add Interests") == true,
                      "unexpected action label: \(action.accessibilityLabel ?? "-")")
        XCTAssertTrue(action.accessibilityActivate(), "Add Interests did not take a tap")
        await waitFor("feed.profile", in: window)
        XCTAssertNotNil(Self.element("feed.profile", in: window),
                        "Add Interests did not open the interests sheet (presented: \(String(describing: window.rootViewController?.presentedViewController)), windows: \(window.windowScene?.windows.count ?? 0))")
    }

    func testProblemCardRoutesNetworkToRefreshAndShowsSavedNote() async throws {
        let engine = makeEngine(canRun: true, store: sampleStore)
        engine.setPreviewState(isRunning: false, problem: .network)
        let page = FeedPage(canRun: true, run: { _ in }, openModel: {}, isActive: false,
                            store: sampleStore, profiles: sampleProfiles, engine: engine)
        let window = try show(NavigationStack { page })
        defer { window.isHidden = true }

        await waitFor("feed.problem.action", in: window)
        XCTAssertNotNil(Self.label(containing: "Your saved feed is below.", in: window),
                        "saved feed note missing when stories exist")
        let action = try XCTUnwrap(Self.element("feed.problem.action", in: window))
        XCTAssertTrue(action.accessibilityLabel?.contains("Try Again") == true,
                      "unexpected action label: \(action.accessibilityLabel ?? "-")")
        XCTAssertTrue(action.accessibilityActivate(), "Try Again did not take a tap")
        XCTAssertTrue(engine.isRunning, "Try Again did not start a refresh")
        engine.cancel()
    }

    // MARK: The info sheet

    func testNotInterestedHidesTheStoryAndQuietsItsInterest() async throws {
        let story = try XCTUnwrap(sampleStore.stories.first)
        let topicID = try XCTUnwrap(story.topics.first?.id)
        let window = try show(FeedInfoSheet(story: story, store: sampleStore, profiles: sampleProfiles))
        defer { window.isHidden = true }

        await waitFor("feed.info.notInterested", in: window)
        XCTAssertNotNil(Self.element("feed.info.hide", in: window))
        XCTAssertNotNil(Self.element("feed.info.disclosure", in: window))
        let button = try XCTUnwrap(Self.element("feed.info.notInterested", in: window))
        XCTAssertTrue(button.accessibilityActivate(), "Not Interested did not take a tap")

        XCTAssertFalse(sampleStore.stories.contains { $0.id == story.id })
        XCTAssertEqual(sampleStore.stories.count, 3)
        XCTAssertNotNil(sampleProfiles.profile?.topics.first { $0.id == topicID }?.dampenedAt,
                        "the interest was not quieted")
    }

    // MARK: The discuss sheet

    func testStartingADiscussionCarriesTheStoryAndTheQuestion() async throws {
        let story = try XCTUnwrap(sampleStore.stories.dropFirst().first)
        var started: String?
        let window = try show(FeedDiscussSheet(story: story, canRun: true, run: { started = $0 }))
        defer { window.isHidden = true }

        await waitFor("feed.discuss.start", in: window)
        let suggestion = try XCTUnwrap(Self.element("feed.discuss.suggestion.1", in: window))
        XCTAssertTrue(suggestion.accessibilityActivate(), "a suggested question did not take a tap")
        let start = try XCTUnwrap(Self.element("feed.discuss.start", in: window))
        XCTAssertTrue(start.accessibilityActivate(), "Start Discussion did not take a tap")

        let prompt = try XCTUnwrap(started)
        XCTAssertTrue(prompt.contains(story.headline), "the story's headline is not in the conversation")
        XCTAssertTrue(prompt.contains(AppLocalization.text(LocalizedStringResource("What's still uncertain?"))),
                      "the chosen question is not in the conversation")
    }

    func testStartingADiscussionWaitsWhileNivoIsRunning() async throws {
        let story = try XCTUnwrap(sampleStore.stories.first)
        var started: String?
        let window = try show(FeedDiscussSheet(story: story, canRun: false, run: { started = $0 }))
        defer { window.isHidden = true }

        await waitFor("feed.discuss.start", in: window)
        let start = try XCTUnwrap(Self.element("feed.discuss.start", in: window))
        _ = start.accessibilityActivate()
        XCTAssertNil(started, "a discussion started while Nivo was busy")
    }

    // MARK: The interests sheet

    func testTheInterestsSheetShowsTheProfileAndItsControls() async throws {
        let engine = makeEngine(canRun: true)
        let window = try show(FeedInterestsSheet(store: sampleStore, profiles: sampleProfiles, engine: engine))
        defer { window.isHidden = true }

        await waitFor("feed.profile", in: window)
        for identifier in ["feed.profile.brief", "feed.profile.newTopic", "feed.profile.add",
                           "feed.profile.autoRefresh", "feed.profile.privacy",
                           "feed.profile.rebuild", "feed.profile.clear"] {
            XCTAssertNotNil(Self.element(identifier, in: window),
                            "\(identifier) is missing; the sheet has \(Self.described(window))")
        }
        let firstTopic = try XCTUnwrap(sampleProfiles.profile?.topics.first)
        XCTAssertNotNil(Self.element("feed.profile.topic.\(firstTopic.id)", in: window),
                        "the first interest is missing; the sheet has \(Self.described(window))")
        XCTAssertNotNil(Self.label(containing: firstTopic.name, in: window))
    }

    // MARK: The reader

    func testTheReaderShowsTheStoryAndMarksItRead() async throws {
        let story = try XCTUnwrap(sampleStore.stories.first)
        let window = try show(NavigationStack {
            FeedReaderView(storyID: story.id, store: sampleStore, profiles: sampleProfiles)
        })
        defer { window.isHidden = true }

        await waitFor("feed.reader.title", in: window)
        XCTAssertNotNil(Self.element("feed.reader.source", in: window),
                        "the source line is missing; the reader has \(Self.described(window))")
        XCTAssertNotNil(Self.element("feed.reader.footer", in: window),
                        "the source card footer is missing; the reader has \(Self.described(window))")
        XCTAssertNotNil(Self.label(containing: story.headline, in: window))
        XCTAssertTrue(sampleStore.stories[0].read, "opening the story did not mark it read")
    }

    func testTheReaderSaysWhenTheStoryIsGone() async throws {
        let window = try show(NavigationStack {
            FeedReaderView(storyID: "s-missing", store: sampleStore, profiles: sampleProfiles)
        })
        defer { window.isHidden = true }

        await waitFor("feed.reader.missing", in: window)
        XCTAssertNotNil(Self.element("feed.reader.missing", in: window),
                        "the missing-story card is absent; the reader has \(Self.described(window))")
    }

    // MARK: Pieces

    private func makeEngine(canRun: Bool, store: FeedStore? = nil,
                            web: PageWeb? = nil, model: PageModel? = nil) -> FeedEngine {
        // Created here, on the main actor: a main-actor default argument would run nonisolated.
        let web = web ?? PageWeb()
        let model = model ?? PageModel()
        model.canRun = canRun
        return FeedEngine(store: store ?? sampleStore,
                          profiles: sampleProfiles,
                          web: web,
                          model: model,
                          images: PageImages(),
                          signals: { FeedSignals(lines: [], digest: "", sessionCount: 0,
                                                 noteCount: 0, characterCount: 0) },
                          now: { Date() })
    }

    // MARK: The test window

    private func show<Content: View>(_ content: Content) throws -> UIWindow {
        let accessibility = try XCTUnwrap(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        addTeardownBlock { dlclose(accessibility) }
        let isEnabled = unsafeBitCast(try XCTUnwrap(dlsym(accessibility, "_AXSAutomationEnabled")), to: (@convention(c) () -> Int32).self)
        let setEnabled = unsafeBitCast(try XCTUnwrap(dlsym(accessibility, "_AXSSetAutomationEnabled")), to: (@convention(c) (Int32) -> Void).self)
        let previous = isEnabled()
        setEnabled(1)
        addTeardownBlock { setEnabled(previous) }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = UIHostingController(rootView: content
            .environment(model)
            .environment(chat)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.accessibilityEnabled, true))
        window.makeKeyAndVisible()
        UIAccessibility.post(notification: .screenChanged, argument: window.rootViewController?.view)
        return window
    }

    private func waitFor(_ identifier: String, in window: UIWindow) async {
        // A sheet's first layout after the preceding tests have made and hidden their windows can
        // take longer than a fresh launch; six seconds was too tight once the whole class runs.
        let found = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in Self.element(identifier, in: window) != nil },
            object: nil
        )
        await fulfillment(of: [found], timeout: 10)
    }

    private static func element(_ identifier: String, in root: NSObject) -> NSObject? {
        all(in: root).first { self.identifier(of: $0) == identifier }
    }

    private static func identifier(of item: NSObject) -> String? {
        guard item.responds(to: NSSelectorFromString("accessibilityIdentifier")) else { return nil }
        return item.value(forKey: "accessibilityIdentifier") as? String
    }

    private static func label(containing text: String, in root: NSObject) -> NSObject? {
        all(in: root).first { $0.accessibilityLabel?.contains(text) == true }
    }

    private static func described(_ root: NSObject) -> [String] {
        all(in: root).map { "\(identifier(of: $0) ?? "-")|\($0.accessibilityLabel ?? "-")" }
    }

    private static func all(in root: NSObject) -> [NSObject] {
        var pending = [root], found: [NSObject] = []
        var visited = Set<ObjectIdentifier>()
        while let item = pending.popLast() {
            guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
            found.append(item)
            if let view = item as? UIView { pending.append(contentsOf: view.subviews) }
            if let window = item as? UIWindow {
                if let scene = window.windowScene {
                    pending.append(contentsOf: scene.windows)
                }
                if let rootVC = window.rootViewController {
                    var stack: [UIViewController] = [rootVC]
                    while let vc = stack.popLast() {
                        if let view = vc.viewIfLoaded { pending.append(view) }
                        if let presented = vc.presentedViewController { stack.append(presented) }
                        stack.append(contentsOf: vc.children)
                    }
                }
            }
            if let children = item.accessibilityElements { pending.append(contentsOf: children.compactMap { $0 as? NSObject }) }
            let count = item.accessibilityElementCount()
            if count > 0 && count < 1000 {
                for index in 0..<count {
                    if let child = item.accessibilityElement(at: index) as? NSObject { pending.append(child) }
                }
            }
        }
        return found
    }
}

@MainActor
private final class PageWeb: FeedWebReading {
    var searchResults: [FeedSearchHit] = []
    var pages: [String: FeedPageContent] = [:]

    func search(_ query: String, language: String) async throws -> [FeedSearchHit] {
        guard !searchResults.isEmpty else { throw FeedWebError.noResults }
        return searchResults
    }

    func fetch(_ url: String, topicID: String?) async throws -> FeedPageContent {
        guard let page = pages[url] else { throw FeedWebError.emptyPage }
        return page
    }

    func cancel() {}
}

@MainActor
private final class PageModel: FeedModelCompleting {
    var canRun = false
    var reply: String?

    func complete(_ prompt: String, instructions: String, timeout: TimeInterval) async throws -> String {
        guard let reply else { throw FeedModelClient.Failure.noModel }
        return reply
    }

    func cancel() {}
}

private struct PageImages: FeedImageFilling {
    func prepare(stories: [FeedStory], cache: URL) async -> [FeedStory] { stories }
}

/// A first build that succeeds: three pages long enough to read, and one author reply the validator
/// accepts as is. No digits, so every claim checks out against the page text.
private enum PageSuccess {
    static let urls = [
        "https://alpha.example.com/a",
        "https://beta.example.com/b",
        "https://gamma.example.com/c",
    ]

    static let pageText = """
    A small agent spent the week sorting notes and reading the web for its owner, one careful step at \
    a time, and the guide follows every change it made to the desk. The tools that stayed were the \
    simple ones, the writer says, because they asked for the least attention and gave the most back, \
    while the clever ones faded once the novelty wore off. A clear night at the observatory rewards \
    whoever keeps watching, and the short essay explains what better instruments change and what \
    they cannot, with quiet notes on the long gaps between discoveries and the calm that follows a \
    long week of small repairs and patient reading on the quiet web.
    """

    static let authorReply = """
    {
      "version": 1,
      "brief": "A quiet week of agents and the night sky",
      "stories": [
        {
          "emoji": "🤖",
          "headline": "A small agent sorts a week of notes",
          "lead": "The guide follows a small agent through a week of quiet chores and shows where a person still needs to step in.",
          "summary": "The piece walks through every change the agent made to the desk, from reading the web to sorting notes, and explains why the simple tools stayed while the clever ones faded once the novelty wore off.",
          "source": { "evidence": "E1" },
          "body": [],
          "topics": []
        },
        {
          "emoji": "🧰",
          "headline": "The tools that quietly stayed on the desk",
          "lead": "A writer compares a crowded shelf of tools with the few that survived daily use and explains why simple ones keep their place.",
          "summary": "The essay looks back at the tools that stayed and the ones that left after a week, and it argues that the ones asking for the least attention gave the most back in return.",
          "source": { "evidence": "E2" },
          "body": [],
          "topics": []
        },
        {
          "emoji": "🔭",
          "headline": "A wider window on the night sky",
          "lead": "An observer spends a clear night at the observatory and writes down what better instruments change and what they cannot.",
          "summary": "A patient night of watching turns into a short essay about the quiet gaps between discoveries, and about what a wider window on the sky changes for the people who keep watching.",
          "source": { "evidence": "E3" },
          "body": [],
          "topics": []
        }
      ]
    }
    """

    @MainActor
    static func configure(_ web: PageWeb, _ model: PageModel) {
        web.searchResults = urls.map { url in
            FeedSearchHit(title: "A field guide to small agents", url: url, snippet: "", topicID: nil)
        }
        for url in urls {
            web.pages[url] = FeedPageContent(url: url, canonicalURL: url,
                                             title: "A field guide to small agents",
                                             siteName: "Example Review", siteIconURL: nil,
                                             publishedAt: nil, updatedAt: nil,
                                             paragraphs: [pageText], images: [],
                                             text: pageText, topicID: nil)
        }
        model.reply = authorReply
    }
}
