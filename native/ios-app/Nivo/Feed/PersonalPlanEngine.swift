import Foundation
import Observation

/// Builds the page suggestions the Tasks, Spaces and Ideas pages can show, from one interest-profile
/// call shared with the reading feed. Single-flight: opening several pages at once makes one call.
/// It never runs in sample mode, never writes sample data, and does nothing without a usable model.
/// Pages only call `ensureBuilt()` from a task; no UI is wired here.
@MainActor @Observable
final class PersonalPlanEngine {
    static let shared = PersonalPlanEngine()

    private(set) var isBuilding = false
    private(set) var problem: FeedProblem?

    @ObservationIgnored private let profiles: InterestProfileStore
    @ObservationIgnored private let model: any FeedModelCompleting
    @ObservationIgnored private let signals: @MainActor () -> FeedSignals
    @ObservationIgnored private let existingGoals: @MainActor () -> [String]
    @ObservationIgnored private let existingSpaces: @MainActor () -> [String]
    @ObservationIgnored private let language: @MainActor () -> String
    @ObservationIgnored private let now: () -> Date

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runID = UUID()

    init(profiles: InterestProfileStore? = nil,
         model: (any FeedModelCompleting)? = nil,
         signals: @escaping @MainActor () -> FeedSignals = { FeedSignalCollector.live() },
         existingGoals: @escaping @MainActor () -> [String] = { GoalStore.shared.openGoals.map(\.title) },
         existingSpaces: @escaping @MainActor () -> [String] = {
             SpaceStore.shared.spaces.flatMap { [$0.title, $0.prompt] }
         },
         language: @escaping @MainActor () -> String = { AppLocalization.language },
         now: @escaping () -> Date = Date.init) {
        self.profiles = profiles ?? .shared
        self.model = model ?? FeedModelClient()
        self.signals = signals
        self.existingGoals = existingGoals
        self.existingSpaces = existingSpaces
        self.language = language
        self.now = now
    }

    /// The pages' entry point. The existing cadence decides: build when the profile is missing, the
    /// language changed, it is older than a day, or the signals changed and it is over six hours old.
    /// Calling this while a build runs leaves that build in charge, so pages opened together share
    /// one model call.
    func ensureBuilt(force: Bool = false) {
        guard !profiles.isSample else { return }
        guard !isBuilding else { return }
        // `FeedModelClient.canRun` is `ModelKeys.hasUsableKey`: no key, no call.
        guard model.canRun else { problem = .noModel; return }
        let moment = now()
        let collected = signals()
        let wanted = language()
        guard profiles.needsBuild(signals: collected, language: wanted, now: moment, force: force) else {
            problem = nil
            return
        }
        if profiles.profile == nil, collected.isEmpty {
            problem = .noSignals
            return
        }
        start(signals: collected, language: wanted)
    }

    /// A test seam, as in `FeedEngine`: waits for the build under way (or the last one).
    func waitForFinish() async {
        await task?.value
    }

    private func start(signals collected: FeedSignals, language: String) {
        isBuilding = true
        problem = nil
        let run = UUID()
        runID = run
        task = Task { [weak self] in
            await self?.build(run: run, signals: collected, language: language)
        }
    }

    private func build(run: UUID, signals collected: FeedSignals, language: String) async {
        defer {
            if runID == run {
                isBuilding = false
                task = nil
            }
        }
        do {
            let prompt = FeedPrompts.profile(signals: collected, existing: profiles.profile, language: language)
            let raw = try await model.complete(prompt.prompt, instructions: prompt.instructions, timeout: 60)
            guard runID == run else { return }
            guard let built = FeedValidation.profile(from: raw, existing: profiles.profile, signals: collected,
                                                     language: language, now: now(),
                                                     existingGoals: existingGoals(),
                                                     existingSpaces: existingSpaces()) else {
                throw FeedProblem.interests
            }
            profiles.apply(built)
        } catch let failure as FeedModelClient.Failure {
            let mapped = problem(for: failure)
            if runID == run, !mapped.isQuiet { problem = mapped }
        } catch let failure as FeedProblem {
            if runID == run, !failure.isQuiet { problem = failure }
        } catch is CancellationError {
            // Stopped: the last plan stays.
        } catch {
            if runID == run { problem = .model }
        }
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
