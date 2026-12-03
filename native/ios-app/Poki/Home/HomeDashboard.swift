import PokiCore
import SwiftUI

/// Poki's Home page (Home › from the chat's top bar or the conversations): the greeting, one field to
/// say what Poki should do, the conversations still warm, the owner's goals, ideas and saved spaces,
/// and the way to Memory. Poki's own design throughout; the page borrows only its shape from Muse.
struct HomeDashboardView: View {
    @Environment(AppModel.self) private var model
    @Environment(ChatModel.self) private var chat
    var sessionStore: SessionStore = .shared
    var shortcutStore: HomeShortcutStore = .shared
    var goals: GoalStore = .shared
    var ideas: IdeaStore = .shared
    var spaces: SpaceStore = .shared
    var memory: MemoryLibrary = .shared
    /// Starts a task in the chat: a new conversation with this sentence, sent.
    var run: (String) -> Void
    /// Opens a conversation (Poki's chat or an outside agent's session).
    var openSession: (String) -> Void
    /// Shows every conversation (the drawer on iPhone); nil beside the list, where they are already there.
    var openSessions: (() -> Void)?
    /// Opens Settings, at Memory when `toMemory` is true.
    var openSettings: (Bool) -> Void

    @State private var prompt = ""
    @State private var detail: IdeaItem?
    @State private var greetedAt = Date.now
    @FocusState private var writing: Bool

    private var recent: [SavedSession] { Array(sessionStore.listed.prefix(6)) }
    private var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canRun: Bool { !chat.running && ChatModel.delegatedBusy == nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                promptCard
                if !recent.isEmpty { continueSection }
                tasksSection
                ideasSection
                spacesSection
                memoryRow
            }
            .padding(.top, 10)
            .padding(.bottom, HomeMetrics.dockClearance)
        }
        .scrollDismissesKeyboard(.interactively)
        .background { HomeBackdrop(home: true, working: false) }
        .navigationTitle(AppLocalization.text(LocalizedStringResource("Home")))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: sessionStore.sessions.count) {
            shortcutStore.refreshInBackground(sessions: sessionStore.sessions, routines: { RoutineStore.shared.routines })
        }
        // The owner's habits and the recent tape, on this iPhone (at most every half hour).
        .task { await SensesSuggestions.shared.refresh() }
        .onChange(of: AppLocalization.language) {
            shortcutStore.refreshInBackground(sessions: sessionStore.sessions, routines: { RoutineStore.shared.routines })
        }
        .sheet(item: $detail) { idea in
            IdeaDetailSheet(idea: idea, ideas: ideas, canRun: canRun) { text in
                detail = nil
                run(text)
            }
        }
        .accessibilityIdentifier("home.page")
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 10) {
            HStack {
                Spacer(minLength: 0)
                Button { openSettings(false) } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(model.sessionOn ? Tint.green : Tint.amber)
                            .frame(width: 7, height: 7)
                        Text(verbatim: model.sessionOn
                             ? AppLocalization.text(LocalizedStringResource("Poki is on"))
                             : AppLocalization.text(LocalizedStringResource("Poki is off")))
                            .font(.caption.weight(.semibold))
                        if ModelKeys.hasUsableKey {
                            Text(verbatim: "·").font(.caption).foregroundStyle(Color(.tertiaryLabel))
                            Text(verbatim: ModelKeys.selectedModelName)
                                .font(.caption)
                                .foregroundStyle(Color(.secondaryLabel))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(Color(.label))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 30)
                    .background(.regularMaterial, in: .capsule)
                    .overlay(Capsule().strokeBorder(Tint.line.opacity(0.7), lineWidth: 0.5))
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.status")
            }
            .padding(.horizontal, HomeMetrics.margin)

            Image("PokiIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 46 * 0.225, style: .continuous))
                .accessibilityHidden(true)

            HomeGreetingView(date: greetedAt)
            Text("Turn a small idea into something Poki can do on this iPhone.")
                .font(.subheadline)
                .foregroundStyle(Color(.secondaryLabel))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity)
        .onAppear { greetedAt = .now }
    }

    // MARK: The prompt

    private var promptCard: some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Tint.blueText)
                        .padding(.top, 3)
                    TextField("What should Poki do on this iPhone?", text: $prompt, axis: .vertical)
                        .font(.body)
                        .lineLimit(1...4)
                        .focused($writing)
                        .submitLabel(.send)
                        .onSubmit(send)
                        .accessibilityIdentifier("home.prompt")
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions, id: \.id) { suggestion in
                            HomeChip(text: suggestion.title, symbol: suggestion.symbol) {
                                prompt = suggestion.prompt
                                writing = true
                            }
                            .accessibilityIdentifier("home.shortcut.\(suggestion.id)")
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                // The row scrolls inside the card's padding; the fade says there is more to the right,
                // and keeps a chip from ending in a hard cut at the card's edge.
                .frame(maxWidth: .infinity, alignment: .leading)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.9),
                        .init(color: .clear, location: 1),
                    ], startPoint: .leading, endPoint: .trailing)
                }
                HStack {
                    if chat.running {
                        Text("Poki is running. Finish or stop the task first.")
                            .font(.caption)
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                    Spacer(minLength: 8)
                    HomePrimaryButton(title: "Let Poki do it", symbol: "arrow.up", enabled: canRun && !trimmedPrompt.isEmpty, action: send)
                        .accessibilityIdentifier("home.prompt.send")
                }
            }
        }
        .padding(.horizontal, HomeMetrics.margin)
    }

    private struct Suggestion: Identifiable {
        var id: String
        var title: String
        var symbol: String?
        var prompt: String
    }

    /// The chat's own learned quick actions first; the shipped ideas when there are none yet.
    private var suggestions: [Suggestion] {
        let learned = shortcutStore.shortcuts.prefix(4).map {
            Suggestion(id: $0.id, title: $0.text, symbol: nil, prompt: $0.prompt)
        }
        if !learned.isEmpty { return Array(learned) }
        return HomeIdeas.all.prefix(4).map {
            Suggestion(id: $0.id, title: AppLocalization.text($0.title), symbol: $0.symbol, prompt: AppLocalization.text($0.prompt))
        }
    }

    private func send() {
        guard canRun, !trimmedPrompt.isEmpty else { return }
        let text = trimmedPrompt
        prompt = ""
        writing = false
        run(text)
    }

    // MARK: Continue

    private var continueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HomeSectionHeader(title: "Continue", actionTitle: openSessions == nil ? nil : "All", action: openSessions)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(recent) { session in
                        Button { openSession(session.id) } label: { ContinueCard(session: session) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("home.continue.\(session.id)")
                    }
                }
                .padding(.horizontal, HomeMetrics.margin)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .accessibilityIdentifier("home.continue")
    }

    // MARK: Tasks

    private var tasksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Tasks", route: .tasks, identifier: "home.tasks")
            VStack(spacing: 10) {
                ForEach(goals.ordered.prefix(2)) { goal in
                    NavigationLink(value: HomeRoute.tasks) {
                        GoalCard(goal: goal)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.goal.\(goal.id)")
                }
                if goals.goals.isEmpty {
                    NavigationLink(value: HomeRoute.tasks) {
                        HomeCard(padding: 14) {
                            HStack(spacing: 12) {
                                SettingsIcon(symbol: "checklist")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Make a goal").font(.subheadline.weight(.semibold))
                                    Text("Break it into small steps Poki can help with.")
                                        .font(.footnote).foregroundStyle(Color(.secondaryLabel))
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, HomeMetrics.margin)
        }
    }

    // MARK: Ideas

    private var ideasSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Ideas", route: .ideas, identifier: "home.ideas")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(HomeIdeas.all.prefix(6)) { idea in
                        Button { detail = idea } label: { IdeaCard(idea: idea, compact: true) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("home.dashboard.\(idea.id)")
                    }
                }
                .padding(.horizontal, HomeMetrics.margin)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    // MARK: Spaces

    private var spacesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Spaces", route: .spaces, identifier: "home.spaces")
            if spaces.spaces.isEmpty {
                NavigationLink(value: HomeRoute.spaces) {
                    HomeCard(padding: 14) {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "square.grid.2x2")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Make a space from one sentence").font(.subheadline.weight(.semibold))
                                Text("A task kept ready, run again in a tap.")
                                    .font(.footnote).foregroundStyle(Color(.secondaryLabel))
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, HomeMetrics.margin)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(spaces.ordered.prefix(4)) { space in
                            Button {
                                run(space.prompt)
                                spaces.markRun(space.id)
                            } label: {
                                SpaceMiniCard(space: space)
                            }
                            .buttonStyle(.plain)
                            .disabled(!canRun)
                            .accessibilityIdentifier("home.space.\(space.id)")
                        }
                    }
                    .padding(.horizontal, HomeMetrics.margin)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    // MARK: Memory

    private var memoryRow: some View {
        Button { openSettings(true) } label: {
            HomeCard(padding: 14) {
                HStack(spacing: 12) {
                    SettingsIcon(symbol: "brain")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Memory").font(.subheadline.weight(.semibold))
                        Text("\(memory.items.count) things Poki remembers")
                            .font(.footnote).foregroundStyle(Color(.secondaryLabel))
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, HomeMetrics.margin)
        .accessibilityIdentifier("home.memory")
    }

    // MARK: Pieces

    private func sectionHeader(_ title: LocalizedStringKey, route: HomeRoute, identifier: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            NavigationLink(value: route) {
                HStack(spacing: 2) {
                    Text("All")
                    Image(systemName: "chevron.right").font(.caption.weight(.bold))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Tint.blueText)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, HomeMetrics.margin)
    }
}

/// A conversation still warm: what it was, who it was with, and when.
struct ContinueCard: View {
    var session: SavedSession

    var body: some View {
        HomeCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: Self.symbol(session.kind))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Tint.blueText)
                    Text(verbatim: Self.word(session))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let client = session.client { AgentBadge(name: client, size: 20) }
                }
                Text(verbatim: session.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: ChatTime.row(session.updated))
                    .font(.caption)
                    .foregroundStyle(Color(.secondaryLabel))
            }
        }
        .frame(width: 200)
    }

    static func symbol(_ kind: SavedSession.Kind) -> String {
        switch kind {
        case .poki: "sparkles"
        case .agent: "point.3.connected.trianglepath.dotted"
        case .handoff: "arrow.right.circle"
        case .voice: "waveform"
        }
    }

    static func word(_ session: SavedSession) -> String {
        switch session.kind {
        case .poki: AppLocalization.text(LocalizedStringResource("With Poki"))
        case .agent: session.client ?? AppLocalization.text(LocalizedStringResource("An outside session"))
        case .handoff: AppLocalization.text(LocalizedStringResource("Handed to Poki"))
        case .voice: AppLocalization.text(LocalizedStringResource("Voice"))
        }
    }
}

/// A goal as Home shows it: its title, its progress and the steps left.
struct GoalCard: View {
    var goal: Goal

    var body: some View {
        HomeCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: goal.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if goal.isComplete {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Tint.green)
                    }
                }
                HomeProgressBar(value: goal.progress, tint: goal.isComplete ? Tint.green : Tint.blue)
                HStack {
                    Text(verbatim: "\(goal.doneCount)/\(goal.steps.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                    Text("steps")
                        .font(.caption)
                        .foregroundStyle(Color(.secondaryLabel))
                    Spacer()
                }
            }
        }
    }
}

/// An idea as a card: its icon, name and one line. `compact` is the dashboard's narrow column.
struct IdeaCard: View {
    var idea: IdeaItem
    var compact = false

    var body: some View {
        HomeCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                IdeaIcon(idea: idea, size: compact ? 36 : 44)
                Text(verbatim: AppLocalization.text(idea.title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(verbatim: AppLocalization.text(idea.summary))
                    .font(.footnote)
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(compact ? 2 : 3)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: compact ? 190 : nil)
    }
}

/// A space as a small card on Home: its picture, name and the tap to run it.
struct SpaceMiniCard: View {
    var space: HomeSpace

    var body: some View {
        HomeCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                SpaceArt(kind: space.kind, size: 56, corner: 16)
                Text(verbatim: space.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    Image(systemName: "play.fill").font(.caption2.weight(.semibold))
                    Text("Run").font(.caption.weight(.semibold))
                }
                .foregroundStyle(Tint.blueText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 170)
    }
}
