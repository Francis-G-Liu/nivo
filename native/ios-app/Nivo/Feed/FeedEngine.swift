import Foundation
import NivoCore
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
    private(set) var isLoadingMore = false
    private(set) var canPaginateCloud = false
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

    var canRun: Bool { model.canRun || CloudServerStore.shared.isConfigured }

    // MARK: Starting and stopping

    /// The owner's tap: build now, even when the feed is fresh.
    func refresh(language: String = AppLocalization.language, rebuildProfile: Bool = false) {
        if CloudServerStore.shared.isConfigured && !store.isSample {
            startCloudPull(reason: "open", language: language)
            return
        }
        start(force: true, rebuildProfile: rebuildProfile, language: language)
    }

    /// Called when the page opens: if a cloud server is configured, pulls a fresh batch of 25
    /// unseen stories (respecting the 10-minute grace window so quick app switches keep scroll state).
    func autoRefreshIfNeeded(language: String = AppLocalization.language) {
        guard !isRunning, !store.isSample else { return }
        if CloudServerStore.shared.isConfigured {
            if store.stories.isEmpty || CloudServerStore.shared.shouldPullFreshOpenBatch(now: now()) {
                startCloudPull(reason: "open", language: language)
            }
            return
        }
        guard canRun else { return }
        let moment = now()
        guard store.needsRefresh(now: moment, language: language, autoRefresh: store.autoRefresh) else { return }
        if let last = store.lastAttemptAt, moment.timeIntervalSince(last) < Self.autoRefreshFloor {
            AppLog.shared.add("feed", "auto refresh waits: last attempt \(Int(moment.timeIntervalSince(last)))s ago")
            return
        }
        // With no profile and nothing to learn one from, a first attempt would only fail and spend the
        // hour; the owner can still add an interest or build from the header.
        if profiles.profile == nil, signals().isEmpty { return }
        start(force: false, rebuildProfile: false, language: language)
    }

    /// Pulls 25 unseen stories from the self-hosted Windows Docker server.
    /// Downloads hero images, persists locally FIRST, then sends ACK (which triggers the server's 500-item watermark refill).
    func pullCloudBatch(reason: String, language: String = AppLocalization.language) async {
        guard !store.isSample else { return }
        if reason == "paginate" {
            guard !isLoadingMore, !isRunning, let client = CloudSyncCoordinator.shared.currentClient() else { return }
            isLoadingMore = true
            defer { isLoadingMore = false }
            await fetchAndStoreCloudBatch(client: client, reason: reason, language: language, run: nil)
            return
        }
        guard !isRunning else { return }
        startCloudPull(reason: reason, language: language)
        await task?.value
    }

    private func startCloudPull(reason: String, language: String) {
        guard !store.isSample, !isRunning, CloudServerStore.shared.isConfigured else { return }
        problem = nil
        isRunning = true
        stage = .reading(done: 0, total: 25)
        let run = UUID()
        runID = run
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.runID == run {
                    self.isRunning = false
                    self.stage = nil
                    self.task = nil
                }
            }
            guard let client = CloudSyncCoordinator.shared.currentClient() else { return }
            await self.fetchAndStoreCloudBatch(client: client, reason: reason, language: language, run: run)
        }
    }

    private func fetchAndStoreCloudBatch(client: CloudSyncClient, reason: String, language: String, run: UUID?) async {
        do {
            let response = try await client.pullFeed(limit: 25, reason: reason, language: language)
            if let run { try check(run) }
            if Task.isCancelled { return }
            let moment = now()
            let mapped = response.items.compactMap { $0.toFeedStory(now: moment) }
            guard !mapped.isEmpty else {
                canPaginateCloud = false
                return
            }
            if let run { setStage(.pictures, run: run) }
            let stories = await prepareCloudImages(mapped: mapped, preserveExisting: reason == "paginate")
            if let run { try check(run) }
            if Task.isCancelled { return }
            if reason == "paginate" {
                _ = store.appendStories(stories, now: moment)
            } else {
                store.replace(stories: stories, brief: store.brief, language: language, now: moment)
                CloudServerStore.shared.lastOpenPullAt = moment
            }
            canPaginateCloud = true
            // ACK strictly after persisting locally so interrupted pulls never lose stories.
            try? await client.ackFeed(itemIDs: response.items.map(\.id))
            CloudServerStore.shared.lastError = nil
        } catch is CancellationError {
            // Stopped from the page: keep saved stories and say nothing.
        } catch {
            if let run, (Task.isCancelled || runID != run) { return }
            if Task.isCancelled { return }
            CloudServerStore.shared.lastError = error.localizedDescription
            if reason != "paginate" {
                problem = .network
            }
        }
    }

    private func prepareCloudImages(mapped: [FeedStory], preserveExisting: Bool) async -> [FeedStory] {
        guard preserveExisting && !store.stories.isEmpty else {
            let prepared = await images.prepare(stories: mapped, cache: FeedPaths.images)
            return prepared.isEmpty ? mapped : prepared
        }
        // FeedImages.prepare prunes files not referenced by its input array. Pass lightweight
        // placeholders for already-loaded stories so pagination never deletes their cached images
        // and does not re-request missing site icons.
        let keepPlaceholders: [FeedStory] = store.stories.map { existing in
            var copy = existing
            copy.images = existing.images.filter { $0.localFile != nil }
            if copy.source.iconFile == nil {
                copy.source.url = ""
            }
            return copy
        }
        let combined = keepPlaceholders + mapped
        let prepared = await images.prepare(stories: combined, cache: FeedPaths.images)
        let extracted: [FeedStory]
        if prepared.count == combined.count {
            extracted = Array(prepared.suffix(mapped.count))
        } else {
            let newIDs = Set(mapped.map(\.id))
            extracted = prepared.filter { newIDs.contains($0.id) }
        }
        return extracted.isEmpty ? mapped : extracted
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

    #if DEBUG
    /// A test seam for checking the feed page's status and problem cards deterministically.
    func setPreviewState(isRunning: Bool, stage: FeedStage? = nil, problem: FeedProblem? = nil) {
        self.isRunning = isRunning
        self.stage = stage
        self.problem = problem
    }
    #endif

    private func start(force: Bool, rebuildProfile: Bool, language: String) {
        guard !isRunning else { return }
        guard canRun else { problem = .noModel; return }
        problem = nil
        isRunning = true
        stage = .interests
        AppLog.shared.add("feed", "build started (force: \(force), profile rebuild: \(rebuildProfile), \(language))")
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
            let sources = try await readSources(run: run, profile: profile, language: language)
            let result = try await writeStories(run: run, profile: profile, pages: sources.pages,
                                                attempted: sources.attempted, language: language)

            setStage(.pictures, run: run)
            let prepared = await images.prepare(stories: result.stories, cache: FeedPaths.images)
            try check(run)

            let stories = prepared.isEmpty ? result.stories : prepared
            guard runID == run else { return }
            let brief = result.brief.isEmpty ? profile.brief : result.brief
            store.replace(stories: stories, brief: brief, language: language, now: now())
            AppLog.shared.add("feed", "build saved: \(stories.count) stories")
        } catch let problem as FeedProblem {
            if runID == run, !problem.isQuiet { self.problem = problem }
            if runID == run { AppLog.shared.add("feed", "build stopped: \(problem)") }
        } catch is CancellationError {
            // Stopped from the page: no message, the saved feed stays.
            AppLog.shared.add("feed", "build cancelled")
        } catch {
            if runID == run { problem = .model }
            AppLog.shared.add("feed", "build stopped: \(Self.label(error))")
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

    private func readSources(run: UUID, profile: InterestProfile,
                             language: String) async throws -> (pages: [FeedPageContent], attempted: Int) {
        try check(run)
        let queries = FeedQueries.build(profile: profile, now: now())
        guard !queries.isEmpty else { throw FeedProblem.interests }
        AppLog.shared.add("feed", "searching \(queries.count) queries in \(language)")
        var hits: [FeedSearchHit] = []
        var blocked = false
        var searchFailures = 0
        for (index, query) in queries.enumerated() {
            try check(run)
            setStage(.searching(done: index, total: queries.count), run: run)
            do {
                let found = try await web.search(query.text, language: language)
                hits += found.map { $0.withTopic(query.topicID) }
                AppLog.shared.add("feed", "search \(index + 1)/\(queries.count): \(found.count) results")
            } catch FeedWebError.humanCheck {
                blocked = true
                AppLog.shared.add("feed", "search \(index + 1)/\(queries.count): asked for a human check")
            } catch {
                // One search that failed — including a navigation WebKit dropped — leaves the other
                // queries their turn. The owner's own stop is caught by `check(run)` above.
                searchFailures += 1
                AppLog.shared.add("feed", "search \(index + 1)/\(queries.count): failed (\(Self.label(error)))")
            }
            if hits.count >= 12 { break }
        }
        try check(run)
        if hits.isEmpty {
            if blocked { throw FeedProblem.humanCheck }
            throw searchFailures > 0 ? FeedProblem.network : FeedProblem.noResults
        }
        AppLog.shared.add("feed", "search done: \(hits.count) results, \(searchFailures) queries failed")

        let chosen = FeedSearchFilter.choose(hits, profile: profile,
                                             hidden: Set(store.hiddenURLs.keys), limit: 8, perHost: 2)
        guard !chosen.isEmpty else { throw FeedProblem.noResults }

        var contents: [FeedPageContent] = []
        var readHumanCheck = false
        var readFailures = 0
        let readStarted = now()
        for (index, hit) in chosen.enumerated() {
            if contents.count >= 6 { break }
            if contents.count >= 3, now().timeIntervalSince(readStarted) > 180 { break }
            try check(run)
            setStage(.reading(done: index, total: chosen.count), run: run)
            do {
                let page = try await web.fetch(hit.url, topicID: hit.topicID)
                if !contents.contains(where: { $0.url == page.url }) { contents.append(page) }
                AppLog.shared.add("feed", "read \(index + 1)/\(chosen.count) \(Self.host(page.url)): ok")
            } catch FeedWebError.humanCheck {
                readHumanCheck = true
                AppLog.shared.add("feed", "read \(index + 1)/\(chosen.count) \(Self.host(hit.url)): human check")
            } catch {
                // One page that could not be read leaves the next pages their turn, and the sources
                // check below decides with what was actually read. A stop by the owner is caught by
                // `check(run)`, not here.
                readFailures += 1
                AppLog.shared.add("feed", "read \(index + 1)/\(chosen.count) \(Self.host(hit.url)): failed (\(Self.label(error)))")
            }
        }
        try check(run)
        AppLog.shared.add("feed", "read done: \(contents.count) pages, \(readFailures) failed")
        if contents.isEmpty, readHumanCheck || blocked {
            // Every page led to a check: the model's own reading would land on the same wall, so say
            // what happened instead of spending another call.
            throw FeedProblem.humanCheck
        }
        // Too few pages is no longer the end of the build: the author model gets the gathering tools
        // and reads for itself. What was read here is where it starts.
        return (contents, chosen.count)
    }

    /// A host for the log: the site, never the address's path, which can carry a search term.
    private static func host(_ url: String) -> String {
        URL(string: url)?.host() ?? "?"
    }

    /// What went wrong, short enough for a log line, and never the error's own text: it can carry a
    /// URL with a search term in it.
    private static func label(_ error: Error) -> String {
        guard let web = error as? FeedWebError else { return "failed" }
        switch web {
        case .refusedURL: return "refused URL"
        case .notHTTPS: return "not https"
        case .httpStatus(let code): return "HTTP \(code)"
        case .timeout: return "timeout"
        case .emptyPage: return "empty page"
        case .humanCheck: return "human check"
        case .noResults: return "no results"
        case .navigation: return "navigation"
        case .cancelled: return "cancelled"
        }
    }

    // MARK: Writing

    private func writeStories(run: UUID, profile: InterestProfile, pages: [FeedPageContent],
                              attempted: Int, language: String) async throws -> FeedValidation.AuthorResult {
        try check(run)
        let desk = FeedDesk(pages: pages, profile: profile, now: now())
        let initial = FeedEvidence.pack(pages: pages, profile: profile, now: now(), maxPages: 6)
        if initial.pages.count >= 3 {
            return try await authorOnce(run: run, profile: profile, evidence: initial,
                                        attempted: attempted, language: language)
        }
        // The fixed pipeline's searches answered but too few of their pages could be read. The same
        // author is called with the gathering tools instead of the build stopping on "not enough
        // sources could be read": it searches again with its own words, opens what it finds, and
        // writes from the pages it actually read.
        return try await gatherAndAuthor(run: run, desk: desk, attempted: attempted, language: language)
    }

    private func authorOnce(run: UUID, profile: InterestProfile, evidence: FeedEvidence,
                            attempted: Int, language: String) async throws -> FeedValidation.AuthorResult {
        try check(run)
        guard evidence.pages.count >= 3 else {
            throw FeedProblem.sources(read: evidence.pages.count, of: max(attempted, evidence.pages.count))
        }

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

    /// The gathering call: the author searches and reads pages itself, then writes in the same shape,
    /// and the evidence it filled is what the validator checks every story against.
    private func gatherAndAuthor(run: UUID, desk: FeedDesk, attempted: Int,
                                 language: String) async throws -> FeedValidation.AuthorResult {
        try check(run)
        setStage(.gathering, run: run)
        AppLog.shared.add("feed", "gathering: \(desk.evidence.pages.count) usable pages of \(attempted) read; the model searches for more")

        let profile = desk.profile
        let prompt = FeedPrompts.agentAuthor(profile: profile, evidence: desk.evidence,
                                             language: language, now: now())
        let hidden = Set(store.hiddenURLs.keys)
        let first: String
        do {
            first = try await model.complete(prompt.prompt, instructions: prompt.instructions,
                                             timeout: 240, maxTurns: 12,
                                             tools: FeedAgentTools.specs,
                                             perform: { [weak self] call in
                                                 guard let self else {
                                                     return NivoCore.ToolAnswer(text: "The build stopped.", jpeg: nil, isError: true)
                                                 }
                                                 return await self.answer(call, desk: desk, run: run,
                                                                          language: language, hidden: hidden)
                                             })
        } catch let failure as FeedModelClient.Failure {
            if case .cancelled = failure { throw FeedProblem.cancelled }
            // A model that spent its turns reading and never wrote is not a dead end when the pages
            // are now here: the ordinary authoring call writes from them.
            if desk.evidence.pages.count >= 3 {
                AppLog.shared.add("feed", "gathering stopped before writing; authoring from \(desk.evidence.pages.count) pages")
                return try await authorOnce(run: run, profile: profile, evidence: desk.evidence,
                                            attempted: attempted, language: language)
            }
            throw problem(for: failure)
        }
        try check(run)

        let evidence = desk.evidence
        AppLog.shared.add("feed", "gathering done: \(evidence.pages.count) pages from \(desk.searches) searches")
        guard evidence.pages.count >= 3 else {
            throw FeedProblem.sources(read: evidence.pages.count, of: max(attempted, evidence.pages.count))
        }

        setStage(.writing, run: run)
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

    /// One tool call from the gathering author, answered from the real web: a search, or one page read
    /// and added to the evidence. Nothing here can invent a source: a page is citable only once it was
    /// actually fetched, and its token comes from the same pack the validator uses.
    private func answer(_ call: ToolCall, desk: FeedDesk, run: UUID,
                        language: String, hidden: Set<String>) async -> NivoCore.ToolAnswer {
        do {
            try check(run)
            let arguments = Self.arguments(call.arguments)
            switch call.name {
            case FeedAgentTools.searchName:
                let query = ((arguments["query"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else { return Self.toolAnswer("feed_search needs a query.", error: true) }
                guard desk.countSearch() else {
                    return Self.toolAnswer("All \(desk.searchLimit) searches are used. Open a result you already have, or write with the pages you read.", error: true)
                }
                let found = try await web.search(query, language: language)
                try check(run)
                AppLog.shared.add("feed", "gathering search \(desk.searches): \(found.count) results")
                guard !found.isEmpty else {
                    return Self.toolAnswer("No results for that search. Try other words.", error: false)
                }
                let limit = min(max((arguments["limit"] as? Int) ?? 8, 1), 10)
                let lines = found.prefix(limit).enumerated().map { index, hit -> String in
                    var line = "\(index + 1). \(hit.title)\n   url: \(hit.url)"
                    let snippet = FeedText.truncated(FeedText.clean(hit.snippet), limit: 240)
                    if !snippet.isEmpty { line += "\n   snippet: \(snippet)" }
                    return line
                }
                return Self.toolAnswer("Results (open one with feed_open to read it):\n" + lines.joined(separator: "\n"),
                                       error: false)
            case FeedAgentTools.openName:
                let raw = ((arguments["url"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { return Self.toolAnswer("feed_open needs a url.", error: true) }
                guard let request = FeedURL.normalized(raw) else {
                    return Self.toolAnswer("feed_open needs a full https address from a feed_search answer.", error: true)
                }
                guard !hidden.contains(request) else {
                    return Self.toolAnswer("The reader hid that page. Try another result.", error: true)
                }
                guard desk.pages.count < desk.maxPages else {
                    return Self.toolAnswer("The desk is full. Write with the pages you already read.", error: true)
                }
                if desk.hasURL(request), let token = desk.token(for: request) {
                    return Self.toolAnswer("\(token) is already open. Use the text you already read.", error: false)
                }
                let page = try await web.fetch(request, topicID: nil)
                try check(run)
                guard FeedDesk.usable(page) else {
                    return Self.toolAnswer("That page had too little text to be a source. Try another result.", error: true)
                }
                guard desk.add(page) else {
                    return Self.toolAnswer("That page could not be added. Try another result.", error: true)
                }
                let pageURL = FeedURL.normalized(page.url) ?? page.url
                guard let packed = desk.evidence.pages.first(where: {
                    (FeedURL.normalized($0.url) ?? $0.url) == pageURL
                }) else {
                    return Self.toolAnswer("That page had too little text to be a source. Try another result.", error: true)
                }
                AppLog.shared.add("feed", "gathering read \(Self.host(page.url)): \(packed.id)")
                var text = "[\(packed.id)] site: \(packed.siteName) | title: \(packed.title)\n"
                if !packed.images.isEmpty {
                    text += "images: " + packed.images.map { image in
                        image.alt.map { "\(image.id) (\(FeedText.truncated($0, limit: 80)))" } ?? image.id
                    }.joined(separator: ", ") + "\n"
                }
                text += "text:\n\(packed.text)"
                return Self.toolAnswer(text, error: false)
            default:
                return Self.toolAnswer("There is no tool named \(call.name).", error: true)
            }
        } catch is FeedProblem {
            return Self.toolAnswer("The build was stopped.", error: true)
        } catch {
            if Task.isCancelled { return Self.toolAnswer("The build was stopped.", error: true) }
            AppLog.shared.add("feed", "gathering \(call.name) failed: \(Self.label(error))")
            return Self.toolAnswer("That page could not be read (\(Self.label(error))). Try another result.",
                                   error: true)
        }
    }

    private static func arguments(_ raw: String) -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    private static func toolAnswer(_ text: String, error: Bool) -> NivoCore.ToolAnswer {
        NivoCore.ToolAnswer(text: text, jpeg: nil, isError: error)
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
