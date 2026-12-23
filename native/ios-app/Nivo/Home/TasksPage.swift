import SwiftUI

/// The Tasks page (Home › Tasks): the owner's goals, each broken into steps small enough to tick off.
/// A goal can be renamed or dropped from its own menu, steps can be added, ticked and removed, and the
/// first open step can be handed to Nivo as a task. Everything is local: `GoalStore` keeps the list on
/// this iPhone and is the only way the page changes it.
struct TasksPage: View {
    var goals: GoalStore = .shared
    /// The shared interest profile: its plan supplies the goal suggestions shown above the list.
    var profiles: InterestProfileStore = .shared
    /// Builds the plan from the profile's signals when this page comes to the front.
    var planEngine: PersonalPlanEngine = .shared
    /// False while Nivo runs another task: nothing here starts a second one.
    var canRun: Bool
    /// Starts a task in the chat: a new conversation with this sentence, sent.
    var run: (String) -> Void
    /// True while the app shows this page in front. Default false keeps a direct render from
    /// spending a profile call; the tab host passes true for the page it shows.
    var isActive = false

    @State private var newGoal = ""

    private var trimmedGoal: String { newGoal.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HomeMetrics.gap) {
                Text("Small steps, kept together. Nivo can take the next one.")
                    .font(.subheadline)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                if !canRun { runningNote }
                newGoalCard
                if let plan = profiles.visibleSuggestions(), !plan.goals.isEmpty {
                    suggestedGoalsSection(Array(plan.goals.prefix(SuggestedPlan.limit)))
                }
                if goals.goals.isEmpty {
                    HomeEmptyCard(
                        symbol: "checklist",
                        title: "No tasks yet",
                        message: "Add a goal and break it into steps. Each step is something Nivo can do with you."
                    )
                } else {
                    VStack(spacing: 12) {
                        ForEach(goals.ordered) { goal in
                            TasksGoalCard(goal: goal, goals: goals, canRun: canRun, run: run)
                        }
                    }
                    .animation(.snappy(duration: 0.28), value: goals.goals)
                }
            }
            .padding(.horizontal, HomeMetrics.margin)
            .padding(.top, 10)
            .padding(.bottom, HomeMetrics.dockClearance)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .background { HomeBackdrop(home: true, working: false) }
        .navigationTitle(AppLocalization.text(LocalizedStringResource("Tasks")))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("tasks.page")
        .task(id: isActive) {
            guard isActive else { return }
            planEngine.ensureBuilt()
        }
    }

    /// Said once, quietly, while Nivo has another task in its hands.
    private var runningNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "hourglass")
                .font(.caption)
                .accessibilityHidden(true)
            Text("Nivo is running. Finish or stop the task first.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color(.secondaryLabel))
    }

    // MARK: A new goal

    private var newGoalCard: some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "plus.circle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Tint.brandLinkText)
                        .padding(.top, 3)
                        .accessibilityHidden(true)
                    TextField("What do you want to get done?", text: $newGoal, axis: .vertical)
                        .font(.body)
                        .lineLimit(1...3)
                        .submitLabel(.done)
                        .onSubmit(addGoal)
                        .accessibilityIdentifier("tasks.newGoal")
                }
                HStack {
                    Spacer(minLength: 8)
                    HomePrimaryButton(title: "Add Task", symbol: "plus", enabled: !trimmedGoal.isEmpty, action: addGoal)
                        .accessibilityIdentifier("tasks.addGoal")
                }
            }
        }
    }

    private func addGoal() {
        guard !trimmedGoal.isEmpty else { return }
        goals.addGoal(trimmedGoal)
        newGoal = ""
    }

    // MARK: Suggested goals

    /// Goal suggestions from the shared plan, directly above the owner's own list. Each one is only
    /// a card: handing it to Nivo sends its first step to the chat, and nothing is saved to
    /// `GoalStore` unless the owner adds a goal of their own.
    private func suggestedGoalsSection(_ suggestions: [SuggestedGoal]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Tint.brandLinkText)
                        .accessibilityHidden(true)
                    Text("Suggested for you")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                        .accessibilityAddTraits(.isHeader)
                }
                Text("From your conversations and how you use Nivo.")
                    .font(.caption)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("tasks.suggested")

            VStack(spacing: 12) {
                ForEach(suggestions) { suggestion in
                    TasksSuggestedCard(suggestion: suggestion, profiles: profiles, canRun: canRun, run: run)
                }
            }
            .animation(.snappy(duration: 0.28), value: suggestions)
        }
    }
}

/// One goal as a card: its name and progress, every step with its tick and its bin, a field for the
/// next step, and the quiet way to let Nivo take the first one still open. Each card keeps its own
/// drafts, so a field in one card never shows what was typed in another.
private struct TasksGoalCard: View {
    var goal: Goal
    var goals: GoalStore
    var canRun: Bool
    var run: (String) -> Void

    @State private var newStep = ""
    @State private var nameDraft = ""
    @State private var renaming = false
    @State private var confirmingDelete = false

    private var trimmedStep: String { newStep.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var nextStep: GoalStep? { goal.steps.first { !$0.done } }
    private var percent: Int { Int((goal.progress * 100).rounded()) }

    var body: some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 12) {
                header
                progress
                if !goal.steps.isEmpty {
                    VStack(spacing: 2) {
                        ForEach(goal.steps) { step in
                            stepRow(step)
                        }
                    }
                }
                addStepRow
                if canRun, let step = nextStep {
                    letNivoRow(step)
                        .padding(.top, 2)
                }
            }
        }
        .accessibilityIdentifier("tasks.goal.\(goal.id.uuidString)")
        .alert("Rename Task", isPresented: $renaming) {
            TextField("Task name", text: $nameDraft)
            Button("Cancel", role: .cancel) {}
            Button("Save") { goals.rename(goal.id, to: nameDraft) }
                .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("Delete Task", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Task", role: .destructive) { goals.deleteGoal(goal.id) }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Name and progress

    private var header: some View {
        HStack(spacing: 8) {
            if goal.isComplete {
                Image(systemName: "checkmark.circle.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Tint.green)
                    .accessibilityHidden(true)
            }
            Text(verbatim: goal.title)
                .font(.headline)
                .foregroundStyle(goal.isComplete ? Color(.secondaryLabel) : Color(.label))
                .fixedSize(horizontal: false, vertical: true)
            if goal.isComplete {
                Text("Done")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Tint.greenInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Tint.greenSoft, in: .capsule)
                    .fixedSize()
            }
            Spacer(minLength: 8)
            Menu {
                Button("Rename Task") {
                    nameDraft = goal.title
                    renaming = true
                }
                Button("Delete Task", role: .destructive) { confirmingDelete = true }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .menuIndicator(.hidden)
            .accessibilityLabel(Text("More"))
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 6) {
            HomeProgressBar(value: goal.progress, tint: goal.isComplete ? Tint.green : Tint.brandLinkText)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: "\(goal.doneCount)/\(goal.steps.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                Text("steps")
                    .font(.caption)
                    .foregroundStyle(Color(.secondaryLabel))
                Spacer(minLength: 8)
                Text(verbatim: "\(percent)%")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(goal.isComplete ? Tint.greenInk : Color(.secondaryLabel))
            }
        }
    }

    // MARK: Steps

    private func stepRow(_ step: GoalStep) -> some View {
        HStack(spacing: 6) {
            Button {
                goals.toggleStep(step.id, in: goal.id)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: step.done ? "checkmark.circle.fill" : "circle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(step.done ? Tint.green : Color(.tertiaryLabel))
                        .accessibilityHidden(true)
                    Text(verbatim: step.title)
                        .font(.body)
                        .foregroundStyle(step.done ? Color(.secondaryLabel) : Color(.label))
                        .strikethrough(step.done, color: Color(.secondaryLabel))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("tasks.step.\(step.id.uuidString)")
            .accessibilityAddTraits(step.done ? .isSelected : [])

            Button {
                goals.deleteStep(step.id, in: goal.id)
            } label: {
                Image(systemName: "trash")
                    .font(.footnote)
                    .foregroundStyle(Color(.tertiaryLabel))
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Delete step"))
        }
    }

    private var addStepRow: some View {
        HStack(spacing: 8) {
            TextField("Add a step…", text: $newStep)
                .font(.subheadline)
                .submitLabel(.done)
                .onSubmit(addStep)
                .accessibilityIdentifier("tasks.addStep")
            Button(action: addStep) {
                Image(systemName: "plus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(trimmedStep.isEmpty ? Color(.tertiaryLabel) : Tint.brandLinkText)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(trimmedStep.isEmpty)
            .accessibilityLabel(Text("Add step"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .background(Color(.secondarySystemFill).opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func addStep() {
        guard !trimmedStep.isEmpty else { return }
        goals.addStep(trimmedStep, to: goal.id)
        newStep = ""
    }

    // MARK: Nivo takes the next step

    private func letNivoRow(_ step: GoalStep) -> some View {
        Button {
            run(AppLocalization.text(LocalizedStringResource("Let Nivo do the next step of my goal “\(goal.title)”: \(step.title)")))
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
                Text("Let Nivo do the next step")
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Tint.brandLinkText)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Tint.brandSoft, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tasks.letNivo.\(goal.id.uuidString)")
    }
}

/// One suggested goal as a card: the title, its small steps as quiet bullets, the line about why it
/// appeared when there is one, and the two choices — hand the first step to Nivo, or hide the card
/// for this owner. Nothing here touches `GoalStore`.
private struct TasksSuggestedCard: View {
    var suggestion: SuggestedGoal
    var profiles: InterestProfileStore
    var canRun: Bool
    var run: (String) -> Void

    /// The step a run starts with: the first one, or the goal itself when it has no steps yet.
    private var firstStep: String { suggestion.steps.first ?? suggestion.title }

    var body: some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: suggestion.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .fixedSize(horizontal: false, vertical: true)
                if !suggestion.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(suggestion.steps.prefix(4).enumerated()), id: \.offset) { _, step in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "circle.fill")
                                    .font(.system(size: 5))
                                    .foregroundStyle(Color(.tertiaryLabel))
                                    .accessibilityHidden(true)
                                Text(verbatim: step)
                                    .font(.subheadline)
                                    .foregroundStyle(Color(.secondaryLabel))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                if let why = suggestion.why, !why.isEmpty {
                    Text(verbatim: why)
                        .font(.footnote)
                        .foregroundStyle(Color(.tertiaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tasks.suggested.\(suggestion.id)")
    }

    private var actions: some View {
        HStack(spacing: 12) {
            HomePrimaryButton(title: "Let Nivo do it", symbol: "sparkles", enabled: canRun) {
                guard canRun else { return }
                run(firstStep)
            }
            .accessibilityIdentifier("tasks.suggested.run.\(suggestion.id)")
            Spacer(minLength: 8)
            Button {
                profiles.dismissSuggestion(id: suggestion.id)
            } label: {
                Text("Not for me")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(minHeight: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("tasks.suggested.dismiss.\(suggestion.id)")
        }
    }
}
