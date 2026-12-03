import XCTest
@testable import Poki

/// The plan model behind the page suggestions: ids a dismissal can trust, the sample factory, and
/// the one-day window the pages may show.
final class PageSuggestionsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testAnIdComesFromTheKindAndTheNormalizedTitle() {
        let goal = SuggestedPlan.goalID("Tidy  the photos!")
        XCTAssertEqual(goal, SuggestedPlan.goalID("tidy the photos"))
        XCTAssertTrue(goal.hasPrefix("g-"))
        XCTAssertNotEqual(goal, SuggestedPlan.spaceID("Tidy the photos"))
        XCTAssertNotEqual(goal, SuggestedPlan.goalID("Tidy the garden"))
        XCTAssertEqual(SuggestedPlan.spaceID("Morning briefing"), SuggestedPlan.spaceID("Morning briefing"))
    }

    func testAPlanKeepsAtMostThreeOfEach() {
        let goals = (0..<5).map { index in
            SuggestedGoal(id: "g-\(index)", title: "Goal \(index)", steps: ["One step", "Two step"], why: nil)
        }
        let spaces = (0..<5).map { index in
            SuggestedSpace(id: "s-\(index)", title: "Space \(index)", prompt: "Run this space for me now.", why: nil)
        }
        let plan = SuggestedPlan(goals: goals, spaces: spaces,
                                 ideaIDs: ["focus", "screen", "remember", "battery"],
                                 generatedAt: t0, language: "en", signalsDigest: "d")
        XCTAssertEqual(plan.goals.count, SuggestedPlan.limit)
        XCTAssertEqual(plan.spaces.count, SuggestedPlan.limit)
        XCTAssertEqual(plan.ideaIDs, ["focus", "screen", "remember"])
    }

    func testTheSampleIsWellFormedAndStaysInsideTheCatalog() {
        let plan = SuggestedPlan.sample(now: t0, language: "en")
        XCTAssertEqual(plan.generatedAt, t0)
        XCTAssertEqual(plan.language, "en")
        XCTAssertFalse(plan.goals.isEmpty)
        XCTAssertLessThanOrEqual(plan.goals.count, SuggestedPlan.limit)
        for goal in plan.goals {
            XCTAssertTrue((2...4).contains(goal.steps.count), "\(goal.title) has \(goal.steps.count) steps")
            XCTAssertEqual(goal.id, SuggestedPlan.goalID(goal.title))
        }
        XCTAssertFalse(plan.spaces.isEmpty)
        XCTAssertLessThanOrEqual(plan.spaces.count, SuggestedPlan.limit)
        for space in plan.spaces {
            XCTAssertEqual(space.id, SuggestedPlan.spaceID(space.title))
            XCTAssertFalse(space.prompt.isEmpty)
        }
        let catalog = Set(HomeIdeas.all.map(\.id))
        XCTAssertFalse(plan.ideaIDs.isEmpty)
        XCTAssertTrue(plan.ideaIDs.allSatisfy { catalog.contains($0) })
    }

    func testVisibilityHidesDismissedCardsAndExpiresAfterADay() throws {
        let plan = SuggestedPlan.sample(now: t0)
        let dismissedGoal = try XCTUnwrap(plan.goals.first?.id)
        let visible = try XCTUnwrap(plan.visible(now: t0.addingTimeInterval(3_600),
                                                 dismissed: [dismissedGoal]))
        XCTAssertFalse(visible.goals.contains { $0.id == dismissedGoal })
        XCTAssertEqual(visible.goals.count, plan.goals.count - 1)

        let everything = Set(plan.goals.map(\.id) + plan.spaces.map(\.id) + plan.ideaIDs)
        XCTAssertNil(plan.visible(now: t0, dismissed: everything), "a fully dismissed plan still showed")

        XCTAssertNotNil(plan.visible(now: t0.addingTimeInterval(SuggestedPlan.ttl - 60)))
        XCTAssertNil(plan.visible(now: t0.addingTimeInterval(SuggestedPlan.ttl)))
        XCTAssertNil(plan.visible(now: t0.addingTimeInterval(SuggestedPlan.ttl + 60)))
    }
}
