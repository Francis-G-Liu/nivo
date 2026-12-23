import SwiftUI
import UIKit

// The pieces every screen is drawn from, in the website's design language (ESP-139 final boards 01,
// 03 and 04: the blue page, glass cards and white capsule buttons; long lists are white cards on the
// blue). Colours come from `Site` (Shared/ActivityTheme.swift), the one token table the Live Activity
// uses too. Type is Allo (Shared/Typeface.swift); Chinese falls back to PingFang by itself.

/// A board's weight. The boards were drawn in Geist; Allo stands in for it at the same weights.
enum SiteWeight {
    case regular, medium, semibold, bold
    /// Weight 800: the boards' display type.
    case heavy

    var weight: Font.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        }
    }
}

extension View {
    /// Allo at a size and line height from the boards, with letter spacing in em.
    func site(_ size: CGFloat, _ weight: SiteWeight = .regular, line: CGFloat? = nil, tracking em: CGFloat = 0) -> some View {
        font(Self.systemFont(size, weight))
    }

    /// The text style nearest to a board size, so Dynamic Type applies; the large lines in Allo
    /// Rounded, the rest in Allo Text.
    static func systemFont(_ size: CGFloat, _ weight: SiteWeight) -> Font {
        let style: Font.TextStyle = switch size {
        case 26...: .title
        case 20..<26: .title3
        case 16.5..<20: .body
        case 14.5..<16.5: .subheadline
        case 12.5..<14.5: .footnote
        default: .caption
        }
        if style == .title { return .alloRounded(.title, .bold) }
        switch weight {
        case .regular: return .allo(style)
        case .medium: return .allo(style, .medium)
        case .semibold, .bold, .heavy: return .allo(style, .semibold)
        }
    }

    /// SF Mono, for addresses, codes and countdowns.
    func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        font(.system(size: size, weight: weight, design: .monospaced))
    }

    /// A glass card on the blue page: white 8 %, a 1 pt white edge that is brighter along the top.
    /// A grouped section's card, as an inset grouped list draws it.
    func glassCard(_ radius: CGFloat = 10, fill: Color = Site.glass) -> some View {
        background(fill, in: .rect(cornerRadius: 10, style: .continuous))
    }

    /// The same card, for lists.
    func whiteCard(_ radius: CGFloat = 10) -> some View {
        background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 10, style: .continuous))
    }
}

/// A row inside a white card: the title, a grey value and a chevron when it goes somewhere.
struct WhiteRow<Trailing: View>: View {
    var title: LocalizedStringKey
    var titleColor: Color = Site.text
    var divider = true
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 8) {
            Text(title).site(17, line: 22).foregroundStyle(titleColor).frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.vertical, 12).padding(.horizontal, 16)
        .contentShape(.rect)
        .overlay(alignment: .bottom) { if divider { Site.hair.frame(height: 1) } }
    }
}

extension WhiteRow where Trailing == EmptyView {
    init(title: LocalizedStringKey, titleColor: Color = Site.text, divider: Bool = true) {
        self.init(title: title, titleColor: titleColor, divider: divider) { EmptyView() }
    }
}

/// The boards' switch: on is a white track with a blue knob; off is a glass track with a white knob.
struct SiteToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch)
    }
}

/// The bear, round.
struct BearAvatar: View {
    var size: CGFloat
    var body: some View {
        Image("Bear").resizable().scaledToFill().frame(width: size, height: size).clipShape(.circle)
            .accessibilityHidden(true)
    }
}

/// Numbered instructions in a glass card (setup) or a white card (a proxy app's steps).
struct NumberedLines: View {
    var lines: [String]
    var onWhite = false
    var body: some View {
        VStack(alignment: .leading, spacing: onWhite ? 10 : 12) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                HStack(alignment: .firstTextBaseline, spacing: onWhite ? 8 : 10) {
                    Text(verbatim: "\(i + 1).").site(onWhite ? 14 : 15, line: onWhite ? 19 : 21)
                        .foregroundStyle(onWhite ? Site.text3 : Site.c4)
                        .frame(width: onWhite ? 14 : 18, alignment: .trailing)
                    Text(LocalizedStringKey(line)).site(onWhite ? 14 : 15, line: onWhite ? 19 : 21)
                        .foregroundStyle(onWhite ? Site.text2 : Color(.label))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Lets a page with its own back link keep the edge swipe back.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }
    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { viewControllers.count > 1 }
}
