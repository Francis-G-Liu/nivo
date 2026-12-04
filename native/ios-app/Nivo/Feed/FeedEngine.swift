import Foundation
import Observation

/// Builds the feed: the owner's interests, a web search for them, a few real pages read in the hidden
/// browser, and one model call that turns those pages into stories. Sources are filled in from what was
/// actually fetched; the model only cites evidence tokens. One build at a time, stoppable, and the last
/// good feed stays on screen until a new one passes every check.
@MainActor @Observable
final class FeedEngine {
    static let shared = FeedEngine()

    /// Automatic refreshes wait this long after any attempt, so opening the page repeatedly does not
    /// search and spend again.
    static let autoRefreshFloor: TimeInterval = 60 * 60

    private(set) var isRunning = false
    private(set) var stage: FeedStage?
    private(set) var problem: FeedProblem?

    @ObservationIgnored private let store: FeedStore
    @ObservationIgnored private let profiles: InterestProfileStore
    @ObservationIgnored private let web: any FeedWebReading
    @ObservationIgnored private let model: any FeedModelCompleting
    @ObservationIgnored private let images: any FeedImageFilling
    @ObservationIgnored private let signals: @MainActor () -> FeedSignals
    @ObservationIgnored private let now: () -> Date

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runID = UUID()

    init(store: FeedStore? = nil,
         profiles: InterestProfileStore? = nil,
         web: (any FeedWebReading)? = nil,
         model: (any FeedModelCompleting)? = nil,
         images: any FeedImageFilling = FeedImages(),
         signals: @escaping @MainActor () -> FeedSignals = { FeedSignalCollector.live() },
         now: @escaping () -> Date = Date.init) {
        self.store = store ?? .shared
        self.profiles = profiles ?? .shared
        self.web = web ?? FeedWeb.shared
        self.model = model ?? FeedModelClient()
        self.images = images
        self.signals = signals
        self.now = now
    }

    var canRun: Bool { model.canRun }

    // MARK: Starting and stopping

    /// The owner's tap: build now, even when the feed is fresh.
    func refresh(language: String = AppLocalization.language, rebuildProfile: Bool = false) {
        start(force: true, rebuildProfile: rebuildProfile, language: language)
    }

    /// Called when the page opens: the first feed builds itself once a model is ready, and later
    /// rebuilds only with the switch on, when stale, and at most once an hour.
    func autoRefreshIfNeeded(language: String = AppLocalization.language) {
        guard !isRunning, !store.isSample, canRun else { return }
        let moment = now()
        guard store.needsRefresh(now: moment, language: language, autoRefresh: store.autoRefresh) else { return }
        if let last = store.lastAttemptAt, moment.timeIntervalSince(last) < Self.autoRefreshFloor { return }
        // With no profile and nothing to learn one from, a first attempt would only fail and spend the
        // hour; the owner can still add an interest or build from the header.
        if profiles.profile == nil, signals().isEmpty { return }
        start(force: false, rebuildProfile: false, language: language)
    }

    func cancel() {
        guard isRunning else { return }
        runID = UUID()
        task?.cancel()
        task = nil
        model.cancel()
        web.cancel()
        isRunning = false
        stage = nil
    }

    /// A test seam: waits for the build under way (or the last one) to finish.
    func waitForFinish() async {
        await task?.value
    }

    private func start(force: Bool, rebuildProfile: Bool, language: String) {
        guard !isRunning else { return }
        guard canRun else { problem = .noModel; return }
        problem = nil
        isRunning = true
        stage = .interests
        let run = UUID()
        runID = run
        let startedAt = now()
        store.recordAttempt(at: startedAt)
        task = Task { [weak self] in
            await self?.build(run: run, language: language, startedAt: startedAt, rebuildProfile: rebuildProfile)
        }
    }

    // MARK: The build

    private func build(run: UUID, language: String, startedAt: Date, rebuildProfile: Bool) async {
        defer {
            if runID == run {
                isRunning = false
                stage = nil
                task = nil
            }
        }
        do {
            let collected = signals()
            let profile = try await interestProfile(run: run, signals: collected, language: language,
                                                    startedAt: startedAt, rebuildProfile: rebuildProfile)
            let pages = try await readSources(run: run, profile: profile, language: language)
            let result = try await writeStories(run: run, profile: profile, pages: pages, language: language)

            setStage(.pictures, run: run)
            let prepared = await images.prepare(stories: result.stories, cache: FeedPaths.images)
            try check(run)

            let stories = prepared.isEmpty ? result.stories : prepared
            guard runID == run else { return }
            let brief = result.brief.isEmpty ? profile.brief : result.brief
            store.replace(stories: stories, brief: brief, language: language, now: now())
        } catch let problem as FeedProblem {
            if runID == run, !problem.isQuiet { self.problem = problem }
        } catch is CancellationError {
            // Stopped from the page: no message, the saved feed stays.
        } catch {
            if runID == run { problem = .model }
        }
    }

    // MARK: Interests

    private func interestProfile(run: UUID, signals collected: FeedSignals, language: String,
                                 startedAt: Date, rebuildProfile: Bool) async throws -> InterestProfile {
        try check(run)
        if let existing = profiles.profile,
           !profiles.needsBuild(signals: collected, language: language, now: now(), force: rebuildProfile) {
            return existing
        }
        if profiles.profile == nil, collected.isEmpty {
            throw FeedProblem.noSignals
        }
        setStage(.interests, run: run)
        do {
            let prompt = FeedPrompts.profile(signals: collected, existing: profiles.profile, language: language)
            let raw = try await model.complete(prompt.prompt, instructions: prompt.instructions, timeout: 60)
            try check(run)
            guard let built = FeedValidation.profile(from: raw, existing: profiles.profile, signals: collected,
                                                     language: language, now: now(),
                                                     existingGoals: GoalStore.shared.openGoals.map(\.title),
                                                     existingSpaces: SpaceStore.shared.spaces.flatMap { [$0.title, $0.prompt] }) else {
                throw FeedProblem.interests
            }
            profiles.apply(built)
            return built
        } catch let failure as FeedModelClient.Failure {
            if case .cancelled = failure { throw FeedProblem.cancelled }
            if let existing = profiles.profile, existing.topics.count >= 2 { return existing }
            throw problem(for: failure)
        } catch let problem as FeedProblem {
            if let existing = profiles.profile, existing.topics.count >= 2 { return existing }
            throw problem
        }
    }

    // MARK: Searching and reading

    private func readSources(run: UUID, profile: InterestProfile, language: String) async throws -> [FeedPageContent] {
        try check(run)
        let queries = FeedQueries.build(profile: profile, now: now())
        guard !queries.isEmpty else { throw FeedProblem.interests }
        var hits: [FeedSearchHit] = []
        var blocked = false
        var sawNetwork = false
        for (index, query) in queries.enumerated() {
            try check(run)
            setStage(.searching(done: index, total: queries.count), run: run)
            do {
                let found = try await web.search(query.text, language: language)
                hits += found.map { $0.withTopic(query.topicID) }
            } catch FeedWebError.humanCheck {
                blocked = true
            } catch {
                // One search that failed — including a navigation WebKit dropped — leaves the other
                // queries their turn. The owner's own stop is caught by `check(run)` above.
                sawNetwork = true
            }
            if hits.count >= 12 { break }
        }
        try check(run)
        if hits.isEmpty {
            if blocked { throw FeedProblem.humanCheck }
            throw sawNetwork ? FeedProblem.network : FeedProblem.noResults
        }

        let chosen = FeedSearchFilter.choose(hits, profile: profile,
                                             hidden: Set(store.hiddenURLs.keys), limit: 8, perHost: 2)
        guard !chosen.isEmpty else { throw FeedProblem.noResults }

        var contents: [FeedPageContent] = []
        var readHumanCheck = false
        let readStarted = now()
        for (index, hit) in chosen.enumerated() {
            if contents.count >= 6 { break }
            if contents.count >= 3, now().timeIntervalSince(readStarted) > 180 { break }
            try check(run)
            setStage(.reading(done: index, total: chosen.count), run: run)
            do {
                let page = try await web.fetch(hit.url, topicID: hit.topicID)
                if !contents.contains(where: { $0.url == page.url }) { contents.append(page) }
            } catch FeedWebError.humanCheck {
                readHumanCheck = true
            } catch {
                // One page that could not be read leaves the next pages their turn, and the sources
                // check below decides with what was actually read. A stop by the owner is caught by
                // `check(run)`, not here.
                sawNetwork = true
            }
        }
        try check(run)
        guard contents.count >= 3 else {
            if readHumanCheck || blocked { throw FeedProblem.humanCheck }
            throw sawNetwork ? FeedProblem.network : FeedProblem.sources
        }
        return contents
    }

    // MARK: Writing

    private func writeStories(run: UUID, profile: InterestProfile, pages: [FeedPageContent],
                              language: String) async throws -> FeedValidation.AuthorResult {
        try check(run)
        let evidence = FeedEvidence.pack(pages: pages, profile: profile, now: now(), maxPages: 6)
        guard evidence.pages.count >= 3 else { throw FeedProblem.sources }

        setStage(.writing, run: run)
        let hidden = Set(store.hiddenURLs.keys)
        let prompt = FeedPrompts.author(profile: profile, evidence: evidence, language: language, now: now())
        let first = try await complete(prompt.prompt, instructions: prompt.instructions, timeout: 120, run: run)
        var result = FeedValidation.author(from: first, evidence: evidence, profile: profile,
                                           language: language, hidden: hidden, now: now())
        if result.stories.count < 3, !result.problems.isEmpty {
            let repair = FeedPrompts.repair(previous: first, problems: result.problems, evidence: evidence,
                                            profile: profile, language: language, now: now())
            let second = try await complete(repair.prompt, instructions: repair.instructions, timeout: 90, run: run)
            result = FeedValidation.author(from: second, evidence: evidence, profile: profile,
                                           language: language, hidden: hidden, now: now())
        }
        try check(run)
        guard result.stories.count >= 3 else { throw FeedProblem.unverified }
        return result
    }

    private func complete(_ prompt: String, instructions: String, timeout: TimeInterval,
                          run: UUID) async throws -> String {
        do {
            return try await model.complete(prompt, instructions: instructions, timeout: timeout)
        } catch let failure as FeedModelClient.Failure {
            throw problem(for: failure)
        }
    }

    // MARK: Small pieces

    private func setStage(_ stage: FeedStage?, run: UUID) {
        guard runID == run else { return }
        self.stage = stage
    }

    private func check(_ run: UUID) throws {
        if Task.isCancelled || runID != run { throw FeedProblem.cancelled }
    }

    private func problem(for failure: FeedModelClient.Failure) -> FeedProblem {
        switch failure {
        case .noModel: .noModel
        case .cancelled: .cancelled
        case .timedOut: .modelTimeout
        case .failed: .model
        }
    }
}

/// The searches one profile becomes: the strongest interests first, named with the words the profile
/// keeps for them, at most five and never two that say the same thing.
enum FeedQueries {
    struct Query: Equatable, Sendable {
        var text: String
        var topicID: String
    }

    static func build(profile: InterestProfile, now: Date = Date(), limit: Int = 5) -> [Query] {
        let topics = profile.topics
            .sorted { $0.effectiveWeight(now: now) > $1.effectiveWeight(now: now) }
            .prefix(3)
        var queries: [Query] = []
        for topic in topics {
            let name = FeedText.clean(topic.name)
            guard !name.isEmpty else { continue }
            let keywords = topic.keywords.map(FeedText.clean).filter { !$0.isEmpty }
            let main = keywords.first.map { "\(name) \($0)" } ?? name
            add(main, topicID: topic.id, to: &queries, limit: limit)
            if keywords.count > 1, queries.count < limit {
                add("\(name) \(keywords.prefix(2).joined(separator: " "))", topicID: topic.id,
                    to: &queries, limit: limit)
            }
        }
        return queries
    }

    private static func add(_ raw: String, topicID: String, to queries: inout [Query], limit: Int) {
        guard queries.count < limit else { return }
        let text = FeedText.truncated(FeedText.clean(raw), limit: 80)
        guard !text.isEmpty else { return }
        guard !queries.contains(where: { HomeShortcuts.similar($0.text, text) }) else { return }
        queries.append(Query(text: text, topicID: topicID))
    }
}
