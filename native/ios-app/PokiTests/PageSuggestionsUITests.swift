import SwiftUI
import UIKit
import XCTest
@testable import Poki

/// What Poki suggests on the Tasks, Spaces and Ideas pages, as VoiceOver and the automation tree find
/// it: a suggested card is on the page before anything is added, the one tap runs the sentence in the
/// chat, and the quiet "Not for me" is there to hide it. The sample profile (`sample: true`) supplies
/// the plan, so nothing is generated, sent, or saved.
@MainActor
final class PageSuggestionsUITests: XCTestCase {
    private var model: AppModel!
    private var chat: ChatModel!
    private var profiles: InterestProfileStore!

    override func setUp() async throws {
        model = AppModel(launcher: FakeLauncher(), pairer: FakePairing())
        chat = ChatModel(app: model)
        profiles = InterestProfileStore(sample: true)
    }

    override func tearDown() async throws {
        profiles = nil
        chat = nil
        model = nil
    }

    func testTasksPageShowsTheSuggestedGoalAndRunsItsFirstStep() async throws {
        let plan = try XCTUnwrap(profiles.visibleSuggestions(), "the sample profile carries a plan")
        let goal = try XCTUnwrap(plan.goals.first)
        var ran: String?
        let view = TasksPage(goals: GoalStore(sample: true), profiles: profiles,
                             planEngine: PersonalPlanEngine(profiles: profiles),
                             canRun: true, run: { ran = $0 })
        let window = try show(NavigationStack { view })
        defer { window.isHidden = true }

        await waitFor("tasks.suggested.\(goal.id)", in: window)
        XCTAssertNotNil(Self.element("tasks.suggested", in: window),
                        "the section header is missing; the page has \(Self.described(window))")
        XCTAssertNotNil(Self.label(containing: goal.title, in: window), "the suggested goal's title is missing")

        let run = try XCTUnwrap(Self.element("tasks.suggested.run.\(goal.id)", in: window))
        XCTAssertTrue(run.accessibilityActivate(), "Let Poki do it did not take a tap")
        XCTAssertEqual(ran, goal.steps.first ?? goal.title, "the run did not start with the first step")
        XCTAssertNotNil(Self.label(containing: "Not for me", in: window), "the dismissal is missing")
    }

    func testSpacesPageShowsTheSuggestedSpacesAndRunsOne() async throws {
        let plan = try XCTUnwrap(profiles.visibleSuggestions())
        let space = try XCTUnwrap(plan.spaces.first)
        var ran: String?
        let view = SpacesPage(spaces: SpaceStore(sample: true), canRun: true, run: { ran = $0 },
                              profiles: profiles,
                              planEngine: PersonalPlanEngine(profiles: profiles))
        let window = try show(NavigationStack { view })
        defer { window.isHidden = true }

        await waitFor("spaces.suggested.\(space.id)", in: window)
        XCTAssertNotNil(Self.element("spaces.suggested", in: window),
                        "the section header is missing; the page has \(Self.described(window))")
        XCTAssertNotNil(Self.label(containing: space.title, in: window), "the suggested space's title is missing")

        let run = try XCTUnwrap(Self.element("spaces.suggested.run.\(space.id)", in: window))
        XCTAssertTrue(run.accessibilityActivate(), "Run did not take a tap")
        XCTAssertEqual(ran, space.prompt, "the run did not carry the suggested sentence")
        XCTAssertNotNil(Self.element("spaces.suggested.save.\(space.id)", in: window), "the Save button is missing")
    }

    func testIdeasPageShowsTheSuggestedIdeasFromTheCatalog() async throws {
        let plan = try XCTUnwrap(profiles.visibleSuggestions())
        let id = try XCTUnwrap(plan.ideaIDs.first)
        XCTAssertNotNil(HomeIdeas.all.first { $0.id == id },
                        "a plan id that is not in the compiled catalogue never renders")
        let view = IdeasPage(ideas: IdeaStore(sample: true), canRun: true, run: { _ in },
                             profiles: profiles,
                             planEngine: PersonalPlanEngine(profiles: profiles))
        let window = try show(NavigationStack { view })
        defer { window.isHidden = true }

        await waitFor("ideas.suggested.\(id)", in: window)
        XCTAssertNotNil(Self.element("ideas.suggested", in: window),
                        "the section header is missing; the page has \(Self.described(window))")
        XCTAssertNotNil(Self.element("ideas.suggested.dismiss.\(id)", in: window), "the dismissal is missing")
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
        await fulfillment(of: [found], timeout: 6)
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
