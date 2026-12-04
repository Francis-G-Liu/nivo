import XCTest
@testable import Nivo

/// The interest profile: which of the owner's words may become interests, how the profile ages, and how
/// the owner's own edits survive the next rebuild.
@MainActor
final class InterestProfileTests: XCTestCase {
    private var folder: URL!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("interest-profile-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Collecting the signals

    func testCollectsOnlyTheOwnersWordsAndDropsPrivateOnes() {
        let signals = FeedSignalCollector.collect(
            conversations: [
                .init(title: "Building agents", message: "I keep reading about tool-using agents", updated: t0),
                .init(title: "Dinner", message: "Text my brother the passcode 4821", updated: t0),
            ],
            goals: ["Ship the reading app"],
            spaces: [.init(title: "Research", prompt: "Papers about small language models")],
            notes: ["Try the new telescope on Saturday"],
            sensesTopics: [],
            includeSenses: false,
            now: t0
        )
        let lines = signals.lines.joined(separator: " | ")
        XCTAssertTrue(lines.contains("tool-using agents"))
        XCTAssertTrue(lines.contains("Ship the reading app"))
        XCTAssertTrue(lines.contains("small language models"))
        XCTAssertTrue(lines.contains("telescope"), "an ordinary note was left out")
        XCTAssertFalse(lines.contains("passcode"), "a private line was collected")
        XCTAssertFalse(lines.contains("4821"), "a code was collected")
        XCTAssertEqual(signals.lines.count, 4)
        XCTAssertEqual(signals.digest.count, 64)
    }

    func testSensesTopicsAreCollectedOnlyWhenLearningIsOn() {
        let off = FeedSignalCollector.collect(conversations: [], goals: [], spaces: [], notes: [],
                                              sensesTopics: ["SwiftUI layouts"], includeSenses: false, now: t0)
        let on = FeedSignalCollector.collect(conversations: [], goals: [], spaces: [], notes: [],
                                             sensesTopics: ["SwiftUI layouts"], includeSenses: true, now: t0)
        XCTAssertTrue(off.lines.isEmpty)
        XCTAssertEqual(on.lines, ["[senses] SwiftUI layouts"])
    }

    func testCollectIsCappedAndDeduplicated() {
        let conversations = (0..<40).map { index in
            FeedSignals.Conversation(title: "Same subject \(index % 2)", message: "Reading about agents and tools", updated: t0)
        }
        let notes = (0..<20).map { _ in "Reading about agents and tools" }
        let signals = FeedSignalCollector.collect(conversations: conversations, goals: [], spaces: [],
                                                  notes: notes, sensesTopics: [], includeSenses: false, now: t0)
        XCTAssertLessThanOrEqual(signals.lines.count, 80)
        XCTAssertLessThanOrEqual(signals.characterCount, 8_000)
        XCTAssertEqual(Set(signals.lines).count, signals.lines.count, "duplicate lines were collected")
    }

    func testTheDigestChangesOnlyWhenTheLinesDo() {
        let first = FeedSignalCollector.collect(conversations: [], goals: ["Ship the app"], spaces: [],
                                                notes: [], sensesTopics: [], includeSenses: false, now: t0)
        let same = FeedSignalCollector.collect(conversations: [], goals: ["Ship the app"], spaces: [],
                                               notes: [], sensesTopics: [], includeSenses: false, now: t0.addingTimeInterval(60))
        let changed = FeedSignalCollector.collect(conversations: [], goals: ["Ship the app", "Learn astronomy"], spaces: [],
                                                  notes: [], sensesTopics: [], includeSenses: false, now: t0)
        XCTAssertEqual(first.digest, same.digest)
        XCTAssertNotEqual(first.digest, changed.digest)
    }

    // MARK: Building

    private func profile(topics: [InterestTopic], language: String = "en", digest: String = "d",
                         brief: String = "Brief", briefEdited: Bool = false,
                         suggestions: SuggestedPlan? = nil,
                         dismissed: [String] = []) -> InterestProfile {
        InterestProfile(updatedAt: t0, language: language, brief: brief, briefEdited: briefEdited,
                        signalsDigest: digest, topics: topics, suppressed: [],
                        suggestions: suggestions, dismissedSuggestions: dismissed)
    }

    func testTheProfileIsRebuiltWhenMissingOldOrMovedToAnotherLanguage() {
        let store = InterestProfileStore(folder: folder, defaults: UserDefaults(suiteName: "profile-\(UUID().uuidString)")!, sample: false)
        let signals = FeedSignals(lines: ["[goal] Ship"], digest: "one", sessionCount: 0, noteCount: 0, characterCount: 10)
        XCTAssertTrue(store.needsBuild(signals: signals, language: "en", now: t0, force: false))

        let built = profile(topics: [topic("Agents")], digest: "one")
        store.apply(built)
        XCTAssertFalse(store.needsBuild(signals: signals, language: "en", now: t0.addingTimeInterval(5 * 3_600), force: false))
        XCTAssertFalse(store.needsBuild(signals: signals, language: "en", now: t0.addingTimeInterval(7 * 3_600), force: false))
        XCTAssertTrue(store.needsBuild(signals: signals, language: "en", now: t0.addingTimeInterval(25 * 3_600), force: false))
        XCTAssertTrue(store.needsBuild(signals: signals, language: "zh-Hans", now: t0, force: false))
        XCTAssertTrue(store.needsBuild(signals: signals, language: "en", now: t0, force: true))

        let changed = FeedSignals(lines: ["[goal] Build"], digest: "two", sessionCount: 0, noteCount: 0, characterCount: 10)
        XCTAssertFalse(store.needsBuild(signals: changed, language: "en", now: t0.addingTimeInterval(3_600), force: false))
        XCTAssertTrue(store.needsBuild(signals: changed, language: "en", now: t0.addingTimeInterval(7 * 3_600), force: false))
    }

    func testTheSampleProfileNeverBuildsOrWrites() {
        let store = InterestProfileStore(folder: folder, sample: true)
        XCTAssertFalse(store.needsBuild(signals: FeedSignals(lines: [], digest: "", sessionCount: 0, noteCount: 0, characterCount: 0),
                                        language: "en", now: t0, force: true))
        XCTAssertNotNil(store.profile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("profile.json").path))
    }

    // MARK: The owner's edits

    func testOwnerTopicsEditsAndSuppressionSurviveRelaunch() throws {
        let defaults = UserDefaults(suiteName: "profile-\(UUID().uuidString)")!
        let store = InterestProfileStore(folder: folder, defaults: defaults, sample: false)
        store.apply(profile(topics: [topic("Agents", origin: .model)]))
        XCTAssertNotNil(store.addTopic(name: "Woodworking", keywords: ["hand tools"]))
        XCTAssertEqual(store.profile?.topics.first { $0.name == "Woodworking" }?.origin, .owner)

        store.updateTopic(id: store.profile!.topics[0].id, name: "AI agents", keywords: ["agents", "automation"])
        XCTAssertEqual(store.profile?.topics[0].name, "AI agents")
        XCTAssertTrue(store.profile?.topics[0].ownerEdited == true)

        let removed = store.profile!.topics.first { $0.name == "Woodworking" }!
        store.removeTopic(id: removed.id)
        XCTAssertFalse(store.profile!.topics.contains { $0.name == "Woodworking" })
        XCTAssertTrue(store.profile!.suppressed.contains("woodworking"))

        let reopened = InterestProfileStore(folder: folder, defaults: defaults, sample: false)
        XCTAssertEqual(reopened.profile?.topics.first?.name, "AI agents")
        XCTAssertTrue(reopened.profile?.suppressed.contains("woodworking") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("profile.json").path))
    }

    func testFeedbackIsClampedAndDampingLowersTheWeight() {
        let store = InterestProfileStore(folder: folder, sample: false)
        store.apply(profile(topics: [topic("Agents", weight: 0.5)]))
        let id = store.profile!.topics[0].id
        for _ in 0..<10 { store.adjustFeedback(topicIDs: [id], by: 0.08) }
        XCTAssertEqual(store.profile!.topics[0].feedback, 0.24, accuracy: 0.0001)
        for _ in 0..<10 { store.adjustFeedback(topicIDs: [id], by: -0.08) }
        XCTAssertEqual(store.profile!.topics[0].feedback, -0.24, accuracy: 0.0001)

        let before = store.profile!.topics[0].effectiveWeight(now: t0)
        store.dampen(topicIDs: [id], now: t0)
        let after = store.profile!.topics[0].effectiveWeight(now: t0.addingTimeInterval(86_400))
        XCTAssertLessThan(after, before)
        XCTAssertEqual(store.profile!.topics[0].effectiveWeight(now: t0.addingTimeInterval(15 * 86_400)),
                       min(1, max(0.05, 0.5 - 0.24)), accuracy: 0.0001)
    }

    func testBriefEditsAreKept() {
        let store = InterestProfileStore(folder: folder, sample: false)
        store.apply(profile(topics: [topic("Agents")]))
        store.updateBrief("What I follow, in my words")
        XCTAssertEqual(store.profile?.brief, "What I follow, in my words")
        XCTAssertTrue(store.profile?.briefEdited == true)
    }

    // MARK: The suggestions

    private func suggestionPlan(goalTitle: String = "Tidy the photos",
                                spaceTitle: String = "Morning briefing") -> SuggestedPlan {
        SuggestedPlan(
            goals: [SuggestedGoal(id: SuggestedPlan.goalID(goalTitle), title: goalTitle,
                                  steps: ["Delete the blurry shots", "Keep the best of the trip"],
                                  why: "You kept coming back to photos.")],
            spaces: [SuggestedSpace(id: SuggestedPlan.spaceID(spaceTitle), title: spaceTitle,
                                    prompt: "Read me the weather and the first meeting today.",
                                    why: nil)],
            ideaIDs: ["focus", "screen"],
            generatedAt: t0, language: "en", signalsDigest: "d")
    }

    func testSuggestionsExpireADayAfterTheyWereBuilt() {
        let store = InterestProfileStore(folder: folder, sample: false)
        store.apply(profile(topics: [topic("Agents")], suggestions: suggestionPlan()))
        XCTAssertNotNil(store.visibleSuggestions(now: t0.addingTimeInterval(23 * 3_600)))
        XCTAssertNotNil(store.visibleSuggestions(now: t0))
        XCTAssertNil(store.visibleSuggestions(now: t0.addingTimeInterval(24 * 3_600)))
        XCTAssertNil(store.visibleSuggestions(now: t0.addingTimeInterval(25 * 3_600)))
    }

    func testDismissalsSurviveReloadsAndARebuild() throws {
        let defaults = UserDefaults(suiteName: "profile-\(UUID().uuidString)")!
        let plan = suggestionPlan()
        let goalID = plan.goals[0].id
        let store = InterestProfileStore(folder: folder, defaults: defaults, sample: false)
        store.apply(profile(topics: [topic("Agents")], suggestions: plan))

        store.dismissSuggestion(id: goalID)
        XCTAssertTrue(store.dismissedSuggestionIDs.contains(goalID))
        XCTAssertFalse(store.visibleSuggestions(now: t0)?.goals.contains { $0.id == goalID } ?? true)
        XCTAssertEqual(store.visibleSuggestions(now: t0)?.spaces.count, 1, "a dismissal took other cards with it")
        XCTAssertEqual(store.profile?.updatedAt, t0, "dismissing aged the profile")

        let reopened = InterestProfileStore(folder: folder, defaults: defaults, sample: false)
        XCTAssertTrue(reopened.dismissedSuggestionIDs.contains(goalID))
        XCTAssertFalse(reopened.visibleSuggestions(now: t0)?.goals.contains { $0.id == goalID } ?? true)

        // The same title comes back from a rebuild: the id is stable, so the dismissal still hides it.
        let signals = FeedSignals(lines: ["[goal] Ship the app"], digest: "one", sessionCount: 0,
                                  noteCount: 0, characterCount: 10)
        let raw = profileReply(topics: [["name": "Agents", "weight": 0.8],
                                        ["name": "Space", "weight": 0.6]],
                               suggestions: [
                                   "goals": [["title": plan.goals[0].title,
                                              "steps": plan.goals[0].steps]],
                                   "spaces": [["title": plan.spaces[0].title,
                                               "prompt": plan.spaces[0].prompt]],
                                   "ideaIDs": ["focus"],
                               ])
        let rebuilt = try XCTUnwrap(FeedValidation.profile(from: raw, existing: reopened.profile,
                                                           signals: signals, language: "en", now: t0))
        XCTAssertTrue(rebuilt.dismissedSuggestions.contains(goalID))
        XCTAssertFalse(rebuilt.suggestions?.goals.contains { $0.id == goalID } ?? true)
        XCTAssertEqual(rebuilt.suggestions?.spaces.count, 1)
        XCTAssertEqual(rebuilt.suggestions?.ideaIDs, ["focus"])
    }

    func testAProfileFileWrittenBeforeSuggestionsStillDecodes() throws {
        let legacy = LegacyProfile(updatedAt: t0, topics: [topic("Agents")])
        let data = try FeedJSON.encoder.encode(legacy)
        FeedPaths.write(data, to: folder.appendingPathComponent("profile.json"))

        let store = InterestProfileStore(folder: folder, sample: false)
        XCTAssertEqual(store.profile?.topics.first?.name, "Agents")
        XCTAssertEqual(store.profile?.language, "en")
        XCTAssertNil(store.profile?.suggestions)
        XCTAssertEqual(store.profile?.dismissedSuggestions, [])
        XCTAssertNil(store.visibleSuggestions(now: t0))
    }

    // MARK: The plan engine

    func testThePlanEngineMakesOneModelCallWhenTriggeredTwice() async throws {
        let defaults = UserDefaults(suiteName: "profile-\(UUID().uuidString)")!
        let store = InterestProfileStore(folder: folder, defaults: defaults, sample: false)
        let model = PlanFakeModel(reply: profileReply(
            topics: [["name": "Agents", "weight": 0.8], ["name": "Space", "weight": 0.6]],
            suggestions: ["goals": [["title": "Tidy the photos",
                                     "steps": ["Delete the blurry shots", "Keep the best of the trip"]]],
                          "ideaIDs": ["focus"]]))
        let engine = PersonalPlanEngine(profiles: store, model: model,
                                        signals: {
                                            FeedSignals(lines: ["[goal] Ship the app"], digest: "one",
                                                        sessionCount: 0, noteCount: 0, characterCount: 10)
                                        },
                                        existingGoals: { [] }, existingSpaces: { [] },
                                        language: { "en" }, now: { self.t0 })

        engine.ensureBuilt()
        engine.ensureBuilt()
        await engine.waitForFinish()

        XCTAssertEqual(model.completions, 1, "the second page opened made a second model call")
        XCTAssertFalse(engine.isBuilding)
        XCTAssertNil(engine.problem)
        XCTAssertNotNil(store.profile)
        XCTAssertEqual(store.profile?.suggestions?.goals.count, 1)
    }

    func testThePlanEngineNeverRunsOrWritesForTheSample() async {
        let sample = InterestProfileStore(folder: folder, sample: true)
        let model = PlanFakeModel(reply: "{}")
        let engine = PersonalPlanEngine(profiles: sample, model: model,
                                        signals: { FeedSignals(lines: ["[goal] Ship"], digest: "one",
                                                               sessionCount: 0, noteCount: 0, characterCount: 10) },
                                        language: { "en" }, now: { self.t0 })

        engine.ensureBuilt(force: true)
        await engine.waitForFinish()

        XCTAssertEqual(model.completions, 0)
        XCTAssertFalse(engine.isBuilding)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("profile.json").path))
    }

    func testThePlanEngineStopsWithoutAModel() async {
        let store = InterestProfileStore(folder: folder, sample: false)
        let model = PlanFakeModel(reply: "{}")
        model.canRun = false
        let engine = PersonalPlanEngine(profiles: store, model: model,
                                        signals: { FeedSignals(lines: ["[goal] Ship"], digest: "one",
                                                               sessionCount: 0, noteCount: 0, characterCount: 10) },
                                        language: { "en" }, now: { self.t0 })

        engine.ensureBuilt()
        await engine.waitForFinish()

        XCTAssertEqual(model.completions, 0)
        XCTAssertEqual(engine.problem, .noModel)
        XCTAssertNil(store.profile)
    }

    private func profileReply(topics: [[String: Any]],
                              suggestions: [String: Any]? = nil) -> String {
        var root: [String: Any] = ["version": 1, "brief": "A quiet week", "topics": topics]
        if let suggestions { root["suggestions"] = suggestions }
        let data = try! JSONSerialization.data(withJSONObject: root)
        return String(decoding: data, as: UTF8.self)
    }

    private struct LegacyProfile: Encodable {
        var version = 1
        var updatedAt: Date
        var language = "en"
        var brief = "Brief"
        var briefEdited = false
        var signalsDigest = "d"
        var topics: [InterestTopic]
        var suppressed: [String] = []
    }

    private func topic(_ name: String, weight: Double = 0.7, origin: InterestTopic.Origin = .model) -> InterestTopic {
        InterestTopic(id: "t-\(name.lowercased())", name: name, keywords: [name.lowercased()], weight: weight,
                      feedback: 0, evidenceCount: 1, origin: origin, ownerEdited: false, dampenedAt: nil)
    }
}

@MainActor
private final class PlanFakeModel: FeedModelCompleting {
    var canRun = true
    private(set) var completions = 0
    private let reply: String

    init(reply: String) { self.reply = reply }

    func complete(_ prompt: String, instructions: String, timeout: TimeInterval) async throws -> String {
        completions += 1
        return reply
    }

    func cancel() {}
}
