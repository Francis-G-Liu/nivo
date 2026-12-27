import SwiftUI
import UIKit
import WebKit

/// The feed (Home › Feed): a large title, the interests it is shaped around, and a stream of stories
/// Nivo wrote from pages it really read. Each story opens a reader; the dock's sixth mark is this page.
struct FeedPage: View {
    var canRun: Bool
    var run: (String) -> Void
    var openModel: () -> Void
    /// True while the feed is the page in front. The tab host keeps its pages mounted, so the page only
    /// starts or refreshes its build when it is actually shown, not while it is a neighbour page.
    var isActive = true
    var store: FeedStore = .shared
    var profiles: InterestProfileStore = .shared
    var engine: FeedEngine = .shared

    @State private var showingInterests = false
    @State private var infoStory: FeedStory?
    @State private var discussStory: FeedStory?
    @Environment(\.colorScheme) private var scheme

    /// Deep indigo carries the page's titles and controls in light; on the dark page the warm white
    /// takes its place, since the indigo itself would disappear into the ground.
    private var brandTitle: Color { scheme == .dark ? Tint.brandOnIndigo : Tint.brandIndigo }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                if engine.isRunning, let stage = engine.stage {
                    statusCard(stage)
                        .padding(.top, 14)
                } else if let problem = engine.problem, !engine.isRunning {
                    problemCard(problem)
                        .padding(.top, 14)
                }
                interestPill
                    .padding(.top, 16)
                if !store.brief.isEmpty {
                    Text(verbatim: store.brief)
                        .font(.callout)
                        .foregroundStyle(Color(.secondaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                        .accessibilityIdentifier("feed.brief")
                }
                if store.stories.isEmpty {
                    // The empty feed sits in the middle of the room the page has, not under the header
                    // with half a screen of blank ground beneath it.
                    emptyState
                        .frame(maxWidth: .infinity, alignment: .center)
                        .containerRelativeFrame(.vertical, alignment: .center) { length, _ in
                            max(300, length - 320)
                        }
                        .padding(.top, 10)
                } else {
                    feedList
                        .padding(.top, 6)
                }
                if store.isSample {
                    Text("Sample feed. Real stories come from pages Nivo reads on the web.")
                        .font(.caption)
                        .foregroundStyle(Color(.tertiaryLabel))
                        .padding(.top, 18)
                        .accessibilityIdentifier("feed.sample")
                }
            }
            .padding(.horizontal, HomeMetrics.margin)
            .padding(.top, 6)
            .padding(.bottom, HomeMetrics.dockClearance)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .refreshable {
            guard !store.isSample else { return }
            engine.refresh()
            await engine.waitForFinish()
        }
        .background { HomeBackdrop(home: true, working: false) }
        .background { FeedWebHost(view: FeedWeb.shared.host()).allowsHitTesting(false).accessibilityHidden(true) }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("feed.page")
        .task(id: isActive) {
            // The page may be built ahead of showing as a hidden tab; only the page in front
            // starts a build or a refresh.
            guard isActive else { return }
            engine.autoRefreshIfNeeded()
            #if DEBUG
            switch UserDefaults.standard.string(forKey: "nivoFeedDemo") {
            case "profile": showingInterests = true
            case "info": infoStory = store.stories.first
            case "discuss": discussStory = store.stories.first
            default: break
            }
            #endif
        }
        .sheet(isPresented: $showingInterests) {
            FeedInterestsSheet(store: store, profiles: profiles, engine: engine)
        }
        .sheet(item: $infoStory) { story in
            FeedInfoSheet(story: story, store: store, profiles: profiles)
        }
        .sheet(item: $discussStory) { story in
            FeedDiscussSheet(story: story, canRun: canRun, run: run)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Feed")
                .font(Prominent.font(size: 34, relativeTo: .largeTitle, .bold))
                .foregroundStyle(brandTitle)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("feed.title")
            Spacer(minLength: 8)
            feedGlyph("slider.horizontal.3", label: "Interests", identifier: "feed.interests.button") {
                showingInterests = true
            }
            feedGlyph(engine.isRunning ? "stop.fill" : "arrow.clockwise",
                      label: engine.isRunning ? "Stop" : "Refresh",
                      identifier: "feed.refresh") {
                if engine.isRunning {
                    engine.cancel()
                } else if !store.isSample {
                    engine.refresh()
                }
            }
        }
        .padding(.top, 4)
    }

    private func feedGlyph(_ symbol: String, label: LocalizedStringKey, identifier: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.allo(.body, .semibold))
                .foregroundStyle(brandTitle)
                .frame(width: 40, height: 40)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassSurface(in: Circle(), interactive: true)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
    }

    private var interestPill: some View {
        Button { showingInterests = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(brandTitle)
                Text(verbatim: interestLine)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color(.tertiaryLabel))
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 46)
            .background(.regularMaterial, in: .capsule)
            .overlay { Capsule().strokeBorder(Tint.brandLine, lineWidth: 0.5) }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("feed.interests")
        .accessibilityHint(Text("Shows and edits the interests your feed is built from."))
    }

    private var interestLine: String {
        let names = (profiles.profile?.topics ?? [])
            .sorted { $0.effectiveWeight() > $1.effectiveWeight() }
            .prefix(3)
            .map(\.name)
            .filter { !$0.isEmpty }
        if names.isEmpty {
            return AppLocalization.text("A feed shaped around what I care about…")
        }
        return names.joined(separator: " · ")
    }

    // MARK: States

    private func statusCard(_ stage: FeedStage) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(verbatim: FeedCopy.stage(stage))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Tint.brandOnIndigo)
                    Spacer(minLength: 8)
                    Button("Stop") { engine.cancel() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Tint.brandOnIndigo)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("feed.stop")
                }
                if let detail = statusDetail(stage) {
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(Tint.brandOnIndigo.opacity(0.78))
                }
            }
            .padding(.bottom, 10)
            // Nivo waits with the reader, peeking from the card's bottom edge without covering the
            // stage's words or Stop.
            NivoCompanion()
                .frame(width: 54, height: 54)
                .padding(.bottom, -10)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .background(Tint.brandCard, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Tint.brandLine, lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("feed.status")
    }

    private func statusDetail(_ stage: FeedStage) -> String? {
        switch stage {
        case .searching(let done, let total), .reading(let done, let total):
            return "\(min(done + 1, max(total, 1))) / \(max(total, 1))"
        default:
            return nil
        }
    }

    private func problemCard(_ problem: FeedProblem) -> some View {
        HomeCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text(verbatim: FeedCopy.problemTitle(problem)).font(.subheadline.weight(.semibold))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color(.systemOrange))
                }
                Text(verbatim: FeedCopy.problemMessage(problem))
                    .font(.caption)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    switch problem {
                    case .noModel:
                        brandButton("Open Settings", symbol: "key") { openModel() }
                            .accessibilityIdentifier("feed.problem.action")
                    case .noSignals:
                        brandButton("Add Interests", symbol: "plus") { showingInterests = true }
                            .accessibilityIdentifier("feed.problem.action")
                    default:
                        brandButton("Try Again", symbol: "arrow.clockwise") {
                            engine.refresh()
                        }
                        .accessibilityIdentifier("feed.problem.action")
                    }
                    if !store.stories.isEmpty {
                        Text("Your saved feed is below.")
                            .font(.caption)
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("feed.problem")
        }
    }

    @ViewBuilder private var emptyState: some View {
        if engine.problem == nil, !engine.isRunning {
            if !engine.canRun {
                VStack(alignment: .leading, spacing: 12) {
                    FeedEmptyHero(title: "Set up a model",
                                  message: "The feed is written from real web pages with the model you choose. Set one up first.")
                        .accessibilityIdentifier("feed.empty.model")
                    brandButton("Open Settings", symbol: "key") { openModel() }
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    FeedEmptyHero(title: "Your feed starts here",
                                  message: "Nivo builds your first feed from your chats and interests, plus the pages it reads on the web. This may cost money.")
                        .accessibilityIdentifier("feed.empty.build")
                    // An empty feed always offers the tap: automatic refresh may be off or waiting
                    // out the hour after a failed attempt, and the page must not sit inert.
                    brandButton("Build My Feed", symbol: "sparkles") { engine.refresh() }
                        .accessibilityIdentifier("feed.build")
                }
            }
        }
    }

    /// The one emphasis button on the page, in the brand's indigo and warm white.
    private func brandButton(_ title: LocalizedStringKey, symbol: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.subheadline.weight(.semibold))
                Text(title).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(Tint.brandOnIndigo)
            .padding(.horizontal, 16)
            .frame(minHeight: 38)
            .background(Tint.brandCard, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }

    /// One glass block per story: the owner's design for the feed, each message a pane of Liquid Glass
    /// so the stream reads as separate cards over the page's ground rather than one sheet of text.
    private var feedList: some View {
        let lastID = store.stories.last?.id
        return VStack(spacing: 12) {
            ForEach(store.stories) { story in
                FeedStoryRow(story: story, store: store, profiles: profiles,
                             onInfo: { infoStory = story },
                             onDiscuss: { discussStory = story })
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSurface(in: RoundedRectangle(cornerRadius: 26, style: .continuous), fallback: .card)
                    .id(story.id)
                    .onAppear {
                        if story.id == lastID,
                           CloudServerStore.shared.isConfigured,
                           engine.canPaginateCloud,
                           !engine.isLoadingMore {
                            Task { await engine.pullCloudBatch(reason: "paginate") }
                        }
                    }
            }
            if engine.isLoadingMore {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading more stories…")
                        .font(.caption)
                        .foregroundStyle(Color(.secondaryLabel))
                }
                .padding(.vertical, 12)
                .accessibilityIdentifier("feed.loadingMore")
            }
        }
    }
}

/// The empty feed's card: the title and its one explanation on the icon's indigo ground, with the
/// companion peeking from the card's bottom edge. The extra bottom room is the companion's, so it
/// never covers the words.
private struct FeedEmptyHero: View {
    var title: LocalizedStringKey
    var message: LocalizedStringKey

    var body: some View {
        NivoBrandHero {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.title3.weight(.semibold))
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Tint.brandOnIndigo.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The hero leaves the companion's full 108 pt under the words itself.
            .padding(.trailing, 8)
        }
    }
}

/// One story in the stream, laid out like a magazine item: emoji and headline, a lead that starts with
/// the site in blue, the summary, the page's paper card, its picture, and the actions under it.
private struct FeedStoryRow: View {
    var story: FeedStory
    var store: FeedStore
    var profiles: InterestProfileStore
    var onInfo: () -> Void
    var onDiscuss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: HomeRoute.feedStory(story.id)) {
                VStack(alignment: .leading, spacing: 10) {
                    headline
                    lead
                    Text(verbatim: story.summary)
                        .font(.subheadline)
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineSpacing(2)
                        .lineLimit(5)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    FeedSourceCard(source: story.source, date: story.displayDate)
                        .accessibilityIdentifier("feed.source.\(story.id)")
                    if let hero = story.heroImage, hero.localFile != nil || hero.remoteURL.hasPrefix("sample://") {
                        FeedPicture(image: hero, aspect: 16 / 9)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("feed.story.open.\(story.id)")
            actions
        }
    }

    private var headline: some View {
        HStack(alignment: .top, spacing: 10) {
            FeedStoryMark(story: story)
            Text(verbatim: story.headline)
                .font(Prominent.font(.title3, .bold))
                .foregroundStyle(Color(.label))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var lead: some View {
        var site = AttributedString(story.leadSourceName + " ")
        site.foregroundColor = Tint.brandLinkText
        var text = AttributedString(story.leadText)
        text.foregroundColor = Color(.label)
        return Text(site + text)
            .font(.subheadline)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        HStack(spacing: 18) {
            Button {
                let liked = store.toggleLike(story.id)
                let delta = liked ? 0.08 : -0.08
                profiles.adjustFeedback(topicIDs: story.topics.map(\.id), by: delta)
                if liked && !store.isSample {
                    CloudSyncCoordinator.shared.sendFeedback(story: story, kind: "like")
                }
            } label: {
                Image(systemName: story.liked ? "heart.fill" : "heart")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(story.liked ? Tint.red : Color(.secondaryLabel))
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .light), trigger: story.liked)
            .accessibilityLabel(Text(story.liked ? "Liked" : "Like"))
            .accessibilityIdentifier("feed.like.\(story.id)")

            Button(action: onDiscuss) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Discuss"))
            .accessibilityIdentifier("feed.discuss.\(story.id)")

            Spacer(minLength: 8)

            Text(verbatim: HomeRelative.text(story.displayDate))
                .font(.caption)
                .foregroundStyle(Color(.tertiaryLabel))

            Button(action: onInfo) {
                Image(systemName: "info.circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("About this story"))
            .accessibilityIdentifier("feed.info.\(story.id)")
        }
        .padding(.horizontal, 2)
    }
}

/// The story's mark: the model's emoji, or its SF Symbol on Nivo's soft blue.
struct FeedStoryMark: View {
    var story: FeedStory
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let emoji = story.emoji {
                Text(verbatim: emoji).font(.system(size: size * 0.62))
            } else if let symbol = story.symbol {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(Tint.blueText)
            } else {
                Image(systemName: "newspaper")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(Tint.blueText)
            }
        }
        .frame(width: size, height: size)
        .background(Tint.blueSoft, in: .circle)
        .accessibilityHidden(true)
    }
}

/// The page a story was written from, as a small white paper card inside the story.
struct FeedSourceCard: View {
    var source: FeedSource
    var date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                FeedSiteIcon(source: source, size: 24)
                Text(verbatim: source.siteName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(verbatim: FeedCopy.kind(source.kind))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 20)
                    .background(Color(.tertiarySystemFill), in: .capsule)
            }
            Text(verbatim: source.title)
                .font(.callout)
                .foregroundStyle(Color(.label))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                pill(FeedCopy.shortDate(date))
                ForEach(source.extraPills, id: \.self) { extra in
                    pill(extra)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A plain fill inside the story's glass block: no glass on glass, and a panel that is a warm
        // grey in light and a lifted grey in dark, never the flat black `systemBackground` was.
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Tint.line.opacity(0.8), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed.source")
    }

    private func pill(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption2)
            .foregroundStyle(Color(.secondaryLabel))
            .padding(.horizontal, 8)
            .frame(minHeight: 19)
            .background(Color(.secondarySystemFill).opacity(0.7), in: .capsule)
    }
}

/// The site's icon from the picture cache, or its first letter on Nivo's blue.
struct FeedSiteIcon: View {
    var source: FeedSource
    var size: CGFloat = 24
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .padding(size * 0.12)
            } else {
                Text(verbatim: monogram)
                    .font(Prominent.font(size: size * 0.46, relativeTo: .caption, .bold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Tint.blue)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.28, style: .continuous))
        .accessibilityHidden(true)
        .task(id: source.iconFile) {
            if let file = source.iconFile, image == nil {
                image = FeedImages.load(file)
            }
        }
    }

    private var monogram: String {
        let name = source.siteName.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(name.first.map(String.init) ?? "•").uppercased()
    }
}

/// A story's picture from the cache. The sample feed's pictures are drawn gradients, so screenshots
/// never need the network.
struct FeedPicture: View {
    var image: FeedImage
    var aspect: CGFloat = 16 / 9

    var body: some View {
        Group {
            if let file = image.localFile, let picture = FeedImages.load(file) {
                Color.clear
                    .aspectRatio(aspect, contentMode: .fit)
                    .overlay { Image(uiImage: picture).resizable().scaledToFill() }
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            } else if image.remoteURL.hasPrefix("sample://") {
                Color.clear
                    .aspectRatio(aspect, contentMode: .fit)
                    .overlay { sampleGround }
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
        .accessibilityHidden(true)
    }

    private var sampleGround: some View {
        ZStack {
            LinearGradient(colors: [Tint.blueSoft, Tint.blue.opacity(0.45)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color.white.opacity(0.22)).frame(width: 180).offset(x: 90, y: -70)
            Circle().fill(Color.white.opacity(0.14)).frame(width: 120).offset(x: -110, y: 70)
            Image(systemName: "photo")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.9))
        }
    }
}

/// Mounts the feed's hidden browser behind the page, so its web view belongs to a window while the
/// page is open. It is covered by the page's own backdrop and takes no touches.
private struct FeedWebHost: UIViewRepresentable {
    var view: WKWebView?

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        container.isUserInteractionEnabled = false
        if let view {
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(view)
        }
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
