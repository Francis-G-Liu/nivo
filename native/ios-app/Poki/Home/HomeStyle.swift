import SwiftUI

/// The sizes Home's pages share: the page margin, the cards' corners and the space between blocks.
enum HomeMetrics {
    static let margin: CGFloat = 20
    static let cardRadius: CGFloat = 26
    static let gap: CGFloat = 14
    /// The room a Home page leaves under its last row for the floating dock (58 points high, 10 above
    /// the safe area, and a gap over it), so nothing scrolls its end underneath.
    static let dockClearance: CGFloat = 112
}

/// A card on Home and its pages: the system's material, a hairline and the soft shadow Poki's floating
/// cards carry. Not glass: glass is for controls over content, and these are the content.
struct HomeCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: HomeMetrics.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: HomeMetrics.cardRadius, style: .continuous)
                    .strokeBorder(Tint.line.opacity(0.7), lineWidth: 0.5)
            }
            .shadow(color: Tint.bubbleShadow, radius: 12, y: 4)
    }
}

/// A section's heading with an optional way to see the whole list.
struct HomeSectionHeader: View {
    var title: LocalizedStringKey
    var actionTitle: LocalizedStringKey?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color(.label))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let action, let actionTitle {
                Button(action: action) {
                    HStack(spacing: 2) {
                        Text(actionTitle)
                        Image(systemName: "chevron.right").font(.caption.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Tint.blueText)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, HomeMetrics.margin)
    }
}

/// A filter or suggestion pill: Poki's blue while it is the chosen one.
struct HomeChip: View {
    private var label: Text
    private var symbol: String?
    private var selected: Bool
    private var action: () -> Void

    /// A chip whose words are translated.
    init(_ title: LocalizedStringKey, symbol: String? = nil, selected: Bool = false, action: @escaping () -> Void) {
        label = Text(title)
        self.symbol = symbol
        self.selected = selected
        self.action = action
    }

    /// A chip whose words are data (a shortcut's sentence, a filter's name): shown as they are.
    init(text title: String, symbol: String? = nil, selected: Bool = false, action: @escaping () -> Void) {
        label = Text(verbatim: title)
        self.symbol = symbol
        self.selected = selected
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.caption.weight(.semibold)) }
                label.font(.subheadline.weight(.medium))
            }
            .foregroundStyle(selected ? Color.white : Color(.label))
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(selected ? Tint.blue : Color(.secondarySystemFill), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A row of chips that scrolls sideways when it must.
struct HomeChipRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content }
                .padding(.horizontal, HomeMetrics.margin)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// The progress line under a goal: Poki's blue on the quiet fill.
struct HomeProgressBar: View {
    var value: Double
    var tint: Color = Tint.blue
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 6

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(.tertiarySystemFill))
                Capsule()
                    .fill(tint)
                    .frame(width: max(0, min(1, value)) * geometry.size.width)
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue(Text(verbatim: "\(Int((value * 100).rounded()))%"))
    }
}

/// What a page shows when it has nothing yet: an icon and a line about what would appear.
struct HomeEmptyCard: View {
    var symbol: String
    var title: LocalizedStringKey
    var message: LocalizedStringKey

    var body: some View {
        HomeCard {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Tint.blueText)
                    .frame(width: 44, height: 44)
                    .background(Tint.blueSoft, in: .circle)
                Text(title).font(.headline).multilineTextAlignment(.center)
                Text(message).font(.subheadline).foregroundStyle(Color(.secondaryLabel)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}

/// A space's picture: a gradient drawn here, with the kind's symbol. Nothing is downloaded or copied.
struct SpaceArt: View {
    var kind: SpaceKind
    var size: CGFloat
    var corner: CGFloat?

    var body: some View {
        ZStack {
            LinearGradient(colors: kind.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(Color.white.opacity(0.18))
                .frame(width: size * 0.8)
                .offset(x: size * 0.3, y: -size * 0.36)
            Circle()
                .fill(Color.white.opacity(0.10))
                .frame(width: size * 0.5)
                .offset(x: -size * 0.36, y: size * 0.3)
            Image(systemName: kind.symbol)
                .font(.system(size: size * 0.32, weight: .semibold))
                .foregroundStyle(Color.white)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner ?? size * 0.24, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// An idea's icon: its symbol on the soft ground of its colour.
struct IdeaIcon: View {
    var idea: IdeaItem
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: idea.symbol)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(idea.tint.color)
            .frame(width: size, height: size)
            .background(idea.tint.soft, in: .circle)
            .accessibilityHidden(true)
    }
}

/// The primary action on a Home page: Poki's blue capsule, white words.
struct HomePrimaryButton: View {
    var title: LocalizedStringKey
    var symbol: String?
    var enabled = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.subheadline.weight(.semibold)) }
                Text(title).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 36)
            .background(Tint.blue, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }
}

/// "3 天前", in the app's language, for the last time a space ran or a memory changed.
enum HomeRelative {
    static func text(_ date: Date, now: Date = .now) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = AppLocalization.locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
