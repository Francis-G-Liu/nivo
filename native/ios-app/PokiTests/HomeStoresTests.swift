import XCTest
@testable import Poki

/// The Home page's local data: goals and their steps, spaces and the kind each sentence is detected
/// as, the ideas the owner kept, and the conversations they starred. Every test gets its own
/// UserDefaults suite, so nothing here reads or writes the app's real lists.
@MainActor
final class HomeStoresTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "HomeStoresTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = ""
    }

    // MARK: Helpers

    private func goalStore(sample: Bool? = nil) -> GoalStore { GoalStore(defaults: defaults, sample: sample) }
    private func spaceStore(sample: Bool? = nil) -> SpaceStore { SpaceStore(defaults: defaults, sample: sample) }
    private func ideaStore(sample: Bool? = nil) -> IdeaStore { IdeaStore(defaults: defaults, sample: sample) }
    private func favorites(sample: Bool? = nil) -> FavoriteSessions { FavoriteSessions(defaults: defaults, sample: sample) }

    /// A fixed date a safe distance in the past, so `Date()` in a store always sorts after it.
    private func stamp(_ offset: TimeInterval) -> Date {
        Date(timeIntervalSinceReferenceDate: 1_000 + offset)
    }

    private func seedGoals(_ goals: [Goal]) throws {
        defaults.set(try JSONEncoder().encode(goals), forKey: GoalStore.key)
    }

    private func seedSpaces(_ spaces: [HomeSpace]) throws {
        defaults.set(try JSONEncoder().encode(spaces), forKey: SpaceStore.key)
    }

    private func storedGoal(_ id: UUID, in store: GoalStore) throws -> Goal {
        try XCTUnwrap(store.goals.first { $0.id == id })
    }

    private func storedSpace(_ id: UUID, in store: SpaceStore) throws -> HomeSpace {
        try XCTUnwrap(store.spaces.first { $0.id == id })
    }

    // MARK: GoalStore

    func testAddGoalTrimsTheTitleAndIgnoresEmptyOnes() throws {
        let store = goalStore()

        let goal = try XCTUnwrap(store.addGoal("  Finish the book  \n"))
        XCTAssertEqual(goal.title, "Finish the book")
        XCTAssertEqual(store.goals.map(\.id), [goal.id])

        XCTAssertNil(store.addGoal(""))
        XCTAssertNil(store.addGoal("   \n\t  "))
        XCTAssertEqual(store.goals.count, 1, "a blank title makes no goal")
    }

    func testGoalStepsDriveDoneCountProgressAndCompletion() throws {
        let store = goalStore()
        let goal = try XCTUnwrap(store.addGoal("Finish the book"))

        var current = try storedGoal(goal.id, in: store)
        XCTAssertEqual(current.doneCount, 0)
        XCTAssertEqual(current.progress, 0)
        XCTAssertFalse(current.isComplete, "a goal with no steps is not complete")

        store.addStep("   ", to: goal.id)
        store.addStep("  Read the last chapter  ", to: goal.id)
        store.addStep("Write three notes", to: goal.id)
        current = try storedGoal(goal.id, in: store)
        XCTAssertEqual(current.steps.map(\.title), ["Read the last chapter", "Write three notes"], "blank steps are ignored and titles trimmed")
        XCTAssertEqual(current.doneCount, 0)
        XCTAssertEqual(current.progress, 0)
        XCTAssertFalse(current.isComplete)

        store.toggleStep(current.steps[0].id, in: goal.id)
        current = try storedGoal(goal.id, in: store)
        XCTAssertEqual(current.doneCount, 1)
        XCTAssertEqual(current.progress, 0.5, accuracy: 0.0001)
        XCTAssertFalse(current.isComplete)

        store.toggleStep(current.steps[1].id, in: goal.id)
        current = try storedGoal(goal.id, in: store)
        XCTAssertEqual(current.doneCount, 2)
        XCTAssertEqual(current.progress, 1, accuracy: 0.0001)
        XCTAssertTrue(current.isComplete)

        store.toggleStep(current.steps[1].id, in: goal.id)
        current = try storedGoal(goal.id, in: store)
        XCTAssertEqual(current.doneCount, 1, "toggling again takes the tick off")
        XCTAssertFalse(current.isComplete)

        store.deleteStep(current.steps[0].id, in: goal.id)
        current = try storedGoal(goal.id, in: store)
        XCTAssertEqual(current.steps.count, 1)
        XCTAssertEqual(current.doneCount, 0)
        XCTAssertFalse(current.isComplete)

        store.addStep("Do the thing", to: UUID())
        current = try storedGoal(goal.id, in: store)
        XCTAssertEqual(current.steps.count, 1, "a step for an unknown goal is dropped")
    }

    func testOrderedShowsOpenGoalsFirstThenMostRecentlyUpdated() throws {
        let doneOld = Goal(title: "Done old", steps: [GoalStep(title: "One", done: true)],
                           createdAt: stamp(0), updatedAt: stamp(0))
        let openOld = Goal(title: "Open old", steps: [GoalStep(title: "One")],
                           createdAt: stamp(1), updatedAt: stamp(1))
        let doneNew = Goal(title: "Done new", steps: [GoalStep(title: "One", done: true)],
                           createdAt: stamp(2), updatedAt: stamp(2))
        let openNew = Goal(title: "Open new", steps: [GoalStep(title: "One")],
                           createdAt: stamp(3), updatedAt: stamp(3))
        try seedGoals([doneOld, openOld, doneNew, openNew])

        let store = goalStore()
        XCTAssertEqual(store.ordered.map(\.title), ["Open new", "Open old", "Done new", "Done old"],
                       "open goals first even when a finished one changed more recently")
        XCTAssertEqual(store.openGoals.map(\.title), ["Open new", "Open old"])
    }

    func testDeleteGoalRemovesOnlyThatGoal() throws {
        let store = goalStore()
        let keep = try XCTUnwrap(store.addGoal("Keep this"))
        let drop = try XCTUnwrap(store.addGoal("Drop this"))

        store.deleteGoal(drop.id)
        XCTAssertEqual(store.goals.map(\.id), [keep.id])
        XCTAssertEqual(goalStore().goals.map(\.id), [keep.id], "the delete is kept")
    }

    func testGoalsSurviveANewStoreWithTheSameDefaults() throws {
        let store = goalStore()
        let goal = try XCTUnwrap(store.addGoal("  Plan the trip  "))
        store.addStep("Book the train", to: goal.id)
        let step = try XCTUnwrap(store.goals.first?.steps.first)
        store.toggleStep(step.id, in: goal.id)
        store.rename(goal.id, to: "  Plan the whole trip  ")

        let restored = goalStore()
        XCTAssertEqual(restored.goals, store.goals)
        let saved = try XCTUnwrap(restored.goals.first)
        XCTAssertEqual(saved.title, "Plan the whole trip")
        XCTAssertEqual(saved.doneCount, 1)
        XCTAssertEqual(saved.progress, 1, accuracy: 0.0001)
        XCTAssertTrue(saved.isComplete)
    }

    func testSampleGoalsNeverWriteToDefaults() throws {
        let store = goalStore(sample: true)
        XCTAssertTrue(store.isSample)
        XCTAssertEqual(store.goals.count, 2)

        let first = try XCTUnwrap(store.goals.first)
        store.addGoal("Something new")
        store.addStep("A step", to: first.id)
        let step = try XCTUnwrap(store.goals.first { $0.id == first.id }?.steps.first)
        store.toggleStep(step.id, in: first.id)
        store.deleteGoal(first.id)

        XCTAssertNil(defaults.object(forKey: GoalStore.key), "the sample is never saved back")
        XCTAssertTrue(goalStore(sample: false).goals.isEmpty)
    }

    // MARK: SpaceStore

    func testCreateRejectsBlankPromptsAndTrimsTheSentence() throws {
        let store = spaceStore()

        XCTAssertNil(store.create(""))
        XCTAssertNil(store.create("   \n\t  "))
        XCTAssertTrue(store.spaces.isEmpty)

        let space = try XCTUnwrap(store.create("  Check the weather  "))
        XCTAssertEqual(space.prompt, "Check the weather")
        XCTAssertEqual(space.title, "Check the weather")
        XCTAssertEqual(space.kind, .weather)
        XCTAssertEqual(store.spaces.map(\.id), [space.id])
    }

    func testCreateTitlesASpaceFromItsFirstLine() throws {
        let store = spaceStore()

        let firstLine = try XCTUnwrap(store.create("Open Notes\nand add milk"))
        XCTAssertEqual(firstLine.title, "Open Notes")

        let long = try XCTUnwrap(store.create("1234567890123456789\nmore"))
        XCTAssertEqual(long.title, "123456789012345678…", "a first line over 18 characters is cut with an ellipsis")

        let exact = try XCTUnwrap(store.create("123456789012345678"))
        XCTAssertEqual(exact.title, "123456789012345678", "18 characters exactly is not cut")

        let leadingBlank = try XCTUnwrap(store.create("\n\nSecond line wins"))
        XCTAssertEqual(leadingBlank.title, "Second line wins")

        let named = try XCTUnwrap(store.create("Do the thing", title: "  A name  "))
        XCTAssertEqual(named.title, "A name")

        let blankNamed = try XCTUnwrap(store.create("Do the thing", title: "   "))
        XCTAssertEqual(blankNamed.title, "Do the thing", "a blank name falls back to the first line")
    }

    func testSpaceKindDetectsChineseAndEnglishKeywords() {
        let cases: [(String, SpaceKind)] = [
            ("开始一个番茄钟", .timer),
            ("Set a timer for 25 minutes", .timer),
            ("明天会下雨吗", .weather),
            ("Check the weather for tomorrow", .weather),
            ("给妈妈发条短信", .message),
            ("Reply to Sam", .message),
            ("把截图存进相册", .photo),
            ("Save the screenshot", .photo),
            ("设个闹钟", .bell),
            ("Remind me at six", .bell),
            ("打开设置", .app),
            ("Open Safari", .app),
            ("记下这个想法", .note),
            ("Remember my tea preference", .note),
            ("Tell me a joke", .sparkles),
            ("", .sparkles),
        ]
        for (text, kind) in cases {
            XCTAssertEqual(SpaceKind.detect(text), kind, text)
        }
        XCTAssertEqual(SpaceKind.detect("OPEN SAFARI"), .app, "matching ignores case")
        XCTAssertEqual(SpaceKind.detect("打开闹钟"), .bell, "an earlier row wins over a later one")
    }

    func testMarkRunCountsRunsAndMovesTheSpaceUp() throws {
        let older = HomeSpace(title: "Older", prompt: "Remember the milk", kind: .note, createdAt: stamp(1))
        let newer = HomeSpace(title: "Newer", prompt: "Check the weather", kind: .weather, createdAt: stamp(2))
        try seedSpaces([older, newer])

        let store = spaceStore()
        let before = try storedSpace(older.id, in: store)
        XCTAssertEqual(before.runs, 0)
        XCTAssertNil(before.lastRun)
        XCTAssertEqual(store.ordered.map(\.id), [newer.id, older.id])

        store.markRun(older.id)
        var ran = try storedSpace(older.id, in: store)
        XCTAssertEqual(ran.runs, 1)
        let firstRun = try XCTUnwrap(ran.lastRun)
        XCTAssertGreaterThan(firstRun, newer.createdAt)
        XCTAssertEqual(store.ordered.first?.id, older.id, "the space just run comes first")

        store.markRun(older.id)
        ran = try storedSpace(older.id, in: store)
        XCTAssertEqual(ran.runs, 2)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(ran.lastRun), firstRun)
    }

    func testToggleFavoriteMovesASpaceAheadInOrdered() throws {
        let older = HomeSpace(title: "Older", prompt: "Remember the milk", kind: .note, createdAt: stamp(1))
        let newer = HomeSpace(title: "Newer", prompt: "Check the weather", kind: .weather, createdAt: stamp(2))
        try seedSpaces([older, newer])

        let store = spaceStore()
        XCTAssertEqual(store.ordered.map(\.id), [newer.id, older.id])
        XCTAssertTrue(store.favorites.isEmpty)

        store.toggleFavorite(older.id)
        XCTAssertEqual(store.ordered.map(\.id), [older.id, newer.id], "a favourite comes before a newer space")
        XCTAssertEqual(store.favorites.map(\.id), [older.id])

        store.toggleFavorite(newer.id)
        XCTAssertEqual(Set(store.favorites.map(\.id)), [older.id, newer.id])

        store.toggleFavorite(older.id)
        XCTAssertEqual(store.ordered.map(\.id), [newer.id, older.id], "un-starred, the older space settles back")
    }

    func testUpdateChangesTitlePromptAndKind() throws {
        let store = spaceStore()
        let created = try XCTUnwrap(store.create("Check tomorrow’s weather"))
        XCTAssertEqual(created.kind, .weather)

        store.update(created.id, title: "  Timer  ", prompt: "  Start a 25 minute timer  ")
        var updated = try storedSpace(created.id, in: store)
        XCTAssertEqual(updated.title, "Timer")
        XCTAssertEqual(updated.prompt, "Start a 25 minute timer")
        XCTAssertEqual(updated.kind, .timer)
        XCTAssertEqual(updated.id, created.id)
        XCTAssertEqual(updated.createdAt, created.createdAt)

        store.update(created.id, title: "   ", prompt: "Remember the milk")
        updated = try storedSpace(created.id, in: store)
        XCTAssertEqual(updated.title, "Remember the milk", "a blank title falls back to the first line of the prompt")
        XCTAssertEqual(updated.kind, .note)

        let before = updated
        store.update(created.id, title: "Ignored", prompt: "  \n  ")
        updated = try storedSpace(created.id, in: store)
        XCTAssertEqual(updated, before, "a blank prompt changes nothing")
    }

    func testDeleteRemovesOnlyThatSpace() throws {
        let store = spaceStore()
        let keep = try XCTUnwrap(store.create("Keep this"))
        let drop = try XCTUnwrap(store.create("Drop this"))

        store.delete(drop.id)
        XCTAssertEqual(store.spaces.map(\.id), [keep.id])
        XCTAssertEqual(spaceStore().spaces.map(\.id), [keep.id], "the delete is kept")
    }

    func testSpacesSurviveANewStoreWithTheSameDefaults() throws {
        let store = spaceStore()
        let created = try XCTUnwrap(store.create("Check tomorrow’s weather"))
        store.update(created.id, title: "Morning check", prompt: "Check the weather and the first meeting")
        store.toggleFavorite(created.id)
        store.markRun(created.id)

        let restored = spaceStore()
        XCTAssertEqual(restored.spaces, store.spaces)
        let saved = try XCTUnwrap(restored.spaces.first)
        XCTAssertEqual(saved.title, "Morning check")
        XCTAssertEqual(saved.prompt, "Check the weather and the first meeting")
        XCTAssertEqual(saved.kind, .weather)
        XCTAssertTrue(saved.favorite)
        XCTAssertEqual(saved.runs, 1)
        XCTAssertNotNil(saved.lastRun)
    }

    // MARK: IdeaStore

    func testToggleSavesAndUnsavesAnIdea() throws {
        let store = ideaStore()
        let idea = try XCTUnwrap(HomeIdeas.idea("screen"))

        XCTAssertFalse(store.isSaved(idea))
        store.toggle(idea)
        XCTAssertTrue(store.isSaved(idea))
        XCTAssertEqual(store.saved.map(\.id), ["screen"])

        store.toggle(idea)
        XCTAssertFalse(store.isSaved(idea))
        XCTAssertTrue(store.saved.isEmpty)
    }

    func testSavedIdeasKeepCatalogOrder() throws {
        let store = ideaStore()
        let first = try XCTUnwrap(HomeIdeas.all.first)
        let last = try XCTUnwrap(HomeIdeas.all.last)

        store.toggle(last)
        store.toggle(first)
        XCTAssertEqual(store.saved.map(\.id), [first.id, last.id], "saved in the catalogue's order, not the order they were kept")
    }

    func testSavedIdeasSurviveANewStoreWithTheSameDefaults() throws {
        let store = ideaStore()
        let idea = try XCTUnwrap(HomeIdeas.idea("remember"))
        store.toggle(idea)

        let restored = ideaStore(sample: false)
        XCTAssertEqual(restored.savedIDs, store.savedIDs)
        XCTAssertTrue(restored.isSaved(idea))
        XCTAssertEqual(restored.saved.map(\.id), ["remember"])
    }

    func testSampleIdeasNeverWriteToDefaults() throws {
        let store = ideaStore(sample: true)
        XCTAssertTrue(store.isSample)
        XCTAssertEqual(store.saved.map(\.id), ["screen", "remember"])

        let battery = try XCTUnwrap(HomeIdeas.idea("battery"))
        store.toggle(battery)
        XCTAssertTrue(store.isSaved(battery))
        XCTAssertNil(defaults.object(forKey: IdeaStore.key), "the sample is never saved back")
        XCTAssertTrue(ideaStore(sample: false).savedIDs.isEmpty)
    }

    // MARK: FavoriteSessions

    func testToggleStarsAndUnstarsASession() {
        let store = favorites()
        let id = "session-\(UUID().uuidString)"

        XCTAssertFalse(store.isFavorite(id))
        store.toggle(id)
        XCTAssertTrue(store.isFavorite(id))
        XCTAssertEqual(store.ids, [id])

        store.toggle(id)
        XCTAssertFalse(store.isFavorite(id))
        XCTAssertTrue(store.ids.isEmpty)
    }

    func testFavoritesSurviveANewStoreWithTheSameDefaults() {
        let store = favorites()
        store.toggle("one")
        store.toggle("two")

        let restored = favorites(sample: false)
        XCTAssertEqual(restored.ids, store.ids)
        XCTAssertTrue(restored.isFavorite("one"))
        XCTAssertTrue(restored.isFavorite("two"))

        restored.toggle("one")
        XCTAssertFalse(favorites(sample: false).isFavorite("one"), "a later change is kept too")
        XCTAssertTrue(favorites(sample: false).isFavorite("two"))
    }

    func testSampleFavoritesNeverWriteToDefaults() {
        let store = favorites(sample: true)
        XCTAssertTrue(store.isSample)
        XCTAssertTrue(store.ids.isEmpty)

        store.toggle("sample-chat")
        XCTAssertTrue(store.isFavorite("sample-chat"))
        XCTAssertNil(defaults.object(forKey: FavoriteSessions.key), "the sample is never saved back")
        XCTAssertFalse(favorites(sample: false).isFavorite("sample-chat"))
    }
}
