import NivoCore
import SwiftUI

/// Muse-inspired 5-tab Assistant Hub dressed in Today AI's frosted glass grammar and Locally's
/// atmospheric background. Keeps the full legacy Settings list one tap away behind the top-right gear.
struct AssistantHubView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case tasks
        case approvals
        case browser
        case identity
        case inbox

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .tasks: "list.bullet"
            case .approvals: "checkmark.shield"
            case .browser: "display"
            case .identity: "touchid"
            case .inbox: "envelope"
            }
        }

        var accessibilityTitle: LocalizedStringResource {
            switch self {
            case .tasks: LocalizedStringResource("Tasks")
            case .approvals: LocalizedStringResource("Approvals")
            case .browser: LocalizedStringResource("Browser")
            case .identity: LocalizedStringResource("Persona & Memory")
            case .inbox: LocalizedStringResource("Inbox")
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(ChatModel.self) private var chat
    @Environment(\.dismiss) private var dismiss
    @State private var profile = AvatarProfileStore.shared
    @State private var selectedTab: Tab = .tasks
    @State private var showingCustomize = false
    @State private var showingSettings = false
    @State private var settingsPath = NavigationPath()
    @State private var nestedSearchJump: ConversationSearchJump?
    @State private var nestedRevealedEntryIDs: [String: UUID] = [:]
    @Namespace private var tabHighlight

    var openSetup: () -> Void
    var openSession: (String, UUID?) -> Void = { _, _ in }
    var sessionStore: SessionStore = .shared
    /// Matches NivoApp.usesSessionPreview (active task running or wide iPad layout).
    var usesSessionPreview: ((String) -> Bool)? = nil

    private func shouldPreviewSession(_ id: String) -> Bool {
        usesSessionPreview?(id) ?? (id != chat.sessionID && chat.running)
    }

    private func openNestedSession(_ id: String, entryID: UUID?) {
        guard sessionStore.session(id) != nil else { return }
        if shouldPreviewSession(id) {
            if let entryID {
                nestedSearchJump = ConversationSearchJump(sessionID: id, entryID: entryID)
                nestedRevealedEntryIDs[id] = entryID
            } else {
                nestedSearchJump = nil
            }
            settingsPath.append(DetailsRoute.sessionPreview(id))
            return
        }
        showingSettings = false
        openSession(id, entryID)
    }

    var body: some View {
        let power = PowerTile.card(model: model)
        let status = NivoStatusCopy.card(NivoStatus.current(model: model, chat: chat), power: power)

        NavigationStack {
            ZStack {
                HomeBackdrop(home: true, working: false)
                ScrollView {
                    VStack(spacing: 18) {
                        header(status: status)
                        segmentedBar
                        content
                            .padding(.horizontal, 16)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("hub.close")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Settings", systemImage: "gearshape") {
                        settingsPath = NavigationPath()
                        showingSettings = true
                    }
                    .accessibilityIdentifier("hub.settings")
                }
            }
            .onAppear {
                ActionLog.shared.load()
            }
            .navigationDestination(isPresented: $showingCustomize) {
                CustomizeAvatarView()
            }
            .sheet(isPresented: $showingSettings, onDismiss: {
                nestedSearchJump = nil
                nestedRevealedEntryIDs.removeAll()
            }) {
                NivoDetailsView(
                    openSetup: {
                        settingsPath = NavigationPath()
                        settingsPath.append(DetailsRoute.connection)
                    },
                    openSession: { id, entryID in openNestedSession(id, entryID: entryID) },
                    searchJump: nestedSearchJump,
                    onSearchJumpApplied: { _ in nestedSearchJump = nil },
                    revealedSearchEntryID: { id in nestedRevealedEntryIDs[id] },
                    sessionStore: sessionStore,
                    path: $settingsPath
                )
                // Handle Memory source links inside this sheet instead of falling through to the
                // window-level onOpenURL handler, which cannot present a fullScreenCover behind Hub.
                .environment(\.openURL, OpenURLAction { url in
                    guard url.scheme == "nivo", url.host() == "session" else { return .systemAction }
                    guard let id = url.pathComponents.dropFirst().first, sessionStore.session(id) != nil else { return .handled }
                    openNestedSession(id, entryID: nil)
                    return .handled
                })
            }
        }
    }

    private func header(status: NivoStatus) -> some View {
        VStack(spacing: 10) {
            Button {
                showingCustomize = true
            } label: {
                AvatarCircleView(
                    image: profile.customImage,
                    mood: status.mood,
                    side: 92,
                    showEditBadge: true
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Customize"))
            .accessibilityIdentifier("hub.avatar")

            Text(verbatim: profile.effectiveName)
                .font(.title2.weight(.bold))
                .foregroundStyle(Color(.label))

            HStack(spacing: 6) {
                Circle()
                    .fill(status.mood == .ready ? Tint.green : Tint.amber)
                    .frame(width: 8, height: 8)
                Text(verbatim: NivoStatusCopy.word(status))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(.secondaryLabel))
            }
        }
        .padding(.top, 4)
    }

    private var segmentedBar: some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases) { tab in
                let isSelected = tab == selectedTab
                Button {
                    withAnimation(.smooth(duration: 0.24)) {
                        selectedTab = tab
                    }
                } label: {
                    ZStack {
                        if isSelected {
                            Capsule()
                                .fill(Color(.tertiarySystemFill))
                                .matchedGeometryEffect(id: "hub.tab.bg", in: tabHighlight)
                        }
                        Image(systemName: tab.symbol)
                            .font(.system(size: 16, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color(.label) : Color(.secondaryLabel))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: AppLocalization.text(tab.accessibilityTitle)))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("hub.tab.\(tab.rawValue)")
            }
        }
        .padding(4)
        .glassSurface(in: Capsule(), fallback: .card)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var content: some View {
        switch selectedTab {
        case .tasks:
            tasksTab
        case .approvals:
            approvalsTab
        case .browser:
            browserTab
        case .identity:
            identityTab
        case .inbox:
            inboxTab
        }
    }

    // MARK: Tab 1 — Tasks & History

    private var tasksTab: some View {
        let entries = Array(ActionLog.shared.entries.reversed().prefix(12))
        let goals = GoalStore.shared.goals
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Scheduled & Goals")
                        .font(.headline)
                    Spacer()
                    Text("\(goals.count)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Color(.secondaryLabel))
                }
                if goals.isEmpty {
                    Text("No active tasks yet. Ask Nivo to plan a routine or add one in Tasks.")
                        .font(.subheadline)
                        .foregroundStyle(Color(.secondaryLabel))
                } else {
                    ForEach(goals.prefix(5)) { goal in
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle")
                                .foregroundStyle(Tint.brandLinkText)
                            Text(verbatim: goal.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                        }
                    }
                }
            }
            .padding(16)
            .glassSurface(in: RoundedRectangle(cornerRadius: 24, style: .continuous), fallback: .card)

            VStack(alignment: .leading, spacing: 12) {
                Text("Recent Activity")
                    .font(.headline)
                if entries.isEmpty {
                    Text("Completed runs and actions will appear here.")
                        .font(.subheadline)
                        .foregroundStyle(Color(.secondaryLabel))
                } else {
                    ForEach(entries) { entry in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: entry.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .foregroundStyle(entry.ok ? Tint.green : Tint.red)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: ActivityWords.label(entry.text))
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(2)
                                Text(verbatim: entry.at.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(Color(.secondaryLabel))
                            }
                            Spacer()
                        }
                    }
                }
            }
            .padding(16)
            .glassSurface(in: RoundedRectangle(cornerRadius: 24, style: .continuous), fallback: .card)
        }
    }

    // MARK: Tab 2 — Approvals History (filters ActionLog)

    private var approvalsTab: some View {
        let approvals = ActionLog.shared.entries.filter { $0.kind == .approval }.reversed()
        return VStack(alignment: .leading, spacing: 12) {
            Text("Approvals History")
                .font(.headline)
            if approvals.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.shield")
                        .font(.title2)
                        .foregroundStyle(Color(.secondaryLabel))
                    Text("No approval records yet")
                        .font(.subheadline.weight(.medium))
                    Text("Every sensitive action you allow or deny is recorded on this iPhone.")
                        .font(.caption)
                        .foregroundStyle(Color(.secondaryLabel))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ForEach(Array(approvals.prefix(30))) { entry in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: entry.ok ? "checkmark.shield.fill" : "xmark.shield.fill")
                            .foregroundStyle(entry.ok ? Tint.green : Tint.red)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: ActivityWords.label(entry.text))
                                .font(.subheadline.weight(.medium))
                            if let place = AppName.display(entry.app) {
                                Text(verbatim: place)
                                    .font(.caption)
                                    .foregroundStyle(Color(.secondaryLabel))
                            }
                            Text(verbatim: "\(entry.ok ? AppLocalization.text("Allowed") : AppLocalization.text("Denied")) · \(entry.at.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(Color(.tertiaryLabel))
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(Color(.tertiarySystemFill).opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(in: RoundedRectangle(cornerRadius: 24, style: .continuous), fallback: .card)
    }

    // MARK: Tab 3 — Browser & Device Status

    private var browserTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0xB8DCFF), Color(hex: 0xDCEBFF)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(height: 170)
                    .overlay {
                        VStack(spacing: 10) {
                            AvatarCircleView(image: profile.customImage, mood: .ready, side: 48)
                            Text("On-Device Automation & Web")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(hex: 0x1D2B44))
                        }
                    }

                Button {
                    settingsPath = NavigationPath()
                    settingsPath.append(DetailsRoute.connection)
                    showingSettings = true
                } label: {
                    Label("Open Setup", systemImage: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.45), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(12)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Device Connection")
                    .font(.subheadline.weight(.semibold))
                Text(model.setupReadyForUse ? "Local automation is ready on this iPhone." : "Finish Setup to enable on-device automation.")
                    .font(.caption)
                    .foregroundStyle(Color(.secondaryLabel))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(in: RoundedRectangle(cornerRadius: 24, style: .continuous), fallback: .card)
        }
    }

    // MARK: Tab 4 — Persona & Memory Dual Cards (Muse style)

    private var identityTab: some View {
        let memoryCount = RoutineStore.shared.notes.count + RoutineStore.shared.usableSkills.count
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(verbatim: profile.effectiveName)
                    .font(.title3.weight(.bold))
                Spacer()
                Button {
                    showingCustomize = true
                } label: {
                    Label("Edit", systemImage: "pencil")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .glassSurface(in: Capsule(), fallback: .card)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 12) {
                Button {
                    showingCustomize = true
                } label: {
                    DualIdentityCard(
                        title: "Persona",
                        subtitle: "Tap to edit",
                        meta: profile.effectiveName,
                        symbol: "heart.fill",
                        colors: [Color(hex: 0xB8A693), Color(hex: 0x6F6155)]
                    )
                }
                .buttonStyle(.plain)

                Button {
                    settingsPath = NavigationPath()
                    settingsPath.append(SettingsRoute.memory)
                    showingSettings = true
                } label: {
                    DualIdentityCard(
                        title: "Memory",
                        subtitle: "\(memoryCount) saved",
                        meta: Date().formatted(.dateTime.month(.twoDigits).day(.twoDigits)),
                        symbol: "bubble.left.fill",
                        colors: [Color(hex: 0x3A9D50), Color(hex: 0x0C4A1B)]
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Tab 5 — Inbox (placeholder + Connectors guide)

    private var inboxTab: some View {
        VStack(spacing: 12) {
            Image(systemName: "envelope.open")
                .font(.title)
                .foregroundStyle(Color(.secondaryLabel))
            Text("Assistant Inbox")
                .font(.headline)
            Text("Dedicated email forwarding needs an external mail relay. Connect Gmail or another mail service in Settings › Connectors to read messages here.")
                .font(.subheadline)
                .foregroundStyle(Color(.secondaryLabel))
                .multilineTextAlignment(.center)
            Button {
                settingsPath = NavigationPath()
                settingsPath.append(DetailsRoute.connectors)
                showingSettings = true
            } label: {
                Label("Open Connectors", systemImage: "puzzlepiece.extension")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Tint.brandOnIndigo)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Tint.brandCard, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .glassSurface(in: RoundedRectangle(cornerRadius: 24, style: .continuous), fallback: .card)
    }
}

private struct DualIdentityCard: View {
    var title: LocalizedStringKey
    var subtitle: LocalizedStringKey
    var meta: String
    var symbol: String
    var colors: [Color]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))
            Spacer()
            HStack {
                Text(verbatim: meta)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.88))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .leading)
        .background(
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
        }
    }
}
