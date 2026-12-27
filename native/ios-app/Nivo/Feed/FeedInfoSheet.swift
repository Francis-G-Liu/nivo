import SwiftUI

/// "Why this story": the interests it was matched to, the page it came from, when it was built, and the
/// quiet ways to see less of it — plus the original page.
struct FeedInfoSheet: View {
    var story: FeedStory
    var store: FeedStore
    var profiles: InterestProfileStore

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HomeMetrics.gap) {
                    Text(verbatim: story.headline)
                        .font(Prominent.font(.title3, .bold))
                        .foregroundStyle(Color(.label))
                        .fixedSize(horizontal: false, vertical: true)
                    reasons
                    HomeCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Source").font(.headline)
                            FeedSourceCard(source: story.source, date: story.displayDate)
                            HStack {
                                Text("Built").font(.subheadline).foregroundStyle(Color(.secondaryLabel))
                                Spacer()
                                Text(verbatim: HomeRelative.text(story.generatedAt))
                                    .font(.subheadline)
                                    .foregroundStyle(Color(.secondaryLabel))
                            }
                        }
                    }
                    actions
                    Text("The source, title, date and picture come from the page Nivo read. The words are Nivo's, checked against that page.")
                        .font(.caption)
                        .foregroundStyle(Color(.tertiaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("feed.info.disclosure")
                }
                .padding(.horizontal, HomeMetrics.margin)
                .padding(.vertical, 12)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background { HomeBackdrop(home: true, working: false) }
            .navigationTitle(Text("About This Story"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .accessibilityIdentifier("feed.info")
        }
    }

    private var reasons: some View {
        HomeCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Why this is here").font(.headline)
                Text("Nivo matched this page to the interests below.")
                    .font(.subheadline)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                if story.topics.isEmpty {
                    Text("Interest unknown")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                        .padding(.horizontal, 10)
                        .frame(minHeight: 26)
                        .background(Color(.tertiarySystemFill), in: .capsule)
                } else {
                    HStack(spacing: 8) {
                        ForEach(story.topics) { topic in
                            Text(verbatim: topic.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Tint.blueText)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 26)
                                .background(Tint.blueSoft, in: .capsule)
                        }
                    }
                }
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                profiles.dampen(topicIDs: story.topics.map(\.id))
                store.hide(story.id)
                if !store.isSample {
                    CloudSyncCoordinator.shared.sendFeedback(story: story, kind: "not_interested")
                }
                dismiss()
            } label: {
                Label("Not Interested", systemImage: "hand.thumbsdown")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .background(Color(.secondarySystemFill), in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("feed.info.notInterested")

            Button {
                store.hide(story.id)
                if !store.isSample {
                    CloudSyncCoordinator.shared.sendFeedback(story: story, kind: "hide")
                }
                dismiss()
            } label: {
                Label("Hide This Story", systemImage: "eye.slash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .background(Color(.tertiarySystemFill).opacity(0.6), in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("feed.info.hide")

            if let url = URL(string: story.source.url) {
                Link(destination: url) {
                    Label("Open Original", systemImage: "arrow.up.right.square")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Tint.blueText)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("feed.info.original")
            }
        }
    }
}

/// Taking a story into the chat: suggested questions, a field for another, and the story's own context
/// carried into a new conversation.
struct FeedDiscussSheet: View {
    var story: FeedStory
    var canRun: Bool
    var run: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var question = ""

    private var suggestions: [String] {
        [
            AppLocalization.text("What's the context here?"),
            AppLocalization.text("What's still uncertain?"),
            AppLocalization.text("What should I watch next?"),
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HomeMetrics.gap) {
                    Text(verbatim: story.headline)
                        .font(Prominent.font(.title3, .bold))
                        .foregroundStyle(Color(.label))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Take this story into a conversation. Nivo brings the article along.")
                        .font(.subheadline)
                        .foregroundStyle(Color(.secondaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(suggestions.enumerated()), id: \.offset) { index, suggestion in
                            Button {
                                question = suggestion
                            } label: {
                                Text(verbatim: suggestion)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(question == suggestion ? Tint.blueText : Color(.label))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 42)
                                    .background(question == suggestion ? Tint.blueSoft : Color(.secondarySystemFill),
                                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("feed.discuss.suggestion.\(index)")
                        }
                    }
                    TextField("Ask something else", text: $question, axis: .vertical)
                        .font(.body)
                        .lineLimit(1...3)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(Color(.secondarySystemFill).opacity(0.6),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityIdentifier("feed.discuss.question")
                    if !canRun {
                        Text("Nivo is running. Finish or stop the task first.")
                            .font(.caption)
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                    HomePrimaryButton(title: "Start Discussion",
                                      symbol: "bubble.left.and.bubble.right",
                                      enabled: canRun) {
                        let prompt = FeedPrompts.discussPrompt(story: story, question: question)
                        run(prompt)
                        dismiss()
                    }
                    .accessibilityIdentifier("feed.discuss.start")
                }
                .padding(.horizontal, HomeMetrics.margin)
                .padding(.vertical, 12)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            .background { HomeBackdrop(home: true, working: false) }
            .navigationTitle(Text("Discuss"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .accessibilityIdentifier("feed.discuss")
        }
    }
}
