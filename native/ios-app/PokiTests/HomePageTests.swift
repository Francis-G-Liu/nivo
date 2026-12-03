import SwiftUI
import UIKit
import XCTest
@testable import Poki

/// The Home area's pages, as the screen reader and the automation tree find them: the dashboard with
/// its prompt and its sections, and each page with the sample data (`sample: true`, never saved).
@MainActor
final class HomePageTests: XCTestCase {
    private var model: AppModel!
    private var chat: ChatModel!

    override func setUp() async throws {
        model = AppModel(launcher: FakeLauncher(), pairer: FakePairing())
        chat = ChatModel(app: model)
    }

    override func tearDown() async throws {
        chat = nil
        model = nil
    }

    func testHomeDashboardShowsThePromptAndItsSections() async throws {
        let view = HomeDashboardView(
            goals: GoalStore(sample: true),
            ideas: IdeaStore(sample: true),
            spaces: SpaceStore(sample: true),
            run: { _ in },
            openSession: { _ in },
            openSessions: {},
            openSettings: { _ in }
        )
        let window = try show(NavigationStack { view })
        defer { window.isHidden = true }

        await waitFor("home.prompt", in: window)
        XCTAssertNotNil(Self.element("home.prompt", in: window), "the prompt field is missing; the page has \(Self.described(window))")
        for identifier in ["home.status", "home.tasks", "home.ideas", "home.spaces", "home.memory"] {
            XCTAssertNotNil(Self.element(identifier, in: window), "\(identifier) is missing; the page has \(Self.described(window))")
        }
        XCTAssertNotNil(Self.element("home.prompt.send", in: window), "the send button is missing; the page has \(Self.described(window))")
    }

    /// The dock holds Muse's pages with the feed added, the chat first, and a mark takes the page it
    /// names. Muse's phone UI puts this bar at the page's bottom edge; the pages keep their last row
    /// clear of it.
    func testHomeDockShowsEveryPageAndSelectsTheOneTapped() async throws {
        var picked: HomeRoute?
        let window = try show(HomeDock(selected: .chat) { picked = $0 })
        defer { window.isHidden = true }

        await waitFor("home.dock.library", in: window)
        for identifier in ["home.dock.chat", "home.dock.feed", "home.dock.library", "home.dock.ideas", "home.dock.tasks", "home.dock.spaces"] {
            XCTAssertNotNil(Self.element(identifier, in: window),
                            "\(identifier) is missing; the dock has \(Self.described(window))")
        }
        let feed = try XCTUnwrap(Self.element("home.dock.feed", in: window))
        XCTAssertTrue(feed.accessibilityActivate(), "the Feed mark did not take a tap")
        XCTAssertEqual(picked, .feed)

        let library = try XCTUnwrap(Self.element("home.dock.library", in: window))
        XCTAssertTrue(library.accessibilityActivate(), "the Library mark did not take a tap")
        XCTAssertEqual(picked, .library)

        let chat = try XCTUnwrap(Self.element("home.dock.chat", in: window))
        XCTAssertTrue(chat.accessibilityActivate(), "the Chat mark did not take a tap")
        XCTAssertEqual(picked, .chat, "the first mark is the chat's")
    }

    /// The page the app opens on carries the dock under the message field: every mark with the
    /// chat's own selected, so the other pages are a tap away from the launch page.
    func testTheChatPageCarriesTheDockUnderTheMessageField() async throws {
        var picked: HomeRoute?
        let window = try show(NavigationStack {
            ChatView(openVoice: {}, openSetup: {}, openModel: {}, openPage: { picked = $0 })
        })
        defer { window.isHidden = true }

        await waitFor("home.dock.chat", in: window)
        for identifier in ["home.dock.chat", "home.dock.feed", "home.dock.library",
                           "home.dock.ideas", "home.dock.tasks", "home.dock.spaces"] {
            XCTAssertNotNil(Self.element(identifier, in: window),
                            "\(identifier) is missing from the chat page; the page has \(Self.described(window))")
        }

        let library = try XCTUnwrap(Self.element("home.dock.library", in: window))
        XCTAssertTrue(library.accessibilityActivate(), "the Library mark did not take a tap on the chat page")
        XCTAssertEqual(picked, .library)
    }

    func testTasksPageShowsASampleGoalAndItsSteps() async throws {
        let view = TasksPage(goals: GoalStore(sample: true), canRun: true, run: { _ in })
        let window = try show(NavigationStack { view })
        defer { window.isHidden = true }

        await waitFor("tasks.newGoal", in: window)
        XCTAssertNotNil(Self.element("tasks.newGoal", in: window), "the new-goal field is missing; the page has \(Self.described(window))")
        XCTAssertNotNil(Self.element("tasks.addGoal", in: window), "the Add Task button is missing; the page has \(Self.described(window))")
        XCTAssertNotNil(Self.label(containing: AppLocalization.text(LocalizedStringResource("Tidy this week’s photos")), in: window),
                        "the sample goal is missing; the page has \(Self.described(window))")
    }

    func testIdeasPageShowsTheCatalogueAndTheSavedFilter() async throws {
        let view = IdeasPage(ideas: IdeaStore(sample: true), canRun: true, run: { _ in })
        let window = try show(NavigationStack { view })
        defer { window.isHidden = true }

        await waitFor("ideas.card.screen", in: window)
        XCTAssertNotNil(Self.element("ideas.card.screen", in: window), "the saved idea is missing; the page has \(Self.described(window))")
        XCTAssertNotNil(Self.element("ideas.filter.saved", in: window), "the Saved chip is missing; the page has \(Self.described(window))")
        XCTAssertNotNil(Self.element("ideas.save.screen", in: window), "the bookmark is missing; the page has \(Self.described(window))")
    }

    func testSpacesPageShowsTheSampleSpacesAndRunsThem() async throws {
        let view = SpacesPage(spaces: SpaceStore(sample: true), canRun: true, run: { _ in })
        let window = try show(NavigationStack { view })
        defer { window.isHidden = true }

        await waitFor("spaces.newPrompt", in: window)
        XCTAssertNotNil(Self.element("spaces.newPrompt", in: window), "the new-space field is missing; the page has \(Self.described(window))")
        XCTAssertNotNil(Self.label(containing: AppLocalization.text(LocalizedStringResource("Morning briefing")), in: window),
                        "the sample space is missing; the page has \(Self.described(window))")
        XCTAssertNotNil(Self.label(containing: "Run", in: window), "no Run button; the page has \(Self.described(window))")
    }

    func testLibraryPageShowsTheSavedIdeas() async throws {
        let view = LibraryPage(
            ideas: IdeaStore(sample: true),
            favorites: FavoriteSessions(sample: true),
            spaces: SpaceStore(sample: true),
            canRun: true,
            run: { _ in },
            openSession: { _ in }
        )
        let window = try show(NavigationStack { view })
        defer { window.isHidden = true }

        await waitFor("library.tab.ideas", in: window)
        XCTAssertNotNil(Self.element("library.idea.screen", in: window), "the saved idea is missing; the page has \(Self.described(window))")
        for identifier in ["library.tab.chats", "library.tab.spaces"] {
            XCTAssertNotNil(Self.element(identifier, in: window), "\(identifier) is missing; the page has \(Self.described(window))")
        }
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

    /// Waits for the page's first element; SwiftUI builds its accessibility tree after the first frame.
    private func waitFor(_ identifier: String, in window: UIWindow) async {
        let found = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in Self.element(identifier, in: window) != nil },
            object: nil
        )
        await fulfillment(of: [found], timeout: 6)
    }

    // MARK: Finding things in it

    private static func element(_ identifier: String, in root: NSObject) -> NSObject? {
        all(in: root).first { self.identifier(of: $0) == identifier }
    }

    /// The automation identifier, read through KVC: the tree holds views and accessibility elements,
    /// and UIKit declares the property on both without a common Swift supertype here.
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
