import SwiftUI

/// Home › Library: everything the owner kept, in one place. Saved ideas, starred conversations and
/// saved spaces stay apart by kind, and each card runs or opens exactly as it does on its own page.
struct LibraryPage: View {
    var ideas: IdeaStore = .shared
    var favorites: FavoriteSessions = .shared
    var spaces: SpaceStore = .shared
    var canRun: Bool
    var run: (String) -> Void
    var openSession: (String) -> Void

    @State private var filter: Filter = .ideas

    private enum Filter: Hashable {
        case ideas, chats, spaces
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("The ideas, conversations and spaces you kept.")
                        .font(.subheadline)
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        chip("Ideas", .ideas, identifier: "library.tab.ideas")
                        chip("Chats", .chats, identifier: "library.tab.chats")
                        chip("Spaces", .spaces, identifier: "library.tab.spaces")
                    }
                }
                switch filter {
                case .ideas: ideasList
                case .chats: chatsList
                case .spaces: spacesList
                }
                if !canRun { runningNote }
            }
            .padding(.horizontal, HomeMetrics.margin)
            .padding(.top, 10)
            .padding(.bottom, HomeMetrics.dockClearance)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background { HomeBackdrop(home: true, working: false) }
        .navigationTitle(AppLocalization.text(LocalizedStringResource("Library")))
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Filters

    private func chip(_ title: LocalizedStringKey, _ value: Filter, identifier: String) -> some View {
        HomeChip(title, selected: filter == value) { filter = value }
            .accessibilityIdentifier(identifier)
    }

    // MARK: Ideas

    private var ideasList: some View {
        VStack(spacing: HomeMetrics.gap) {
            if ideas.saved.isEmpty {
                HomeEmptyCard(symbol: "bookmark",
                              title: "No saved ideas",
                              message: "Save an idea on the Ideas page and it appears here.")
            } else {
                ForEach(ideas.saved) { idea in
                    ideaCard(idea)
                }
            }
        }
    }

    private func ideaCard(_ idea: IdeaItem) -> some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    IdeaIcon(idea: idea)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: AppLocalization.text(idea.title))
                            .font(.headline)
                            .foregroundStyle(Color(.label))
                        Text(verbatim: AppLocalization.text(idea.summary))
                            .font(.subheadline)
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        ideas.toggle(idea)
                    } label: {
                        Image(systemName: "bookmark.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Tint.brandLinkText)
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Remove from saved ideas"))
                }
                HStack {
                    Spacer(minLength: 0)
                    HomePrimaryButton(title: "Let Nivo do it", symbol: "sparkles", enabled: canRun) {
                        guard canRun else { return }
                        run(AppLocalization.text(idea.prompt))
                    }
                }
            }
        }
        .accessibilityIdentifier("library.idea.\(idea.id)")
    }

    // MARK: Chats

    private var chatsList: some View {
        VStack(spacing: HomeMetrics.gap) {
            if favorites.sessions.isEmpty {
                HomeEmptyCard(symbol: "star",
                              title: "No saved conversations",
                              message: "Star a conversation in the list and it appears here.")
            } else {
                ForEach(favorites.sessions) { session in
                    sessionRow(session)
                }
            }
        }
    }

    private func sessionRow(_ session: SavedSession) -> some View {
        Button { openSession(session.id) } label: {
            HomeCard(padding: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: session.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(.label))
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                        Text(verbatim: ChatTime.row(session.updated))
                            .font(.caption)
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                    Spacer(minLength: 8)
                    if let client = session.client {
                        AgentBadge(name: client, size: 22)
                    }
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.session.\(session.id)")
    }

    // MARK: Spaces

    private var spacesList: some View {
        VStack(spacing: HomeMetrics.gap) {
            if spaces.favorites.isEmpty {
                HomeEmptyCard(symbol: "square.grid.2x2",
                              title: "No saved spaces",
                              message: "Save a space on the Spaces page and it appears here.")
            } else {
                ForEach(spaces.favorites) { space in
                    spaceCard(space)
                }
            }
        }
    }

    private func spaceCard(_ space: HomeSpace) -> some View {
        HomeCard {
            HStack(alignment: .top, spacing: 12) {
                SpaceArt(kind: space.kind, size: 56, corner: 16)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: space.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(2)
                    Text(verbatim: space.prompt)
                        .font(.footnote)
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(2)
                    HomePrimaryButton(title: "Run", symbol: "play.fill", enabled: canRun) {
                        guard canRun else { return }
                        run(space.prompt)
                        spaces.markRun(space.id)
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier("library.space.\(space.id)")
    }

    // MARK: Running

    private var runningNote: some View {
        Text("Nivo is running. Finish or stop the task first.")
            .font(.footnote)
            .foregroundStyle(Color(.secondaryLabel))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 2)
    }
}
