import SwiftUI

/// The Ideas page (Home › Ideas): Nivo's shipped capabilities said as everyday requests, with the ones
/// the owner kept. A card opens its idea's sheet, and the sheet's one button sends the sentence to Nivo.
struct IdeasPage: View {
    var ideas: IdeaStore = .shared
    var canRun: Bool
    var run: (String) -> Void
    /// The plan Nivo built for the page, and the engine that keeps it fresh.
    var profiles: InterestProfileStore = .shared
    var planEngine: PersonalPlanEngine = .shared
    /// True while Ideas is the page in front. The tab host keeps its pages mounted, so only the visible
    /// page asks the plan engine to build.
    var isActive = false

    @State private var filter: Filter = .all
    @State private var detail: IdeaItem?

    /// What the two chips choose between: every idea, or the ones kept with the bookmark.
    private enum Filter: Hashable {
        case all, saved
    }

    private var shown: [IdeaItem] {
        filter == .saved ? ideas.saved : HomeIdeas.all
    }

    /// The plan's idea ids resolved against the compiled catalog, in the plan's order; an id with no
    /// catalog idea is skipped. Empty while Saved is chosen and when there is nothing to suggest.
    private var suggestedIdeas: [IdeaItem] {
        guard filter == .all, let plan = profiles.visibleSuggestions() else { return [] }
        return plan.ideaIDs.compactMap { id in HomeIdeas.all.first { $0.id == id } }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Pick one, and Nivo does it on this iPhone.")
                    .font(.subheadline)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                if !suggestedIdeas.isEmpty {
                    suggestions
                }
                filters
                if filter == .saved && ideas.saved.isEmpty {
                    HomeEmptyCard(symbol: "bookmark", title: "No saved ideas",
                                  message: "Tap the bookmark on an idea to keep it here.")
                } else {
                    grid
                }
            }
            .padding(.horizontal, HomeMetrics.margin)
            .padding(.top, 12)
            .padding(.bottom, HomeMetrics.dockClearance)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background { HomeBackdrop(home: true, working: false) }
        .navigationTitle(AppLocalization.text(LocalizedStringResource("Ideas")))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $detail) { idea in
            IdeaDetailSheet(idea: idea, ideas: ideas, canRun: canRun, run: run)
        }
        .task(id: isActive) {
            guard isActive else { return }
            planEngine.ensureBuilt()
        }
    }

    // MARK: Suggestions

    /// What Nivo put together from the owner's own conversations, said as catalog ideas. Each row
    /// opens the same sheet as its card; the xmark hides that idea until the next plan.
    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 10) {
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
                .accessibilityIdentifier("ideas.suggested")
                Text("From your conversations and how you use Nivo.")
                    .font(.caption)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HomeCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(suggestedIdeas) { idea in
                        suggestionRow(idea)
                        if idea.id != suggestedIdeas.last?.id {
                            Divider()
                                .padding(.leading, 56)
                        }
                    }
                }
            }
        }
    }

    /// One suggested idea: a compact row in the shared card, with the quiet dismissal at its end.
    private func suggestionRow(_ idea: IdeaItem) -> some View {
        HStack(spacing: 6) {
            Button {
                detail = idea
            } label: {
                HStack(spacing: 10) {
                    IdeaIcon(idea: idea, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: AppLocalization.text(idea.title))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(.label))
                            .lineLimit(1)
                        Text(verbatim: AppLocalization.text(idea.summary))
                            .font(.footnote)
                            .foregroundStyle(Color(.secondaryLabel))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ideas.suggested.\(idea.id)")

            Button {
                profiles.dismissSuggestion(id: idea.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Not for me"))
            .accessibilityIdentifier("ideas.suggested.dismiss.\(idea.id)")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 9)
    }

    private var filters: some View {
        HStack(spacing: 8) {
            HomeChip("All", selected: filter == .all) { filter = .all }
                .accessibilityIdentifier("ideas.filter.all")
            HomeChip("Saved", selected: filter == .saved) { filter = .saved }
                .accessibilityIdentifier("ideas.filter.saved")
            Spacer(minLength: 0)
        }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: HomeMetrics.gap, alignment: .top)],
                  alignment: .leading, spacing: HomeMetrics.gap) {
            ForEach(shown) { idea in
                IdeaGridCard(idea: idea, saved: ideas.isSaved(idea),
                             open: { detail = idea },
                             toggle: { ideas.toggle(idea) })
            }
        }
    }
}

/// One idea in the grid: its icon, its name, a line about it, and the bookmark in the card's corner.
/// The whole card opens the idea; the bookmark only keeps it.
private struct IdeaGridCard: View {
    var idea: IdeaItem
    var saved: Bool
    var open: () -> Void
    var toggle: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: open) {
                HomeCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        IdeaIcon(idea: idea, size: 40)
                        Text(verbatim: AppLocalization.text(idea.title))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(.label))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(verbatim: AppLocalization.text(idea.summary))
                            .font(.footnote)
                            .foregroundStyle(Color(.secondaryLabel))
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ideas.card.\(idea.id)")

            Button(action: toggle) {
                Image(systemName: saved ? "bookmark.fill" : "bookmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(saved ? Tint.brandLinkText : Color(.secondaryLabel))
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
            .padding(.trailing, 8)
            .accessibilityLabel(saved ? Text("Remove from Saved") : Text("Save"))
            .accessibilityIdentifier("ideas.save.\(idea.id)")
        }
    }
}

/// An idea opened from Home or the Ideas page: its icon, what it does, the sentence Nivo would receive,
/// and the one tap that starts it. Saving is local; nothing runs until "Let Nivo do it".
struct IdeaDetailSheet: View {
    var idea: IdeaItem
    var ideas: IdeaStore
    var canRun: Bool
    var run: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    private var saved: Bool { ideas.isSaved(idea) }
    private var prompt: String { AppLocalization.text(idea.prompt) }
    private var sentence: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    promptCard
                    controls
                }
                .padding(.horizontal, HomeMetrics.margin)
                .padding(.top, 10)
                .padding(.bottom, 32)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background { HomeBackdrop(home: true, working: false) }
            .navigationTitle(Text(verbatim: AppLocalization.text(idea.title)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            IdeaIcon(idea: idea, size: 64)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: AppLocalization.text(idea.title))
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: AppLocalization.text(idea.summary))
                    .font(.subheadline)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The sentence the chat would receive, set apart from the page as a quotation.
    private var promptCard: some View {
        HomeCard {
            Text(verbatim: "“\(prompt)”")
                .font(.body)
                .foregroundStyle(Color(.label))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 15)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Tint.brandLinkText.opacity(0.5))
                        .frame(width: 3)
                }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HomeChip(saved ? "Saved" : "Save", symbol: saved ? "bookmark.fill" : "bookmark", selected: saved) {
                ideas.toggle(idea)
            }
            .accessibilityIdentifier("ideas.detail.save")
            if !canRun {
                Text("Nivo is running. Finish or stop the task first.")
                    .font(.caption)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer(minLength: 0)
                HomePrimaryButton(title: "Let Nivo do it", symbol: "arrow.up",
                                  enabled: canRun && !sentence.isEmpty) { start() }
                    .accessibilityIdentifier("ideas.detail.run")
            }
        }
    }

    private func start() {
        guard canRun, !sentence.isEmpty else { return }
        run(sentence)
        dismiss()
    }
}
