import XCTest
@testable import Nivo

/// The feed's checks: the model may only cite evidence tokens, and everything shown about a source —
/// address, site, title, date, pictures, numbers — comes from the page Nivo actually read.
final class FeedValidationTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let pageURL = "https://example.com/field-guide"
    private let articleText = """
    The quick brown fox jumps over the lazy dog while the quiet river keeps running through the old \
    town. The field guide answered 9 questions from readers and later answered 42 questions in a \
    follow-up. Small agents handle everyday tool use in careful steps, one after another, and the \
    people who watch them learn where judgment still matters more than speed. A small agent with a \
    list of quiet chores can finish a surprising amount of work, though the author notes that a \
    person still needs to check the final result before it leaves the desk. The week ends with fewer \
    open tabs and a calmer morning, which the guide treats as the real measure of a good tool.
    """

    // MARK: Reply shapes

    func testFencesAndProseAreStrippedFromAReply() {
        XCTAssertEqual(FeedValidation.stripFences("```json\n{\"a\": 1}\n```"), "{\"a\": 1}")
        XCTAssertEqual(FeedValidation.stripFences("```\n{\"a\": 2}\n```"), "{\"a\": 2}")
        XCTAssertEqual(FeedValidation.stripFences("Sure: {\"a\": {\"b\": 2}} thanks"),
                       "{\"a\": {\"b\": 2}}")
    }

    func testAReplyThatIsNotAnObjectYieldsNoStories() {
        let result = FeedValidation.author(from: "I could not write the feed today.",
                                           evidence: evidence(), profile: profile(),
                                           language: "en", hidden: [], now: t0)
        XCTAssertTrue(result.stories.isEmpty)
        XCTAssertEqual(result.problems, ["The reply was not valid JSON."])
    }

    /// Real models occasionally write one story in the wrong shape. That story is dropped and the
    /// other readable ones are kept, instead of the whole reply being thrown away.
    func testOneMalformedStoryDoesNotDiscardTheRest() {
        var unreadable = validStory(source: "E1")
        unreadable["body"] = "not a list of blocks"
        var partlyUnreadable = validStory(
            source: "E2",
            headline: "A calmer week of small tools on the desk",
            lead: "A maker looks back at the tools that stayed and the ones that quietly left the desk.")
        partlyUnreadable["body"] = [["type": "paragraph", "text": 42]]
        let raw = reply(stories: [
            unreadable,
            partlyUnreadable,
            validStory(source: "E3",
                       headline: "A wider window on the night sky",
                       lead: "An observer spends a clear night watching and writes down what a wider window changes."),
        ])
        let pages = [
            page("E1", url: "https://example.com/one"),
            page("E2", url: "https://example.com/two"),
            page("E3", url: "https://example.com/three"),
        ]
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: pages),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        XCTAssertEqual(result.stories.count, 2, result.problems.joined(separator: " | "))
        XCTAssertTrue(result.problems.contains("Story 1: it could not be read."),
                      result.problems.joined(separator: " | "))
    }

    // MARK: Sources come from evidence

    func testAValidStoryTakesItsSourceFactsFromTheEvidence() throws {
        let published = t0.addingTimeInterval(-86_400)
        let pages = [page("E1", url: pageURL, site: "Example Review", title: "A field guide to small agents",
                          published: published)]
        let images = [FeedEvidence.Image(id: "I1", url: "https://example.com/hero.jpg",
                                         alt: "An agent on a desk", pageID: "E1")]
        let topics = [FeedEvidence.Topic(id: "T1", topicID: "t-agents", name: "Agents",
                                         keywords: ["agents"], weight: 0.8)]
        let raw = reply(stories: [
            wireStory(
                source: ["evidence": "E1", "kind": "guide", "extraPills": ["answered 9 questions"],
                         // Facts the model is not allowed to supply are ignored, not trusted.
                         "url": "https://evil.example/fake", "siteName": "Evil",
                         "title": "Fake title", "publishedAt": "2001-01-01"],
                headline: "A small agent with big ambitions",
                lead: "The magazine walks through how small agents handle everyday tool use, one careful step at a time.",
                summary: "The piece follows a single agent through a week of small chores, showing where it helps and where a person still needs to step in with judgment.",
                body: [["type": "paragraph",
                        "text": "The agent begins with a list of quiet chores and ends with a few small surprises that the author did not expect at all."]],
                hero: "I1", topics: ["T1"]
            )
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: pages, images: images, topics: topics),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        XCTAssertEqual(result.problems.filter { !$0.hasPrefix("Only ") }, [String](),
                       result.problems.joined(separator: " | "))
        let story = try XCTUnwrap(result.stories.first)
        XCTAssertEqual(story.source.url, pageURL)
        XCTAssertEqual(story.source.siteName, "Example Review")
        XCTAssertEqual(story.source.title, "A field guide to small agents")
        XCTAssertEqual(story.source.publishedAt, published)
        XCTAssertEqual(story.source.kind, .guide)
        XCTAssertEqual(story.source.extraPills, ["answered 9 questions"])
        XCTAssertEqual(story.leadSourceName, "Example Review")
        XCTAssertTrue(story.leadText.hasPrefix("The magazine"), "the site name was not the lead's own start")
        XCTAssertEqual(story.images.count, 1)
        XCTAssertEqual(story.images.first?.remoteURL, "https://example.com/hero.jpg")
        XCTAssertTrue(story.images.first?.isHero == true)
        XCTAssertEqual(story.topics.map(\.id), ["t-agents"])
        XCTAssertEqual(story.generatedAt, t0)
        XCTAssertFalse(story.liked)
        XCTAssertFalse(story.read)
    }

    func testTheLeadDropsASiteNameItRepeats() throws {
        let raw = reply(stories: [
            validStory(lead: "Example Review explains how small agents handle everyday tool use, one careful step at a time.")
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: [page("E1")]),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        let story = try XCTUnwrap(result.stories.first)
        XCTAssertTrue(story.leadText.hasPrefix("explains how small agents"),
                      "the repeated site name stayed in the lead: \(story.leadText)")
    }

    func testStoriesThatCiteAnUnknownTokenAreDropped() {
        let raw = reply(stories: [
            wireStory(source: ["evidence": "E9"], headline: "A small agent with big ambitions",
                      lead: "The magazine walks through how small agents handle everyday tool use, one careful step at a time.",
                      summary: summary)
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: [page("E1")]),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        XCTAssertTrue(result.stories.isEmpty)
        XCTAssertTrue(result.problems.contains { $0.contains("evidence tokens") })
    }

    func testAStoryForAHiddenSourceIsDropped() {
        let raw = reply(stories: [
            wireStory(source: ["evidence": "E1"], headline: "A small agent with big ambitions",
                      lead: "The magazine walks through how small agents handle everyday tool use, one careful step at a time.",
                      summary: summary)
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: [page("E1")]),
                                           profile: profile(), language: "en", hidden: [pageURL], now: t0)
        XCTAssertTrue(result.stories.isEmpty)
        XCTAssertTrue(result.problems.contains { $0.contains("hidden") })
    }

    func testTwoStoriesCannotCiteTheSameSource() {
        let raw = reply(stories: [
            validStory(headline: "A small agent with big ambitions"),
            validStory(headline: "A calm week of quiet chores and tools", lead: "A different story about the same page, told in enough words to pass the length check."),
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: [page("E1")]),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        XCTAssertEqual(result.stories.count, 1)
        XCTAssertTrue(result.problems.contains { $0.contains("another story already used") })
    }

    // MARK: What the stories may say

    func testANumberThatIsNotOnThePageDropsTheStory() {
        let pages = [page("E1"), page("E2", url: "https://example.com/second")]
        let raw = reply(stories: [
            wireStory(source: ["evidence": "E1"], headline: "A guide to 99 hidden tools",
                      lead: "The magazine walks through how small agents handle everyday tool use, one careful step at a time.",
                      summary: summary),
            validStory(source: "E2", headline: "A small agent with big ambitions"),
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: pages),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        XCTAssertEqual(result.stories.count, 1)
        XCTAssertTrue(result.problems.contains { $0.contains("not on its source page") })
    }

    func testANumberOnThePageIsFine() {
        let raw = reply(stories: [
            validStory(headline: "The guide answered 42 questions about small agents"),
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: [page("E1")]),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        XCTAssertEqual(result.stories.count, 1)
    }

    func testQuotesMustBeThePagesOwnWords() {
        let raw = reply(stories: [
            validStory(body: [
                ["type": "quote", "text": "the quick brown fox jumps over the lazy dog"],
                ["type": "quote", "text": "this sentence never appears on the source page at all"],
            ])
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: [page("E1")]),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        let story = tryUnwrapStory(result)
        let quotes = story.body.filter { $0.kind == .quote }
        XCTAssertEqual(quotes.count, 1)
        XCTAssertEqual(quotes.first?.text, "the quick brown fox jumps over the lazy dog")
    }

    func testAShortLeadOrSummaryDropsTheStory() {
        let pages = [page("E1"), page("E2", url: "https://example.com/second")]
        let raw = reply(stories: [
            validStory(lead: "Too short."),
            validStory(source: "E2",
                       lead: "A different story about the same page, told in enough words to pass the length check.",
                       summary: "Too short."),
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: pages),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        XCTAssertTrue(result.stories.isEmpty)
        XCTAssertTrue(result.problems.contains { $0.contains("missing or too short") })
    }

    func testNearDuplicateHeadlinesAreDropped() {
        let pages = [page("E1", url: pageURL), page("E2", url: "https://example.com/second")]
        let raw = reply(stories: [
            validStory(source: "E1", headline: "A small agent with big ambitions"),
            validStory(source: "E2", headline: "A small agent with big ambitions"),
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: pages),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        XCTAssertEqual(result.stories.count, 1)
        XCTAssertTrue(result.problems.contains { $0.contains("too close to another story") })
    }

    func testImagesMustComeFromTheEvidenceAndAreNotRepeated() throws {
        let images = [
            FeedEvidence.Image(id: "I1", url: "https://example.com/hero.jpg", alt: "Hero", pageID: "E1"),
            FeedEvidence.Image(id: "I2", url: "https://example.com/hero.jpg", alt: "Same picture", pageID: "E1"),
        ]
        let raw = reply(stories: [
            validStory(body: [
                ["type": "paragraph",
                 "text": "The agent begins with a list of quiet chores and ends with a few small surprises that the author did not expect at all."],
                ["type": "image", "image": "I2"],
                ["type": "image", "image": "I9"],
            ], hero: "I1")
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: [page("E1")], images: images),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        let story = try XCTUnwrap(result.stories.first)
        XCTAssertEqual(story.images.count, 1, "the same picture was kept twice")
        XCTAssertTrue(story.images[0].isHero)
        XCTAssertFalse(story.body.contains { $0.kind == .image }, "a picture block outlived its image")
    }

    func testPillsAreShortAndTheirNumbersAreOnThePage() {
        let raw = reply(stories: [
            validStory(pills: ["answered 9 questions", "https://example.com", "@someone",
                               "77 answers", "a follow-up with 42 questions"])
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: [page("E1")]),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        let story = tryUnwrapStory(result)
        XCTAssertEqual(story.source.extraPills, ["answered 9 questions", "a follow-up with 42 questions"])
    }

    func testAnUnknownKindFallsBackToThePageTitle() {
        let raw = reply(stories: [
            validStory(kind: "podcast"),
        ])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: [page("E1")]),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        XCTAssertEqual(tryUnwrapStory(result).source.kind, .guide)
    }

    func testAStoryWithNoParagraphGetsItsSummaryAsTheOpeningBlock() {
        let raw = reply(stories: [validStory(body: [])])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: [page("E1")]),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        let story = tryUnwrapStory(result)
        XCTAssertEqual(story.body.first?.kind, .paragraph)
        XCTAssertEqual(story.body.first?.text, summary)
    }

    func testFewerThanThreeStoriesIsReported() {
        let raw = reply(stories: [validStory()])
        let result = FeedValidation.author(from: raw, evidence: evidence(pages: [page("E1")]),
                                           profile: profile(), language: "en", hidden: [], now: t0)
        XCTAssertEqual(result.stories.count, 1)
        XCTAssertTrue(result.problems.contains { $0.contains("Only 1 stories survived") })
    }

    // MARK: The interest profile

    func testTheOwnersTopicsAndEditsSurviveARebuild() throws {
        let agents = InterestTopic(id: "t-old-agents", name: "Agents", keywords: ["agents"], weight: 0.5,
                                   feedback: 0.1, evidenceCount: 3, origin: .model, ownerEdited: false,
                                   dampenedAt: t0)
        let wood = InterestTopic(id: "t-wood", name: "Woodworking", keywords: ["tools"], weight: 0.9,
                                 feedback: 0, evidenceCount: 0, origin: .owner, ownerEdited: true,
                                 dampenedAt: nil)
        let existing = InterestProfile(updatedAt: t0, language: "en", brief: "My own words",
                                       briefEdited: true, signalsDigest: "old",
                                       topics: [agents, wood], suppressed: ["cooking"])
        let signals = FeedSignals(lines: ["[goal] Ship"], digest: "new", sessionCount: 1,
                                  noteCount: 0, characterCount: 10)
        let raw = profileReply(topics: [
            ["name": "Agents", "keywords": ["automation"], "weight": 0.9],
            ["name": "Cooking", "weight": 0.7],
            ["name": "Space", "keywords": ["astronomy"], "weight": 0.6],
        ])
        let result = try XCTUnwrap(FeedValidation.profile(from: raw, existing: existing, signals: signals,
                                                          language: "zh-Hant", now: t0))
        XCTAssertEqual(result.language, "zh-Hant")
        XCTAssertEqual(result.signalsDigest, "new")
        XCTAssertEqual(result.brief, "My own words", "the owner's brief was overwritten")
        XCTAssertTrue(result.briefEdited)
        XCTAssertEqual(result.suppressed, ["cooking"])
        XCTAssertEqual(result.topics.count, 3)

        let agentTopic = try XCTUnwrap(result.topics.first { $0.name == "Agents" })
        XCTAssertEqual(agentTopic.id, "t-old-agents", "the topic lost its identity across a rebuild")
        XCTAssertEqual(agentTopic.keywords, ["automation"])
        XCTAssertEqual(agentTopic.weight, 0.9, accuracy: 0.0001)
        XCTAssertEqual(agentTopic.feedback, 0.1, accuracy: 0.0001)
        XCTAssertEqual(agentTopic.evidenceCount, 3)
        XCTAssertEqual(agentTopic.dampenedAt, t0)
        XCTAssertFalse(result.topics.contains { $0.name == "Cooking" }, "a suppressed topic came back")
        XCTAssertTrue(result.topics.contains { $0.id == "t-wood" })
    }

    func testAProfileWithFewerThanTwoTopicsIsNotKept() {
        let signals = FeedSignals(lines: ["[goal] Ship"], digest: "new", sessionCount: 1,
                                  noteCount: 0, characterCount: 10)
        let raw = profileReply(topics: [["name": "Agents", "weight": 0.8]])
        XCTAssertNil(FeedValidation.profile(from: raw, existing: nil, signals: signals,
                                            language: "en", now: t0))
    }

    func testAPrivateTopicNameIsNotKept() {
        let signals = FeedSignals(lines: ["[goal] Ship"], digest: "new", sessionCount: 1,
                                  noteCount: 0, characterCount: 10)
        let raw = profileReply(topics: [
            ["name": "My password", "weight": 0.8],
            ["name": "Space", "weight": 0.6],
        ])
        XCTAssertNil(FeedValidation.profile(from: raw, existing: nil, signals: signals,
                                            language: "en", now: t0))
    }

    func testANewProfileUsesTheModelsBriefWhenTheOwnerHasNotEditedIt() throws {
        let signals = FeedSignals(lines: ["[goal] Ship"], digest: "new", sessionCount: 1,
                                  noteCount: 0, characterCount: 10)
        let raw = profileReply(brief: "A quiet week in agents and space",
                               topics: [["name": "Agents", "keywords": ["agents"], "weight": 0.8],
                                        ["name": "Space", "keywords": ["astronomy"], "weight": 0.6]])
        let result = try XCTUnwrap(FeedValidation.profile(from: raw, existing: nil, signals: signals,
                                                          language: "en", now: t0))
        XCTAssertEqual(result.brief, "A quiet week in agents and space")
        XCTAssertFalse(result.briefEdited)
        XCTAssertEqual(result.signalsDigest, "new")
    }

    // MARK: The suggestions

    private var suggestionSignals: FeedSignals {
        FeedSignals(lines: ["[goal] Ship the app"], digest: "new", sessionCount: 1, noteCount: 0,
                    characterCount: 10)
    }

    private func profileWith(_ suggestions: [String: Any]?,
                             existing: InterestProfile? = nil,
                             existingGoals: [String] = [],
                             existingSpaces: [String] = []) -> InterestProfile? {
        let raw = profileReply(topics: [["name": "Agents", "weight": 0.8],
                                        ["name": "Space", "weight": 0.6]],
                               suggestions: suggestions)
        return FeedValidation.profile(from: raw, existing: existing, signals: suggestionSignals,
                                      language: "en", now: t0,
                                      existingGoals: existingGoals, existingSpaces: existingSpaces)
    }

    func testSuggestionsAreParsedAndCapped() throws {
        let goals: [[String: Any]] = [
            ["title": "Tidy the photos", "why": "It kept coming up.",
             "steps": ["Delete the blurry shots", "Keep the best of the trip"]],
            ["title": "Bake a loaf",
             "steps": ["Pick a recipe", "Buy the flour", "Mix the dough", "Bake it slowly",
                       "Wait for it to cool", "Share a slice"]],
            ["title": "Sketch the garden", "steps": ["Choose one corner", "Draw for ten minutes"]],
            ["title": "Practice the piano", "steps": ["Warm up for five minutes", "Play the old piece"]],
            ["title": "Read two books", "steps": ["Pick the first", "Start tonight"]],
        ]
        let spaces: [[String: Any]] = [
            ["title": "Morning briefing", "prompt": "Read me the weather and the first meeting today."],
            ["title": "Focus hour", "prompt": "Turn on Do Not Disturb for the next hour."],
            ["title": "Inbox reset", "prompt": "Look through the notifications and keep the urgent ones."],
            ["title": "Photo tidy", "prompt": "Save the best screenshots into a new album."],
            ["title": "Desk reset", "prompt": "Clear the desk and start the next task."],
        ]
        let result = try XCTUnwrap(profileWith(["goals": goals, "spaces": spaces,
                                                "ideaIDs": ["focus", "screen", "remember",
                                                            "battery", "focus"]]))
        let plan = try XCTUnwrap(result.suggestions)
        XCTAssertEqual(plan.goals.count, SuggestedPlan.limit)
        XCTAssertEqual(plan.spaces.count, SuggestedPlan.limit)
        XCTAssertEqual(plan.ideaIDs, ["focus", "screen", "remember"])
        XCTAssertEqual(plan.goals[1].steps.count, 4, "a long step list was not capped")
        XCTAssertEqual(plan.goals[0].why, "It kept coming up.")
        XCTAssertEqual(plan.generatedAt, t0)
        XCTAssertEqual(plan.language, "en")
        XCTAssertEqual(plan.signalsDigest, "new")
        XCTAssertEqual(plan.goals[0].id, SuggestedPlan.goalID(plan.goals[0].title))
    }

    func testPrivateLinkedAndPersonalSuggestionsAreDropped() throws {
        let goals: [[String: Any]] = [
            ["title": "My password reset plan", "steps": ["Change it tonight", "Write it down"]],
            ["title": "Plan a trip with Sam", "steps": ["Pick a weekend", "Book a room"]],
            ["title": "Read https://example.com/guide", "steps": ["Open the page", "Take notes"]],
            ["title": "Message the team", "steps": ["Write the update", "Send it after lunch"]],
            ["title": "Bake a loaf", "why": "Ask Sarah about it.",
             "steps": ["Pick a recipe", "Buy the flour"]],
            ["title": "Read two books", "steps": ["Pick the first"]],
        ]
        let spaces: [[String: Any]] = [
            ["title": "Landlord", "prompt": "Email the landlord about the lease."],
            ["title": "Focus hour", "prompt": "Turn on Do Not Disturb for the next hour."],
            ["title": "Weekend walk", "prompt": "Read me the weather and the first meeting today."],
        ]
        let result = try XCTUnwrap(profileWith(["goals": goals, "spaces": spaces, "ideaIDs": ["focus"]]))
        let plan = try XCTUnwrap(result.suggestions)
        XCTAssertEqual(plan.goals.map(\.title), ["Bake a loaf"],
                       "a private, linked or personal goal survived")
        XCTAssertNil(plan.goals.first?.why, "a why that names someone survived")
        XCTAssertEqual(plan.spaces.map(\.title), ["Focus hour", "Weekend walk"])
        XCTAssertEqual(plan.ideaIDs, ["focus"])
    }

    func testSuggestionsAreDedupedAgainstTheOwnersGoalsAndSpaces() throws {
        let goals: [[String: Any]] = [
            ["title": "Ship the reading app", "steps": ["Pick the screens", "Ship the beta"]],
            ["title": "Plan a quiet reading week",
             "steps": ["Pick two short books", "Set an evening reminder"]],
            ["title": "Plan a quiet reading week", "steps": ["Find a chair", "Read one chapter"]],
            ["title": "Plan a quiet reading week", "steps": ["Choose a lamp", "Read one chapter"]],
        ]
        let spaces: [[String: Any]] = [
            ["title": "Morning briefing", "prompt": "Read me the weather and the first meeting today."],
            ["title": "Plan a quiet reading week", "prompt": "Choose two short books for the week."],
            ["title": "Focus hour", "prompt": "Turn on Do Not Disturb for the next hour."],
        ]
        let result = try XCTUnwrap(profileWith(["goals": goals, "spaces": spaces],
                                                existingGoals: ["Ship the reading app"],
                                                existingSpaces: ["Morning briefing",
                                                                 "Read me the weather and the first meeting today."]))
        let plan = try XCTUnwrap(result.suggestions)
        XCTAssertEqual(plan.goals.map(\.title), ["Plan a quiet reading week"])
        XCTAssertEqual(plan.spaces.map(\.title), ["Focus hour"])
    }

    func testIdeaIDsMustComeFromTheCompiledCatalog() throws {
        let result = try XCTUnwrap(profileWith(["ideaIDs": ["focus", "teleport", "screen",
                                                             "BATTERY", "focus"]]))
        XCTAssertEqual(result.suggestions?.ideaIDs, ["focus", "screen", "battery"])
    }

    func testBrokenSuggestionsNeverFailTheProfile() throws {
        let topics: [[String: Any]] = [["name": "Agents", "weight": 0.8],
                                       ["name": "Space", "weight": 0.6]]

        let asText = try XCTUnwrap(FeedValidation.profile(
            from: json(["version": 1, "brief": "b", "topics": topics, "suggestions": "none"]),
            existing: nil, signals: suggestionSignals, language: "en", now: t0))
        XCTAssertNil(asText.suggestions)
        XCTAssertEqual(asText.topics.count, 2)

        let mixedSuggestions: [String: Any] = [
            "goals": [42, ["title": "Tidy the photos",
                           "steps": ["Delete the blurry shots", "Keep the best of the trip"]]],
            "spaces": [["title": 7],
                       ["title": "Focus hour",
                        "prompt": "Turn on Do Not Disturb for the next hour."]],
            "ideaIDs": [7, "focus"],
        ]
        let mixed = try XCTUnwrap(FeedValidation.profile(
            from: json(["version": 1, "brief": "b", "topics": topics,
                        "suggestions": mixedSuggestions]),
            existing: nil, signals: suggestionSignals, language: "en", now: t0))
        XCTAssertEqual(mixed.suggestions?.goals.map(\.title), ["Tidy the photos"])
        XCTAssertEqual(mixed.suggestions?.spaces.map(\.title), ["Focus hour"])
        XCTAssertEqual(mixed.suggestions?.ideaIDs, ["focus"])

        let none = try XCTUnwrap(FeedValidation.profile(from: profileReply(topics: topics),
                                                        existing: nil, signals: suggestionSignals,
                                                        language: "en", now: t0))
        XCTAssertNil(none.suggestions)
    }

    // MARK: Pieces

    private var summary: String {
        "The piece follows a single agent through a week of small chores, showing where it helps and where a person still needs to step in with judgment."
    }

    private func profile() -> InterestProfile {
        InterestProfile(updatedAt: t0, language: "en", brief: "", briefEdited: false, signalsDigest: "d",
                        topics: [InterestTopic(id: "t-agents", name: "Agents", keywords: ["agents"],
                                               weight: 0.8, feedback: 0, evidenceCount: 1,
                                               origin: .model, ownerEdited: false, dampenedAt: nil)],
                        suppressed: [])
    }

    private func page(_ id: String, url: String = "https://example.com/field-guide",
                      site: String = "Example Review", title: String = "A field guide to small agents",
                      published: Date? = nil) -> FeedEvidence.Page {
        FeedEvidence.Page(id: id, url: url, siteName: site, title: title, publishedAt: published,
                          updatedAt: nil, text: articleText, images: [], topicID: "t-agents")
    }

    private func evidence(pages: [FeedEvidence.Page] = [], images: [FeedEvidence.Image] = [],
                          topics: [FeedEvidence.Topic]? = nil) -> FeedEvidence {
        let pages = pages.isEmpty ? [page("E1")] : pages
        let topics = topics ?? [FeedEvidence.Topic(id: "T1", topicID: "t-agents", name: "Agents",
                                                   keywords: ["agents"], weight: 0.8)]
        return FeedEvidence(pages: pages, images: images, topics: topics)
    }

    private func reply(stories: [[String: Any]], brief: String = "A quiet week in the tools I follow") -> String {
        let root: [String: Any] = ["version": 1, "brief": brief, "stories": stories]
        let data = try! JSONSerialization.data(withJSONObject: root)
        return String(decoding: data, as: UTF8.self)
    }

    private func profileReply(brief: String = "A quiet week", topics: [[String: Any]],
                              suggestions: [String: Any]? = nil) -> String {
        var root: [String: Any] = ["version": 1, "brief": brief, "topics": topics]
        if let suggestions { root["suggestions"] = suggestions }
        return json(root)
    }

    private func json(_ root: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: root)
        return String(decoding: data, as: UTF8.self)
    }

    private func wireStory(source: [String: Any]? = nil,
                           headline: String = "A small agent with big ambitions",
                           lead: String = "The magazine walks through how small agents handle everyday tool use, one careful step at a time.",
                           summary text: String? = nil,
                           body: [[String: Any]] = [], hero: String? = nil, topics: [String] = []) -> [String: Any] {
        var story: [String: Any] = [
            "emoji": "🤖",
            "headline": headline,
            "lead": lead,
            "summary": text ?? summary,
            "source": source ?? ["evidence": "E1"],
            "body": body,
            "topics": topics,
        ]
        if let hero { story["heroImage"] = hero }
        return story
    }

    private func validStory(source: String = "E1",
                            headline: String = "A small agent with big ambitions",
                            lead: String = "The magazine walks through how small agents handle everyday tool use, one careful step at a time.",
                            summary text: String? = nil,
                            body: [[String: Any]] = [], hero: String? = nil,
                            topics: [String] = ["T1"], kind: String? = nil,
                            pills: [String] = []) -> [String: Any] {
        var sourceValue: [String: Any] = ["evidence": source]
        if let kind { sourceValue["kind"] = kind }
        if !pills.isEmpty { sourceValue["extraPills"] = pills }
        return wireStory(source: sourceValue, headline: headline, lead: lead, summary: text,
                         body: body, hero: hero, topics: topics)
    }

    private func tryUnwrapStory(_ result: FeedValidation.AuthorResult,
                                file: StaticString = #filePath, line: UInt = #line) -> FeedStory {
        XCTAssertEqual(result.stories.count, 1, result.problems.joined(separator: " | "), file: file, line: line)
        return result.stories.first!
    }
}
