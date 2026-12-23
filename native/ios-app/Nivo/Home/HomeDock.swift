import SwiftUI

/// Nivo's floating dock, the shape Muse's phone UI puts at the bottom: marks across a capsule, the
/// current page's mark in a filled circle. Muse's order is kept (chat, document, bulb, check, grid),
/// read as Nivo's pages, with the feed between the chat and the library: Chat, Feed, Library, Ideas,
/// Tasks, Spaces. The six are tabs, so a mark brings its page to the front. Nivo's own legacy Home
/// dashboard is not one of them and has no mark. On the pages the dock floats over the scrolling
/// page, so they leave `HomeMetrics.dockClearance` under their last row; on the chat page, the page
/// the app opens on, it sits under the message field as Muse's does.
struct HomeDock: View {
    var selected: HomeRoute
    var select: (HomeRoute) -> Void

    @Namespace private var ground
    @Environment(\.colorScheme) private var scheme

    private struct Item: Identifiable {
        var route: HomeRoute
        var symbol: String
        var title: LocalizedStringResource

        var id: HomeRoute { route }
    }

    /// The tabs' own order, so a mark and the page it brings forward cannot drift apart.
    private static let items: [Item] = HomeRoute.dockPages.compactMap { route -> Item? in
        switch route {
        case .chat: Item(route: .chat, symbol: "bubble.left", title: LocalizedStringResource("Chat"))
        case .feed: Item(route: .feed, symbol: "newspaper", title: LocalizedStringResource("Feed"))
        case .library: Item(route: .library, symbol: "doc.text", title: LocalizedStringResource("Library"))
        case .ideas: Item(route: .ideas, symbol: "lightbulb", title: LocalizedStringResource("Ideas"))
        case .tasks: Item(route: .tasks, symbol: "checkmark.circle", title: LocalizedStringResource("Tasks"))
        case .spaces: Item(route: .spaces, symbol: "square.grid.2x2", title: LocalizedStringResource("Spaces"))
        default: nil
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.items) { item in
                let on = item.route == selected
                Button { select(item.route) } label: {
                    ZStack {
                        if on {
                            Capsule()
                                .fill(scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.88))
                                .shadow(color: scheme == .dark ? .clear : Color.black.opacity(0.06), radius: 6, y: 2)
                                .frame(height: 44)
                                .padding(.horizontal, 4)
                                .matchedGeometryEffect(id: "ground", in: ground)
                        }
                        Image(systemName: item.symbol)
                            .font(.system(size: 20, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? Color(.label) : Color(.secondaryLabel))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: AppLocalization.text(item.title)))
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("home.dock.\(identifier(item.route))")
            }
        }
        .glassSurface(in: Capsule(), fallback: .card)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .animation(.smooth(duration: 0.28), value: selected)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.dock")
    }

    private func identifier(_ route: HomeRoute) -> String {
        switch route {
        case .chat: "chat"
        case .feed: "feed"
        case .library: "library"
        case .ideas: "ideas"
        case .tasks: "tasks"
        case .spaces: "spaces"
        default: "page"
        }
    }
}

extension View {
    /// Floats Home's dock over one of its pages, at the page's bottom edge.
    func homeDock(selected: HomeRoute, select: @escaping (HomeRoute) -> Void) -> some View {
        overlay(alignment: .bottom) {
            HomeDock(selected: selected, select: select)
                // A keyboard covers the dock as it covers the system's tab bars; the dock does not
                // ride up over the page's field.
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
    }
}
