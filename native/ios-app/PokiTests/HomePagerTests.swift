import SwiftUI
import UIKit
import XCTest
@testable import Poki

/// The app's first level: the six dock pages are peers, one tab each, so moving between the chat and
/// the feed (or any other page) is the system's immediate tab switch rather than a push, and every
/// page in front leads with the conversations button. The house button and the drawer's Home row are
/// gone.
@MainActor
final class HomePagerTests: XCTestCase {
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

    func testTheDockPagesAreTheSixPeersInTheDocksOrder() {
        XCTAssertEqual(HomeRoute.dockPages, [.chat, .feed, .library, .ideas, .tasks, .spaces])
        for route in HomeRoute.dockPages {
            XCTAssertTrue(route.isDockPage, "\(route) is on the dock and must be a tab page")
        }
        XCTAssertFalse(HomeRoute.home.isDockPage, "the legacy Home dashboard is not a dock page")
        XCTAssertFalse(HomeRoute.session("s").isDockPage)
        XCTAssertFalse(HomeRoute.feedStory("story").isDockPage)
    }

    /// A child opens over the tab it belongs to, so switching tabs keeps it on that tab's stack.
    func testChildrenOpenOverTheirOwnTab() {
        XCTAssertEqual(HomeRoute.tab(owning: .chat), .chat)
        XCTAssertEqual(HomeRoute.tab(owning: .feed), .feed)
        XCTAssertEqual(HomeRoute.tab(owning: .feedStory("story")), .feed)
        for route: HomeRoute in [.session("s"), .voice, .setup, .home] {
            XCTAssertEqual(HomeRoute.tab(owning: route), .chat, "\(route) opens over the chat")
        }
    }

    /// A page at the app's first level leads with the conversations button, and that button really
    /// opens the drawer. On the old stack the page had the system back chevron instead.
    func testTheFeedPageLeadsWithTheConversationsButton() async throws {
        let defaults = UserDefaults.standard
        let savedScreen = defaults.object(forKey: "pokiScreen")
        let savedAuto = defaults.object(forKey: FeedStore.autoRefreshKey)
        // Launch straight onto the feed, and leave the shared store alone: no feed build runs in a test.
        defaults.set("feed", forKey: "pokiScreen")
        defaults.set(false, forKey: FeedStore.autoRefreshKey)
        defer {
            if let savedScreen { defaults.set(savedScreen, forKey: "pokiScreen") } else { defaults.removeObject(forKey: "pokiScreen") }
            if let savedAuto { defaults.set(savedAuto, forKey: FeedStore.autoRefreshKey) } else { defaults.removeObject(forKey: FeedStore.autoRefreshKey) }
        }

        let window = try show(RootView())
        defer { window.isHidden = true }

        await waitFor("feed.page", in: window)
        XCTAssertNil(Self.element("chat.home", in: window), "the chat's house button is gone")
        XCTAssertNil(Self.element("threads.home", in: window), "the drawer has no Home row")
        let threads = try XCTUnwrap(Self.element("page.threads", in: window),
                                    "the feed page must lead with the conversations button; it has \(Self.described(window))")
        XCTAssertTrue(threads.accessibilityActivate(), "the conversations button did not take a tap")
        await waitFor("threads.newChat", in: window)
        XCTAssertNotNil(Self.element("threads.newChat", in: window), "the conversations did not open over the feed")
    }

    /// The chat carries its own floating conversations button, no house; its drawer lists only
    /// conversations.
    func testTheChatHasNoHouseButtonAndTheDrawerHasNoHomeRow() async throws {
        let defaults = UserDefaults.standard
        let savedScreen = defaults.object(forKey: "pokiScreen")
        defaults.removeObject(forKey: "pokiScreen")
        defer {
            if let savedScreen { defaults.set(savedScreen, forKey: "pokiScreen") } else { defaults.removeObject(forKey: "pokiScreen") }
        }

        let window = try show(RootView())
        defer { window.isHidden = true }

        await waitFor("chat.threads", in: window)
        XCTAssertNil(Self.element("chat.home", in: window), "the house button must be gone from the chat's top bar")
        let threads = try XCTUnwrap(Self.element("chat.threads", in: window))
        XCTAssertTrue(threads.accessibilityActivate(), "the chat's conversations button did not take a tap")
        await waitFor("threads.newChat", in: window)
        XCTAssertNotNil(Self.element("threads.newChat", in: window), "the conversations did not open")
        XCTAssertNil(Self.element("threads.home", in: window), "the drawer must list conversations only, with no Home row")
    }

    /// The dock switches tabs the way a system tab bar does: the page in front is replaced where it
    /// stands, and using a mark again brings back the page it left. The tab host keeps every page
    /// mounted, so reachability is isolated by opacity and hit testing rather than by removal; this
    /// test walks the view tree, which still sees mounted pages, so it asserts the switch itself.
    func testTheDockSwitchesTabsInPlace() async throws {
        let defaults = UserDefaults.standard
        let savedScreen = defaults.object(forKey: "pokiScreen")
        defaults.removeObject(forKey: "pokiScreen")
        defer {
            if let savedScreen { defaults.set(savedScreen, forKey: "pokiScreen") } else { defaults.removeObject(forKey: "pokiScreen") }
        }

        let window = try show(RootView())
        defer { window.isHidden = true }

        await waitFor("chat.threads", in: window)
        let tasksMark = try XCTUnwrap(Self.element("home.dock.tasks", in: window),
                                      "the chat's dock has no Tasks mark; it has \(Self.described(window))")
        XCTAssertTrue(tasksMark.accessibilityActivate(), "the Tasks mark did not take a tap")
        await waitFor("tasks.page", in: window)
        XCTAssertNotNil(Self.element("tasks.page", in: window), "the Tasks page did not come to the front")

        let chatMark = try XCTUnwrap(Self.element("home.dock.chat", in: window),
                                     "the Tasks page has no Chat mark; it has \(Self.described(window))")
        XCTAssertTrue(chatMark.accessibilityActivate(), "the Chat mark did not take a tap")
        await waitFor("chat.threads", in: window)
        XCTAssertNotNil(Self.element("chat.threads", in: window), "the chat did not come back")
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
        let found = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in Self.element(identifier, in: window) != nil },
            object: nil
        )
        await fulfillment(of: [found], timeout: 8)
    }

    private static func element(_ identifier: String, in root: NSObject) -> NSObject? {
        all(in: root).first { self.identifier(of: $0) == identifier }
    }

    private static func identifier(of item: NSObject) -> String? {
        guard item.responds(to: NSSelectorFromString("accessibilityIdentifier")) else { return nil }
        return item.value(forKey: "accessibilityIdentifier") as? String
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
