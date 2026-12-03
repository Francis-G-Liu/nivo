import Foundation
import Observation

/// One step of a goal: something small enough to tick off. Poki's Home page shows the goal and its
/// progress; the whole thing is the owner's own list, kept on this iPhone.
struct GoalStep: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var done = false
}

/// A goal on the Tasks page: a title, any steps, and the progress they add up to.
struct Goal: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var steps: [GoalStep] = []
    var createdAt = Date()
    var updatedAt = Date()

    var doneCount: Int { steps.filter(\.done).count }
    /// A goal with no steps is not complete; it is a line with nothing to tick yet.
    var isComplete: Bool { !steps.isEmpty && steps.allSatisfy(\.done) }
    /// 0 when there are no steps, so a fresh goal does not read as finished.
    var progress: Double { steps.isEmpty ? 0 : Double(doneCount) / Double(steps.count) }
}

/// The owner's goals (Home › Tasks), kept on this iPhone as JSON. Everything is local: no agent writes
/// here, and the list is the owner's alone.
@MainActor @Observable
final class GoalStore {
    static let shared = GoalStore()
    static let key = "home.goals"

    private(set) var goals: [Goal] = []
    @ObservationIgnored private let defaults: UserDefaults
    /// The screenshot and page-test data (`-pokiHomeSample 1`): never written back.
    @ObservationIgnored let isSample: Bool

    init(defaults: UserDefaults = .standard, sample: Bool? = nil) {
        self.defaults = defaults
        isSample = sample ?? defaults.bool(forKey: "pokiHomeSample")
        if isSample { goals = Self.sample } else { load() }
    }

    /// Open goals first, each set by when it last changed; finished ones settle at the bottom.
    var ordered: [Goal] {
        goals.sorted { a, b in
            if a.isComplete != b.isComplete { return !a.isComplete }
            return a.updatedAt > b.updatedAt
        }
    }

    var openGoals: [Goal] { ordered.filter { !$0.isComplete } }

    // MARK: Changing

    @discardableResult
    func addGoal(_ title: String) -> Goal? {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let goal = Goal(title: clean)
        goals.append(goal)
        save()
        return goal
    }

    func rename(_ id: UUID, to title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let index = goals.firstIndex(where: { $0.id == id }) else { return }
        goals[index].title = clean
        goals[index].updatedAt = Date()
        save()
    }

    func addStep(_ title: String, to goal: UUID) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let index = goals.firstIndex(where: { $0.id == goal }) else { return }
        goals[index].steps.append(GoalStep(title: clean))
        goals[index].updatedAt = Date()
        save()
    }

    func toggleStep(_ step: UUID, in goal: UUID) {
        guard let g = goals.firstIndex(where: { $0.id == goal }),
              let s = goals[g].steps.firstIndex(where: { $0.id == step }) else { return }
        goals[g].steps[s].done.toggle()
        goals[g].updatedAt = Date()
        save()
    }

    func deleteStep(_ step: UUID, in goal: UUID) {
        guard let g = goals.firstIndex(where: { $0.id == goal }) else { return }
        goals[g].steps.removeAll { $0.id == step }
        goals[g].updatedAt = Date()
        save()
    }

    func deleteGoal(_ id: UUID) {
        goals.removeAll { $0.id == id }
        save()
    }

    // MARK: Keeping

    private func load() {
        guard let data = defaults.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode([Goal].self, from: data) else { return }
        goals = decoded
    }

    private func save() {
        guard !isSample, let data = try? JSONEncoder().encode(goals) else { return }
        defaults.set(data, forKey: Self.key)
    }

    /// The page's sample: one goal under way, one finished.
    private static var sample: [Goal] {
        [
            Goal(title: AppLocalization.text(LocalizedStringResource("Tidy this week’s photos")), steps: [
                GoalStep(title: AppLocalization.text(LocalizedStringResource("Delete blurry shots")), done: true),
                GoalStep(title: AppLocalization.text(LocalizedStringResource("Keep the best of the trip"))),
                GoalStep(title: AppLocalization.text(LocalizedStringResource("Share the album with family"))),
            ]),
            Goal(title: AppLocalization.text(LocalizedStringResource("Finish the book on my desk")), steps: [
                GoalStep(title: AppLocalization.text(LocalizedStringResource("Read the last two chapters")), done: true),
                GoalStep(title: AppLocalization.text(LocalizedStringResource("Write three notes")), done: true),
            ]),
        ]
    }
}
