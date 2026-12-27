//
//  SessionsView.swift
//  Nivo
//
//  The conversations list began as GetStream/swiftui-iMessage-clone's channel list (commit df114b4,
//  iMessageClone/ChannelList, by Stefan Blos; the repository has no licence file). For ESP-326 it is a
//  system List: the rows, their swipe actions and their separators are the system's own.
//

import SwiftUI
import UIKit

/// The conversations, in the drawer under the chat (iPhone) and beside it (iPad): Nivo's name on
/// top, then one line per conversation, the newest first, and floating over the list the button for a
/// new conversation and the way into Settings.
struct SessionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(ChatModel.self) private var chat
    var openChat: () -> Void
    var openSession: (String) -> Void
    var openPage: (HomeRoute) -> Void = { _ in }
    var openConnectors: () -> Void = {}
    var openHub: () -> Void = {}
    var createSpace: () -> Void = {}
    var openSearch: () -> Void = {}
    var activePage: HomeRoute = .chat
    var favorites: FavoriteSessions = .shared
    var spaceStore: SpaceStore = .shared
    @State private var renaming: SavedSession?
    @State private var newName = ""
    @Environment(\.inThreadsDrawer) private var inDrawer
    @Environment(\.drawerSliding) private var sliding
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title) private var headerIcon = 32.0
    var controlSize = CompactControlMetrics()
    var sessionStore: SessionStore = .shared

    private var store: SessionStore { sessionStore }
    private var sampleHome: String? { UserDefaults.standard.string(forKey: "nivoHome") }

    var body: some View {
        let channels = shown.filter { $0.role == .channel }
        let sideChats = shown
            .filter { !$0.isMain && $0.role != .channel }
            .sorted { a, b in
                if a.isPinned != b.isPinned { return a.isPinned }
                if a.live != b.live { return a.live }
                return a.updated > b.updated
            }
        List {
            // Section 1: 选项卡 (Muse-style primary navigation tabs)
            sectionHeading("Tabs")
            navRow("Main Chat", symbol: "bubble.left", active: activePage == .chat && chat.sessionID == SessionStore.mainID) {
                guard !sliding else { return }
                let main = store.mainSession()
                if !chat.running, chat.sessionID != main.id, sampleHome == nil { chat.restore(main) }
                openChat()
            }
            .accessibilityIdentifier("sidebar.mainChat")
            navRow("Feed", symbol: "newspaper", active: activePage == .feed) {
                guard !sliding else { return }
                openPage(.feed)
            }
            .accessibilityIdentifier("sidebar.feed")
            navRow("Ideas", symbol: "lightbulb", active: activePage == .ideas) {
                guard !sliding else { return }
                openPage(.ideas)
            }
            .accessibilityIdentifier("sidebar.ideas")
            navRow("Goals", symbol: "checkmark.square", active: activePage == .tasks) {
                guard !sliding else { return }
                openPage(.tasks)
            }
            .accessibilityIdentifier("sidebar.tasks")
            navRow("\(AvatarProfileStore.shared.effectiveName) Connected", symbol: "person.2.wave.2", active: false) {
                guard !sliding else { return }
                openHub()
            }
            .accessibilityIdentifier("sidebar.hub")

            sidebarDivider

            // Section 2: 更多 (Library, Connectors, user Spaces, Create Space)
            sectionHeading("More")
            navRow("Library", symbol: "square.grid.2x2", active: activePage == .library) {
                guard !sliding else { return }
                openPage(.library)
            }
            .accessibilityIdentifier("sidebar.library")
            navRow("Connectors", symbol: "powerplug", active: false) {
                guard !sliding else { return }
                openConnectors()
            }
            .accessibilityIdentifier("sidebar.connectors")
            ForEach(spaceStore.ordered) { space in
                Button {
                    guard !sliding else { return }
                    openPage(.spaces)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: space.kind.symbol)
                            .font(.body.weight(.medium))
                            .frame(width: 24)
                            .foregroundStyle(space.kind.colors.first ?? Tint.brandLinkText)
                        Text(verbatim: space.title)
                            .font(.body)
                            .foregroundStyle(Color(.label))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 1, trailing: 12))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            navRow("Create Space", symbol: "plus.square", active: false) {
                guard !sliding else { return }
                createSpace()
            }
            .accessibilityIdentifier("sidebar.createSpace")

            sidebarDivider

            // Section 3: 频道 (External messaging channels)
            sectionHeading("Channels")
            if channels.isEmpty {
                Text("No channels connected")
                    .font(.caption)
                    .foregroundStyle(Color(.tertiaryLabel))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(channels) { channel in
                    row(channel)
                        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }

            sidebarDivider

            // Section 4: 旁聊 (Side chats, pinned first)
            sectionHeading("Side Chats")
            ForEach(sideChats) { session in
                row(session)
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            if sideChats.isEmpty { empty }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        // No scroll bar: the drawer's list lies under the chat, and a drag that slid the drawer and
        // scrolled the list left its bar showing on the chat.
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaInset(edge: .bottom, spacing: 0) { controls }
        .background(Tint.sidebar.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .alert("Rename Session", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") {
                if let session = renaming { store.rename(session.id, to: newName) }
                renaming = nil
            }
        }
    }

    private func sectionHeading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.allo(.footnote, .medium))
            .foregroundStyle(Tint.sidebarHeading)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .accessibilityAddTraits(.isHeader)
    }

    private var sidebarDivider: some View {
        Divider()
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private func navRow(_ title: LocalizedStringKey, symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.body.weight(active ? .semibold : .regular))
                    .frame(width: 24)
                    .foregroundStyle(Color(.label))
                Text(title)
                    .font(.body.weight(active ? .semibold : .regular))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                Capsule(style: .continuous)
                    .fill(active ? Tint.sidebarSelected : Color.clear)
            )
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 1, trailing: 12))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(verbatim: AvatarProfileStore.shared.effectiveName)
                .font(Prominent.font(size: 30, relativeTo: .title, .bold))
                .foregroundStyle(Color(.label))
                .accessibilityAddTraits(.isHeader)
            Spacer()
        }
        .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 8)
        .background(Tint.sidebar)
    }

    /// Muse-style floating bottom bar: Settings circle (left), Search pill (center), Compose circle (right).
    private var controls: some View {
        HStack(spacing: 10) {
            SettingsEntryButton()
                .fixedSize()
            Button {
                guard !sliding else { return }
                openSearch()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.medium))
                    Text("Search")
                        .font(.allo(.body, .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color(.secondaryLabel))
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: controlSize.side)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassSurface(in: Capsule(), interactive: true)
            .accessibilityLabel(Text("Search"))
            .accessibilityIdentifier("threads.search")
            Button {
                guard !sliding else { return }
                if !chat.running { chat.newConversation() }
                openChat()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.body.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: controlSize.side, height: controlSize.side)
                    .foregroundStyle(Color(.label))
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassSurface(in: Circle(), interactive: true)
            .opacity(chat.running ? 0.5 : 1)
            .disabled(chat.running)
            .accessibilityLabel(Text("New Conversation"))
            .accessibilityIdentifier("threads.newChat")
            .accessibilityShowsLargeContentViewer {
                Label("New Conversation", systemImage: "square.and.pencil")
            }
        }
        .glassGroup(spacing: 8)
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 4)
        .background {
            // Keep large text and status marks from showing through the floating controls.
            if typeSize.isAccessibilitySize { Tint.sidebar.ignoresSafeArea(edges: .bottom) }
        }
    }

    private func heading(_ day: Day) -> some View {
        Text(day.title).font(.allo(.footnote, .medium)).foregroundStyle(Tint.sidebarHeading)
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 6)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .accessibilityAddTraits(.isHeader)
    }

    /// The conversation on screen in the chat, marked as the selected row.
    private func current(_ session: SavedSession) -> Bool {
        session.kind == .nivo && session.id == chat.sessionID && sampleHome == nil
    }

    /// The row's own ground, the drawer's colour (the selected row's soft blue over it): a long press
    /// lifts a clean card, not the row's words over a grey shadow.
    private func ground(_ session: SavedSession) -> some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Tint.sidebar)
            .overlay { if current(session) { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Tint.sidebarSelected) } }
    }

    /// The app it worked in: for the chat's own task under way, the app it is in now.
    private func app(_ session: SavedSession) -> String? {
        if session.live, session.id == chat.sessionID, let now = chat.taskApp, !now.isEmpty { return now }
        return session.app
    }


    /// What its last run ended in, when that was not well: failed or stopped. Nothing for a conversation
    /// still running, one that finished, or one that has not run.
    private func lastRunProblem(_ session: SavedSession) -> SavedSession.Outcome? {
        guard !session.live, let outcome = session.outcome, outcome != .done else { return nil }
        return outcome
    }

    /// One conversation: its app's small icon and its name, an amber dot at the end while a step waits for
    /// you, or else a quiet mark when its last run failed or was stopped. Your turn comes first: it is the
    /// one thing in the list to act on.
    private func row(_ session: SavedSession) -> some View {
        let needs = needsYou(session)
        let trouble = needs ? nil : lastRunProblem(session)
        let app = app(session)
        return Button { open(session) } label: {
            HStack(spacing: 12) {
                ConversationTitle(session: session, app: app)
                Spacer(minLength: 8)
                if needs { Circle().fill(Tint.amber).frame(width: 8, height: 8).accessibilityHidden(true) }
                else if let trouble {
                    Image(systemName: trouble == .failed ? "exclamationmark.circle.fill" : "pause.circle.fill")
                        .font(.allo(.subheadline)).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(trouble == .failed ? Tint.red : Color.secondary)
                        .accessibilityHidden(true)
                } else if session.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(Color(.tertiaryLabel))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 48)
            .background(ground(session))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // A long press lifts the row's own rounded shape, not the list's whole width, so the lifted row
        // and its menu stay inside the drawer rather than over the chat beside it.
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        // The icon says which app the conversation worked in; VoiceOver says its name, as the iPhone names it.
        .accessibilityValue(Text(verbatim: [AppName.display(app), needs ? AppLocalization.text(LocalizedStringResource("Needs your attention")) : nil,
                                                         trouble.map {
                                                             switch $0 {
                                                             case .failed: AppLocalization.text(LocalizedStringResource("Failed"))
                                                             case .interrupted: AppLocalization.text(LocalizedStringResource("Task interrupted"))
                                                             default: AppLocalization.text(LocalizedStringResource("Stopped"))
                                                             }
                                                         }]
            .compactMap { $0 }.joined(separator: ", ")))
        // In the drawer a sideways drag closes it, so Rename, Archive and Delete are only in the menu there.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !inDrawer {
                if !session.live, sampleHome == nil {
                    Button("Delete", systemImage: "trash", role: .destructive) { store.delete(session.id) }
                }
                if !session.live, sampleHome == nil {
                    Button("Archive", systemImage: "archivebox") { store.archive(session.id) }.tint(Tint.blue)
                }
                Button("Rename", systemImage: "pencil") { startRename(session) }
            }
        }
        // Keeping a conversation is a leading swipe where the list stands on its own (iPad); in the
        // drawer the same action is in the menu, where the drawer's own edge drag cannot hide it.
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !inDrawer, sampleHome == nil {
                let saved = favorites.isFavorite(session.id)
                Button(saved ? "Remove from Saved" : "Save", systemImage: saved ? "star.slash" : "star") {
                    favorites.toggle(session.id)
                }
                .tint(Tint.amber)
            }
        }
        .contextMenu {
            let saved = favorites.isFavorite(session.id)
            if !session.isMain {
                Button(session.isPinned ? "Unpin" : "Pin", systemImage: session.isPinned ? "pin.slash" : "pin") {
                    store.togglePin(session.id)
                }
            }
            Button(saved ? "Remove from Saved" : "Save", systemImage: saved ? "star.slash" : "star") {
                favorites.toggle(session.id)
            }
            Button("Rename", systemImage: "pencil") { startRename(session) }
            if !session.live, sampleHome == nil {
                Button("Archive", systemImage: "archivebox") { store.archive(session.id) }
                Button("Delete", systemImage: "trash", role: .destructive) { store.delete(session.id) }
            }
        }
    }

    private var empty: some View {
        ContentUnavailableView("No Conversations Yet", systemImage: "bubble.left.and.bubble.right")
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private var shown: [SavedSession] {
        if sampleHome == "paused" { return [] }
        return sampleHome == "sessions" ? Self.sampleSessions : store.listed
    }

    /// When a conversation last moved, for the faint headings between the days.
    enum Day: CaseIterable {
        case today, yesterday, earlier

        var title: String {
            switch self {
            case .today: AppLocalization.text(LocalizedStringResource("Today"))
            case .yesterday: AppLocalization.text(LocalizedStringResource("Yesterday"))
            case .earlier: AppLocalization.text(LocalizedStringResource("Earlier"))
            }
        }

        static func of(_ session: SavedSession) -> Day {
            let calendar = Calendar.current
            if session.live || calendar.isDateInToday(session.updated) { return .today }
            return calendar.isDateInYesterday(session.updated) ? .yesterday : .earlier
        }
    }

    /// The conversations by day, each day keeping the store's order.
    private var grouped: [(day: Day, sessions: [SavedSession])] {
        let all = shown
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart
        var today: [SavedSession] = []
        var yesterday: [SavedSession] = []
        var earlier: [SavedSession] = []
        for session in all {
            if session.live || session.updated >= todayStart {
                today.append(session)
            } else if session.updated >= yesterdayStart {
                yesterday.append(session)
            } else {
                earlier.append(session)
            }
        }
        return [(.today, today), (.yesterday, yesterday), (.earlier, earlier)].compactMap { $0.1.isEmpty ? nil : $0 }
    }

    /// Held by a step that waits for the owner: its own last plan says so, or it is the conversation
    /// the waiting approval or hand-over belongs to.
    private func needsYou(_ session: SavedSession) -> Bool {
        if session.needsYou { return true }
        guard session.live, session.id == chat.sessionID || session.id == store.activeSessionID else { return false }
        return !model.approvals.isEmpty || model.handoffText != nil
    }
    private static var sampleSessions: [SavedSession] {
        let now = Date()
        let yesterday = now.addingTimeInterval(-86400)
        return [
            SavedSession(
                id: "sample-1",
                kind: .handoff,
                client: "Claude Code",
                title: "Claude → Nivo",
                started: now,
                updated: now,
                live: true,
                outcome: nil,
                entries: [ChatEntry(.nivo(AppLocalization.text(LocalizedStringResource("Needs your OK: send “On my way” to Mom")))), ChatEntry(.note(.waiting))],
                calls: [],
                customName: "Claude → Nivo"
            ),
            SavedSession(
                id: "sample-2",
                kind: .nivo,
                client: nil,
                title: AppLocalization.text(LocalizedStringResource("What iOS version is this?")),
                started: now,
                updated: now,
                live: false,
                outcome: .done,
                entries: [ChatEntry(.nivo(AppLocalization.text(LocalizedStringResource("It’s iOS 27.3. Want me to check for an update?"))))],
                calls: []
            ),
            SavedSession(
                id: "sample-3",
                kind: .agent,
                client: "Codex",
                title: "Codex",
                started: now,
                updated: now,
                live: false,
                outcome: .done,
                entries: [ChatEntry(.nivo(AppLocalization.text(LocalizedStringResource("Opened Photos and tapped “Albums”. Done in 3 steps."))))],
                calls: [],
                customName: "Codex"
            ),
            SavedSession(
                id: "sample-4",
                kind: .nivo,
                client: nil,
                title: AppLocalization.text(LocalizedStringResource("Order oat milk again")),
                started: yesterday,
                updated: yesterday,
                live: false,
                outcome: .done,
                entries: [ChatEntry(.nivo(AppLocalization.text(LocalizedStringResource("Ran your routine: same order as last week, $4.99."))))],
                calls: []
            ),
            SavedSession(
                id: "sample-5",
                kind: .agent,
                client: "Claude Code",
                title: "Claude Code",
                started: yesterday,
                updated: yesterday,
                live: false,
                outcome: .done,
                entries: [ChatEntry(.nivo(AppLocalization.text(LocalizedStringResource("Your turn, enter your Apple Account password"))))],
                calls: [],
                customName: "Claude Code"
            ),
        ]
    }


    private func startRename(_ session: SavedSession) {
        newName = session.name
        renaming = session
    }

    private func open(_ session: SavedSession) {
        guard !sliding else { return }
        if session.kind == .nivo {
            if session.id != chat.sessionID, sampleHome == nil { chat.restore(session) }
            openChat()
        } else {
            openSession(session.id)
        }
    }
}

/// A label in a pill: the icon and the title side by side, a little apart.
private struct PillLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) { configuration.icon; configuration.title }
    }
}

extension SavedSession {
    /// Live, and its task is held by a step that waits for the owner's answer.
    var needsYou: Bool {
        guard live else { return false }
        for entry in entries.reversed() {
            switch entry.kind {
            case .plan(let steps): return steps.contains { $0.state == .waiting }
            case .note(.waiting): return true
            case .note(.approval(let note)): return note.state == .asking && !note.byModel
            case .question(let question): return question.state == .asking
            case .you, .request, .answer: return false
            default: continue
            }
        }
        return false
    }
}

extension View {
    /// The line under the title (iOS 26's navigation subtitle); nothing before iOS 26.
    @ViewBuilder func sessionSubtitle(_ text: String) -> some View {
        if #available(iOS 26.0, *), !text.isEmpty { navigationSubtitle(Text(verbatim: text)) } else { self }
    }
}

/// A conversation as the lists show it (the drawer, Settings > Conversations): the small icon of the app
/// it worked in, only once the icon is at hand so a row without one starts where the others' names do,
/// then its name, a step larger than the body, as a list of names only reads well.
struct ConversationTitle: View {
    var session: SavedSession
    /// The app it worked in, when the row knows better than what is saved (a task under way).
    var app: String? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var nameSize: CGFloat = 18
    @ScaledMetric(relativeTo: .body) private var iconSize = 22.0

    var body: some View {
        let app = app ?? session.app
        HStack(spacing: 12) {
            if let app, AppIconStore.shared.icon(app, dark: scheme == .dark) != nil { AppIconView(app: app, size: min(34, iconSize)) }
            Text(verbatim: session.name).font(.allo(size: nameSize)).foregroundStyle(Color(.label))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            // A session from a computer with Nivo MCP (the owner, Nov 21 2026): which computer it was.
            if let computer = session.computer {
                Image(systemName: "laptopcomputer")
                    .font(.allo(.footnote, .medium)).foregroundStyle(Color(.secondaryLabel))
                    .accessibilityLabel(Text(verbatim: String(format: AppLocalization.text("On %@"), computer.name)))
            }
        }
        .task(id: app) { if let app { await AppIconStore.shared.load(app) } }
    }
}

/// What a row shows on its leading side: the icon of the app the conversation worked in, with the
/// outside agent's badge on its corner for an agent's session or hand-off. Without an app icon, an
/// agent's badge, or for a chat with Nivo the one placeholder tile.
struct SessionAvatar: View {
    var session: SavedSession
    /// The app it worked in, when the row knows better than what is saved (a task under way).
    var app: String? = nil
    var size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let app = app ?? session.app
        let agent = session.kind == .agent || session.kind == .handoff
        // An agent's session shows the app only once its icon is at hand; a chat with Nivo shows the
        // placeholder while the icon is fetched.
        let icon = app.flatMap { name in agent ? (AppIconStore.shared.icon(name, dark: scheme == .dark) != nil ? name : nil) : name }
        ZStack(alignment: .bottomTrailing) {
            if let icon {
                AppIconView(app: icon, size: size)
            } else if agent {
                AgentBadge(name: session.client ?? "", size: size)
            } else {
                tile(session.kind == .voice ? "waveform" : "bubble.left")
            }
            if agent, icon != nil {
                // Whose session it is, on the app's corner.
                AgentBadge(name: session.client ?? "", size: size * 0.46, edge: true).offset(x: 4, y: 4)
            } else if session.kind == .handoff {
                NivoAvatar(size: size * 0.46)
                    .overlay(RoundedRectangle(cornerRadius: size * 0.13, style: .continuous).strokeBorder(Color(.systemBackground), lineWidth: 1.5))
                    .offset(x: 4, y: 4)
            }
        }
        .frame(width: size, height: size)
        .task(id: app) { if let app { await AppIconStore.shared.load(app) } }
        .accessibilityHidden(true)
    }

    /// The placeholder: the same icon shape as an app's, on the system's quiet fill.
    private func tile(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: size * 0.42, weight: .medium)).foregroundStyle(Color(.secondaryLabel))
            .frame(width: size, height: size)
            .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: size * 0.225, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// An outside agent's badge: its provider's logo, or its initials (see `CallerBadge`). In dark mode a
/// dark badge (OpenAI's is black) turns light, so it never is a black disc on a dark panel.
struct AgentBadge: View {
    var name: String
    var size: CGFloat
    /// On another icon's corner: a ring in the page's colour sets it apart from the icon.
    var edge = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        CallerBadge(name: name, size: size, lifted: scheme == .dark)
            .overlay(Circle().strokeBorder(edge ? Color(.systemBackground) : Tint.ring, lineWidth: edge ? 1.5 : 1))
            .accessibilityHidden(true)
    }
}

/// The boards' guest thread (02b) for the screenshots (`-nivoHome sessions`, the first row): an
/// outside agent borrowing Nivo's hands, at step 2 of 3. Nothing runs.
private enum GuestSample {
    static var isOn: Bool { UserDefaults.standard.string(forKey: "nivoHome") != nil }
    static var plan: [String] { [AppLocalization.text(LocalizedStringResource("Open TestFlight")), AppLocalization.text(LocalizedStringResource("Find Nivo")), AppLocalization.text(LocalizedStringResource("Tap Update"))] }
    static let entries: [ChatEntry] = {
        var steps = ChatEntry(.plan([PlanStep(plan[0], state: .done), PlanStep(plan[1])]))
        steps.at = Date().addingTimeInterval(-42)
        steps.title = AppLocalization.text(LocalizedStringResource("Install the newest build"))
        return [ChatEntry(.request(AppLocalization.text(LocalizedStringResource("Open TestFlight and install the newest Nivo build.")), from: "Claude Code")), steps]
    }()
}

/// An outside agent's session or hand-off as a conversation: the agent's own steps as grey lines, its
/// request and Nivo's answer as bubbles. Live while the session runs.
struct SessionView: View {
    @Environment(AppModel.self) private var model
    var id: String
    var back: () -> Void
    var searchJump: ConversationSearchJump? = nil
    var onSearchJumpApplied: (UUID) -> Void = { _ in }
    var sessionStore: SessionStore = .shared
    /// Settings search/source previews may inspect another session but must never mutate it.
    var readOnly = false
    var revealedSearchEntryID: UUID? = nil

    @State private var renaming = false
    @State private var newName = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let session = sessionStore.session(id)
        let running = AskNivo.live(id)
        let sample = GuestSample.isOn && id == "sample-1"
        let live = sample || (running?.running ?? (session?.live ?? false))
        // The live task's card shows what Nivo last saw of the screen, as in the chat.
        let shot: Image? = sample ? SampleShot.image(dark: scheme == .dark) : live ? model.lastShot.map { Image(uiImage: $0) } : nil
        let entries = sample ? GuestSample.entries : (running?.entries ?? session?.entries) ?? []
        let visibleEntries = readOnly && session?.kind == .nivo
            ? ChatView.transcriptEntries(entries, revealed: searchJump?.entryID ?? revealedSearchEntryID)
            : entries
        ChatTranscript(entries: visibleEntries,
                       jump: searchJump, onSearchJumpApplied: onSearchJumpApplied,
                       typing: running?.awaitingModel ?? false, canRetry: false, retry: {}, session: id,
                       live: live, waiting: live && !model.approvals.isEmpty, handedOver: live && model.handoffText != nil,
                       plan: sample ? GuestSample.plan : running?.planSteps, app: sample ? "TestFlight" : running.map(\.taskApp) ?? model.currentApp, shot: shot) { EmptyView() }
        // The step that waits for you and Stop sit on the bottom edge, so the conversation scrolls under
        // them and the bars keep their scroll-edge behaviour (as in the chat).
        .bottomBar {
            let asking = session?.live == true && (!model.approvals.isEmpty || model.handoffText != nil)
            if !readOnly && (asking || running != nil || sample) {
                VStack(spacing: 8) {
                    if session?.live == true, let approval = model.approvals.first {
                        ApprovalAskCard(title: approval.question, expires: approval.expires,
                                        answer: { approved in model.resolve(approval, approved: approved) })
                    } else if session?.live == true, let text = model.handoffText {
                        TurnCard(text: AppLocalization.bundle.localizedString(forKey: text, value: text, table: nil), done: model.handoffDoneInApp)
                    }
                    if running != nil || sample {
                        // Said where Stop is, and only there: the words promise what the button does.
                        Text("A guest is borrowing Nivo’s hands. You can tap Stop anytime.")
                            .font(.allo(.footnote)).foregroundStyle(Color(.secondaryLabel)).multilineTextAlignment(.center)
                        Button("Stop Nivo", systemImage: "stop.fill") { AskNivo.live(id)?.stop() }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(Tint.red)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: 720)
            }
        }
        // The chat's own page colour, so Nivo's white bubbles stand on it as they do there.
        .background(Tint.page.ignoresSafeArea())
        // The session's name is the title; its menu renames it (the system title menu).
        .navigationTitle(Text(verbatim: session?.name ?? (sample ? "Claude Code" : "")))
        .navigationBarTitleDisplayMode(.inline)
        .sessionSubtitle(caption(session))
        .toolbarTitleMenu {
            if !readOnly {
                Button("Rename", systemImage: "pencil") { newName = session?.name ?? ""; renaming = true }
            }
        }
        .alert("Rename Session", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { sessionStore.rename(id, to: newName) }
        }
    }

    private func caption(_ session: SavedSession?) -> String {
        guard let session else { return "" }
        switch session.kind {
        case .agent:
            if let computer = session.computer {
                return AppLocalization.text(LocalizedStringResource("On \(computer.name), \(ChatTime.row(session.started))"))
            }
            return AppLocalization.text(LocalizedStringResource("Over MCP, \(ChatTime.row(session.started))"))
        case .handoff: return AppLocalization.text(LocalizedStringResource("Handed to Nivo, \(ChatTime.row(session.started))"))
        case .voice: return AppLocalization.text(LocalizedStringResource("Voice, \(ChatTime.row(session.started))"))
        case .nivo: return ""
        }
    }
}
