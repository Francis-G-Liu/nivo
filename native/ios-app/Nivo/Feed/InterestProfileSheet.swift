import SwiftUI

/// The interest profile as the owner can read and change it: the brief the feed is drawn from, every
/// interest with where it came from, the automatic-refresh switch, what leaves the phone, and the ways
/// to rebuild or clear. Everything here is local except the model calls a rebuild makes.
struct FeedInterestsSheet: View {
    var store: FeedStore
    var profiles: InterestProfileStore
    var engine: FeedEngine

    @Environment(\.dismiss) private var dismiss
    @State private var briefDraft = ""
    @State private var briefLoaded = false
    @State private var newTopic = ""
    @State private var editing: InterestTopic?
    @State private var draftName = ""
    @State private var draftKeywords = ""
    @State private var removing: InterestTopic?
    @State private var confirmingClear = false

    private var topics: [InterestTopic] { profiles.profile?.topics ?? [] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HomeMetrics.gap) {
                    intro
                    topicsCard
                    addCard
                    refreshCard
                    privacyCard
                    actions
                }
                .padding(.horizontal, HomeMetrics.margin)
                .padding(.vertical, 12)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background { HomeBackdrop(home: true, working: false) }
            .navigationTitle(Text("Interests"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .accessibilityIdentifier("feed.profile")
        }
        .task {
            guard !briefLoaded else { return }
            briefDraft = profiles.profile?.brief ?? ""
            briefLoaded = true
        }
        .alert("Edit Interest", isPresented: Binding(
            get: { editing != nil },
            set: { if !$0 { editing = nil } }
        )) {
            TextField("Name", text: $draftName)
            TextField("Keywords, separated by commas", text: $draftKeywords)
            Button("Save") { saveEdit() }
            Button("Cancel", role: .cancel) { editing = nil }
        } message: {
            Text("The feed searches with this name and its keywords.")
        }
        .confirmationDialog("Remove this interest?", isPresented: Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible) {
            Button("Remove Interest", role: .destructive) {
                if let removing { profiles.removeTopic(id: removing.id) }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("Nivo will not add it back by itself.")
        }
        .alert("Clear interests and feed?", isPresented: $confirmingClear) {
            Button("Clear Everything", role: .destructive) {
                profiles.clear()
                store.clear()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The interests and saved stories on this iPhone are deleted. Your chats are not.")
        }
    }

    private var intro: some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("What Nivo thinks you follow")
                    .font(.headline)
                Text("The feed is built from these interests and the pages they lead to. They stay on this iPhone.")
                    .font(.subheadline)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                TextField("What you follow", text: $briefDraft, axis: .vertical)
                    .font(.body)
                    .lineLimit(1...3)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemFill).opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityIdentifier("feed.profile.brief")
                if briefDraft != (profiles.profile?.brief ?? "") {
                    HStack {
                        Spacer(minLength: 8)
                        HomePrimaryButton(title: "Save", symbol: "checkmark") {
                            profiles.updateBrief(briefDraft)
                        }
                        .accessibilityIdentifier("feed.profile.saveBrief")
                    }
                }
            }
        }
    }

    private var topicsCard: some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Interests").font(.headline)
                    Spacer()
                    Text(verbatim: "\(topics.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                }
                if topics.isEmpty {
                    Text("No interests yet. Nivo learns from your chats, notes, goals and spaces, or you can add one below.")
                        .font(.subheadline)
                        .foregroundStyle(Color(.secondaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("feed.profile.empty")
                } else {
                    ForEach(Array(topics.enumerated()), id: \.element.id) { index, topic in
                        if index > 0 {
                            Rectangle().fill(Tint.line).frame(height: 0.5)
                        }
                        topicRow(topic)
                    }
                }
            }
        }
    }

    private func topicRow(_ topic: InterestTopic) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: topic.origin == .owner ? "person.fill" : "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Tint.blueText)
                .frame(width: 26, height: 26)
                .background(Tint.blueSoft, in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: topic.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color(.label))
                if !topic.keywords.isEmpty {
                    Text(verbatim: topic.keywords.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(Color(.secondaryLabel))
                }
                Text(verbatim: originLabel(topic))
                    .font(.caption2)
                    .foregroundStyle(Color(.tertiaryLabel))
            }
            Spacer(minLength: 8)
            Menu {
                Button("Edit") { beginEditing(topic) }
                Button("Remove", role: .destructive) { removing = topic }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 32, height: 30)
                    .contentShape(.rect)
            }
            .accessibilityLabel(Text("Edit Interest"))
        }
        .accessibilityIdentifier("feed.profile.topic.\(topic.id)")
    }

    private var addCard: some View {
        HomeCard {
            HStack(spacing: 10) {
                Image(systemName: "plus.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Tint.blueText)
                    .accessibilityHidden(true)
                TextField("Add an interest", text: $newTopic)
                    .font(.body)
                    .submitLabel(.done)
                    .onSubmit(addTopic)
                    .accessibilityIdentifier("feed.profile.newTopic")
                Button("Add") { addTopic() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(newTopic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                     ? Color(.tertiaryLabel) : Tint.blueText)
                    .buttonStyle(.plain)
                    .disabled(newTopic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("feed.profile.add")
            }
        }
    }

    private var refreshCard: some View {
        HomeCard {
            Toggle(isOn: Binding(get: { store.autoRefresh }, set: { store.autoRefresh = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Refresh automatically").font(.body)
                    Text("When the feed is older than six hours and you open it, at most once an hour.")
                        .font(.caption)
                        .foregroundStyle(Color(.secondaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(Tint.blue)
            .accessibilityIdentifier("feed.profile.autoRefresh")
        }
    }

    private var privacyCard: some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text("What leaves this iPhone").font(.subheadline.weight(.semibold))
                } icon: {
                    Image(systemName: "lock.shield").foregroundStyle(Tint.blueText)
                }
                Text("Building the feed searches the web with your interest words. It sends your chosen model a short, filtered summary of your chats, goals, spaces and notes — and only topic words from Screen History if its learning switch is on — plus the pages it read. The interests and the feed stay on this iPhone, out of backups, and can be cleared here. Model calls may cost money.")
                    .font(.caption)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("feed.profile.privacy")
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 12) {
            HomePrimaryButton(title: "Rebuild Feed", symbol: "sparkles") {
                dismiss()
                engine.refresh(rebuildProfile: true)
            }
            .accessibilityIdentifier("feed.profile.rebuild")
            Button(role: .destructive) {
                confirmingClear = true
            } label: {
                Text("Clear Interests and Feed")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Tint.red)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 40)
                    .background(Tint.redSoft, in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("feed.profile.clear")
        }
        .padding(.top, 4)
    }

    private func originLabel(_ topic: InterestTopic) -> String {
        if topic.origin == .owner { return AppLocalization.text("Added by you") }
        if topic.ownerEdited { return AppLocalization.text("Learned on this iPhone, edited by you") }
        return AppLocalization.text("Learned on this iPhone")
    }

    private func beginEditing(_ topic: InterestTopic) {
        draftName = topic.name
        draftKeywords = topic.keywords.joined(separator: ", ")
        editing = topic
    }

    private func saveEdit() {
        guard let editing else { return }
        let keywords = draftKeywords
            .split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        profiles.updateTopic(id: editing.id, name: draftName, keywords: keywords)
        self.editing = nil
    }

    private func addTopic() {
        let name = newTopic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, profiles.addTopic(name: name) != nil else { return }
        newTopic = ""
    }
}
