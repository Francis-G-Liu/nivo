import SwiftUI

/// A story as a reader: its picture, headline, source, the blocks Nivo wrote, and the page it was
/// checked against — the Toutiao-like page the feed opens into. The dock stays away; the back button
/// and a thin reading-progress line are the way through.
struct FeedReaderView: View {
    var storyID: String
    var store: FeedStore = .shared
    var profiles: InterestProfileStore = .shared
    var canRun: Bool = false
    var run: (String) -> Void = { _ in }

    @State private var progress: CGFloat = 0
    @State private var discussing = false

    private var story: FeedStory? { store.story(id: storyID) }

    var body: some View {
        Group {
            if let story {
                reader(story)
            } else {
                missing
            }
        }
        .background { HomeBackdrop(home: true, working: false) }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("feed.reader")
    }

    private func reader(_ story: FeedStory) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let hero = story.heroImage, hero.localFile != nil || hero.remoteURL.hasPrefix("sample://") {
                    FeedPicture(image: hero, aspect: 3 / 2)
                }
                HStack(alignment: .top, spacing: 12) {
                    FeedStoryMark(story: story, size: 38)
                    Text(verbatim: story.headline)
                        .font(Prominent.font(size: 30, relativeTo: .title, .bold))
                        .foregroundStyle(Color(.label))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("feed.reader.title")
                }
                sourceLine(story)
                Rectangle().fill(Tint.line).frame(height: 0.5)
                ForEach(story.body) { block in
                    blockView(block, story: story)
                }
                footer(story)
            }
            .padding(.horizontal, HomeMetrics.margin)
            .padding(.top, 6)
            .padding(.bottom, 36)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            let span = geometry.contentSize.height - geometry.containerSize.height
            guard span > 0 else { return 0 }
            return min(1, max(0, geometry.contentOffset.y / span))
        } action: { _, value in
            progress = value
        }
        .overlay(alignment: .top) {
            GeometryReader { geometry in
                Rectangle()
                    .fill(Tint.blue)
                    .frame(width: geometry.size.width * progress, height: 1.5)
            }
            .frame(height: 1.5)
            .accessibilityHidden(true)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actionBar(story)
        }
        .onAppear { store.markRead(story.id) }
        .sheet(isPresented: $discussing) {
            FeedDiscussSheet(story: story, canRun: canRun, run: run)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: story.source.url) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel(Text("Share"))
                .accessibilityIdentifier("feed.reader.share")
            }
        }
    }

    private func sourceLine(_ story: FeedStory) -> some View {
        HStack(spacing: 8) {
            FeedSiteIcon(source: story.source, size: 22)
            Text(verbatim: story.source.siteName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(.label))
                .lineLimit(1)
            Text(verbatim: FeedCopy.kind(story.source.kind))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color(.secondaryLabel))
                .padding(.horizontal, 8)
                .frame(minHeight: 20)
                .background(Color(.tertiarySystemFill), in: .capsule)
            Spacer(minLength: 8)
            Text(verbatim: FeedCopy.shortDate(story.displayDate))
                .font(.caption)
                .foregroundStyle(Color(.secondaryLabel))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed.reader.source")
    }

    @ViewBuilder private func blockView(_ block: FeedBlock, story: FeedStory) -> some View {
        switch block.kind {
        case .paragraph:
            if let text = block.text {
                Text(verbatim: text)
                    .font(.body)
                    .lineSpacing(6)
                    .foregroundStyle(Color(.label))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .heading:
            if let text = block.text {
                Text(verbatim: text)
                    .font(Prominent.font(.title3, .semibold))
                    .foregroundStyle(Color(.label))
                    .padding(.top, 4)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
        case .quote:
            if let text = block.text {
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 2).fill(Tint.blue).frame(width: 3)
                    Text(verbatim: text)
                        .font(.body)
                        .italic()
                        .foregroundStyle(Color(.secondaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
        case .image:
            if let id = block.imageID, let image = story.image(id: id) {
                FeedPicture(image: image, aspect: 3 / 2)
            }
        }
    }

    private func footer(_ story: FeedStory) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            FeedSourceCard(source: story.source, date: story.displayDate)
            if let url = URL(string: story.source.url) {
                Link(destination: url) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square").font(.subheadline.weight(.semibold))
                        Text("Open Original")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Tint.blueText)
                }
                .accessibilityIdentifier("feed.reader.original")
            }
            Text("Nivo wrote this story from the source above and checked its facts against the page.")
                .font(.caption)
                .foregroundStyle(Color(.tertiaryLabel))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 10)
        .accessibilityIdentifier("feed.reader.footer")
    }

    private func actionBar(_ story: FeedStory) -> some View {
        HStack(spacing: 22) {
            Button {
                let liked = store.toggleLike(story.id)
                profiles.adjustFeedback(topicIDs: story.topics.map(\.id), by: liked ? 0.08 : -0.08)
                if liked && !store.isSample {
                    CloudSyncCoordinator.shared.sendFeedback(story: story, kind: "like")
                }
            } label: {
                Image(systemName: story.liked ? "heart.fill" : "heart")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(story.liked ? Tint.red : Color(.label))
                    .frame(width: 34, height: 34)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .light), trigger: story.liked)
            .accessibilityLabel(Text(story.liked ? "Liked" : "Like"))
            .accessibilityIdentifier("feed.reader.like")

            Button { discussing = true } label: {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color(.label))
                    .frame(width: 34, height: 34)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Discuss"))
            .accessibilityIdentifier("feed.reader.discuss")

            Spacer(minLength: 8)

            if let url = URL(string: story.source.url) {
                Link(destination: url) {
                    HStack(spacing: 6) {
                        Text("Open Original")
                        Image(systemName: "arrow.up.right").font(.caption.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Tint.blueText)
                    .frame(minHeight: 34)
                    .contentShape(.rect)
                }
            }
        }
        .padding(.horizontal, HomeMetrics.margin)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Rectangle().fill(Tint.line).frame(height: 0.5) }
    }

    private var missing: some View {
        ScrollView {
            VStack {
                HomeEmptyCard(symbol: "newspaper",
                              title: "This story is no longer in your feed",
                              message: "It may have been hidden. Go back for the rest of your feed.")
                    .accessibilityIdentifier("feed.reader.missing")
            }
            .padding(.horizontal, HomeMetrics.margin)
            .padding(.top, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
    }
}
