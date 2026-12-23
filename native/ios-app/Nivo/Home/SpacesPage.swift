import SwiftUI

/// Home › Spaces: one sentence, kept ready to run again. A space is not a program Nivo builds; it is a
/// request written once, sent into the chat exactly as it was saved, whenever the owner taps Run.
struct SpacesPage: View {
    var spaces: SpaceStore = .shared
    var canRun: Bool
    var run: (String) -> Void
    /// The profile the suggestions come from and the engine that builds them. The page only reads a
    /// plan; showing a card writes nothing and runs nothing.
    var profiles: InterestProfileStore = .shared
    var planEngine: PersonalPlanEngine = .shared
    /// True while Spaces is the page in front. The tab host keeps its pages mounted, so the page only
    /// asks for a plan build when it is actually shown.
    var isActive = false

    @State private var prompt = ""
    @State private var filter: Filter = .all
    @State private var editing: HomeSpace?
    @State private var confirmDelete: UUID?

    private enum Filter { case all, saved }

    private var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// What the chosen filter shows: every space, or only the saved ones, in Home's order.
    private var shown: [HomeSpace] { filter == .all ? spaces.ordered : spaces.favorites }

    /// The space suggestions worth showing now: at most three, none dismissed or expired.
    private var suggestedSpaces: [SuggestedSpace] {
        Array((profiles.visibleSuggestions()?.spaces ?? []).prefix(SuggestedPlan.limit))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("One sentence, kept ready. A space runs it again in a tap.")
                    .font(.subheadline)
                    .foregroundStyle(Color(.secondaryLabel))
                    .padding(.horizontal, HomeMetrics.margin)

                createCard
                    .padding(.horizontal, HomeMetrics.margin)

                if !suggestedSpaces.isEmpty {
                    suggestions
                }

                HomeChipRow {
                    HomeChip("All", selected: filter == .all) { filter = .all }
                        .accessibilityIdentifier("spaces.filter.all")
                    HomeChip("Saved", selected: filter == .saved) { filter = .saved }
                        .accessibilityIdentifier("spaces.filter.saved")
                }

                if spaces.spaces.isEmpty {
                    HomeEmptyCard(symbol: "square.grid.2x2", title: "No spaces yet",
                                  message: "Turn a sentence you repeat into a space, then run it whenever you need it.")
                        .padding(.horizontal, HomeMetrics.margin)
                } else if shown.isEmpty {
                    HomeEmptyCard(symbol: "bookmark", title: "No saved spaces",
                                  message: "Save a space from its menu and it waits here.")
                        .padding(.horizontal, HomeMetrics.margin)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(shown) { space in card(space) }
                    }
                    .padding(.horizontal, HomeMetrics.margin)
                }

                if !canRun {
                    Text("Nivo is running. Finish or stop the task first.")
                        .font(.caption)
                        .foregroundStyle(Color(.secondaryLabel))
                        .padding(.horizontal, HomeMetrics.margin)
                }
            }
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
            .padding(.bottom, HomeMetrics.dockClearance)
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: isActive) {
            // Built ahead as a hidden tab; only the page in front starts a plan build.
            guard isActive else { return }
            planEngine.ensureBuilt()
        }
        .background { HomeBackdrop(home: true, working: false) }
        .navigationTitle(AppLocalization.text(LocalizedStringResource("Spaces")))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { space in
            SpaceEditor(space: space, spaces: spaces)
        }
        .confirmationDialog(
            "Delete this space?",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            titleVisibility: .visible,
            presenting: confirmDelete
        ) { id in
            Button("Delete", role: .destructive) {
                spaces.delete(id)
                confirmDelete = nil
            }
        } message: { _ in
            Text("The sentence is removed. Nothing else changes.")
        }
        .accessibilityIdentifier("spaces.page")
    }

    // MARK: Making a space

    private var createCard: some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "square.grid.2x2")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Tint.brandLinkText)
                        .padding(.top, 3)
                    TextField("What should this space do?", text: $prompt, axis: .vertical)
                        .font(.body)
                        .lineLimit(1...4)
                        .accessibilityIdentifier("spaces.newPrompt")
                }
                HStack {
                    Spacer(minLength: 8)
                    HomePrimaryButton(title: "Make a Space", symbol: "plus", enabled: !trimmedPrompt.isEmpty) {
                        makeSpace()
                    }
                    .accessibilityIdentifier("spaces.create")
                }
            }
        }
    }

    private func makeSpace() {
        guard !trimmedPrompt.isEmpty else { return }
        spaces.create(trimmedPrompt)
        prompt = ""
    }

    // MARK: Suggestions

    /// Cards Nivo proposes from the owner's conversations. They only appear: running or keeping one
    /// is a tap, and a suggestion is written nowhere until then.
    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("Suggested for you")
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(Color(.secondaryLabel))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("spaces.suggested")
                Text("From your conversations and how you use Nivo.")
                    .font(.caption)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, HomeMetrics.margin)

            LazyVStack(spacing: 12) {
                ForEach(suggestedSpaces) { space in
                    suggestionCard(space)
                }
            }
            .padding(.horizontal, HomeMetrics.margin)
        }
    }

    private func suggestionCard(_ space: SuggestedSpace) -> some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: space.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(2)
                Text(verbatim: space.prompt)
                    .font(.subheadline)
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if let why = space.why, !why.isEmpty {
                    Text(verbatim: why)
                        .font(.caption)
                        .foregroundStyle(Color(.tertiaryLabel))
                        .lineLimit(2)
                }
                suggestionActions(space)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("spaces.suggested.\(space.id)")
    }

    private func suggestionActions(_ space: SuggestedSpace) -> some View {
        HStack(spacing: 10) {
            HomePrimaryButton(title: "Run", symbol: "play.fill", enabled: canRun) {
                runSuggestion(space)
            }
            .accessibilityIdentifier("spaces.suggested.run.\(space.id)")

            Button {
                saveSuggestion(space)
            } label: {
                Text("Save")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Tint.brandLinkText)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .overlay { Capsule().strokeBorder(Tint.brandLinkText.opacity(0.45), lineWidth: 1) }
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("spaces.suggested.save.\(space.id)")

            Spacer(minLength: 8)

            Button {
                profiles.dismissSuggestion(id: space.id)
            } label: {
                Text("Not for me")
                    .font(.footnote)
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                    .frame(minHeight: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("spaces.suggested.dismiss.\(space.id)")
        }
    }

    private func runSuggestion(_ space: SuggestedSpace) {
        guard canRun else { return }
        run(space.prompt)
    }

    /// Keeps the sentence as a space, then hides the card so the kept copy is not suggested again.
    private func saveSuggestion(_ space: SuggestedSpace) {
        spaces.create(space.prompt)
        profiles.dismissSuggestion(id: space.id)
    }

    // MARK: One space

    private func card(_ space: HomeSpace) -> some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    SpaceArt(kind: space.kind, size: 64, corner: 18)
                    words(space)
                }
                HStack(spacing: 10) {
                    meta(space)
                    Spacer(minLength: 8)
                    runButton(space)
                    menu(space)
                }
            }
        }
        .accessibilityIdentifier("spaces.card.\(space.id.uuidString)")
    }

    private func words(_ space: HomeSpace) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: space.title)
                .font(.headline)
                .foregroundStyle(Color(.label))
                .lineLimit(2)
            Text(verbatim: space.prompt)
                .font(.footnote)
                .foregroundStyle(Color(.secondaryLabel))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// When it last ran and how often, on the row that also carries the Run button.
    private func meta(_ space: HomeSpace) -> some View {
        HStack(spacing: 4) {
            if let lastRun = space.lastRun {
                Text("Last run \(HomeRelative.text(lastRun))")
            } else {
                Text("Not run yet")
            }
            Text(verbatim: "·")
            Text("\(space.runs) runs")
        }
        .font(.caption)
        .foregroundStyle(Color(.secondaryLabel))
        .lineLimit(1)
    }

    private func runButton(_ space: HomeSpace) -> some View {
        HomePrimaryButton(title: "Run", symbol: "play.fill", enabled: canRun) {
            runSpace(space)
        }
        .accessibilityIdentifier("spaces.run.\(space.id.uuidString)")
    }

    private func runSpace(_ space: HomeSpace) {
        guard canRun else { return }
        run(space.prompt)
        spaces.markRun(space.id)
    }

    private func menu(_ space: HomeSpace) -> some View {
        Menu {
            if space.favorite {
                Button { spaces.toggleFavorite(space.id) } label: {
                    Label("Remove from Saved", systemImage: "bookmark.slash")
                }
            } else {
                Button { spaces.toggleFavorite(space.id) } label: {
                    Label("Save", systemImage: "bookmark")
                }
            }
            Button { editing = space } label: {
                Label("Edit", systemImage: "pencil")
            }
            Divider()
            Button(role: .destructive) { confirmDelete = space.id } label: {
                Label("Delete", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(.secondaryLabel))
                .frame(width: 32, height: 32)
                .background(Color(.tertiarySystemFill), in: .circle)
                .contentShape(.circle)
        }
        .accessibilityLabel(Text("More"))
        .accessibilityIdentifier("spaces.menu.\(space.id.uuidString)")
    }
}

/// Home › Spaces › Edit: the space's name and its one sentence, with the card's picture following the
/// sentence as it is written.
private struct SpaceEditor: View {
    var space: HomeSpace
    var spaces: SpaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var prompt: String

    init(space: HomeSpace, spaces: SpaceStore) {
        self.space = space
        self.spaces = spaces
        _title = State(initialValue: space.title)
        _prompt = State(initialValue: space.prompt)
    }

    private var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        SpaceArt(kind: SpaceKind.detect(prompt), size: 64, corner: 18)
                        Text("The picture follows the sentence.")
                            .font(.footnote)
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                    .padding(.horizontal, HomeMetrics.margin)

                    HomeCard {
                        VStack(alignment: .leading, spacing: 12) {
                            TextField("Name", text: $title)
                                .font(.body.weight(.semibold))
                                .accessibilityIdentifier("spaces.edit.title")
                            Divider()
                            TextField("What should this space do?", text: $prompt, axis: .vertical)
                                .font(.body)
                                .lineLimit(3...12)
                                .accessibilityIdentifier("spaces.edit.prompt")
                        }
                    }
                    .padding(.horizontal, HomeMetrics.margin)
                }
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
            .background { HomeBackdrop(home: true, working: false) }
            .navigationTitle(AppLocalization.text(LocalizedStringResource("Edit Space")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(trimmedPrompt.isEmpty)
                        .accessibilityIdentifier("spaces.edit.save")
                }
            }
        }
    }

    private func save() {
        guard !trimmedPrompt.isEmpty else { return }
        spaces.update(space.id, title: title, prompt: prompt)
        dismiss()
    }
}
