import SwiftUI
import UIKit

/// Sizing for custom icon controls that share space with scrolling content.
struct CompactControlMetrics: DynamicProperty {
    @ScaledMetric(relativeTo: .body) private var scale = 1.0
    var base: CGFloat = 48
    var maximum: CGFloat = 56

    var side: CGFloat { min(maximum, max(44, base * scale)) }
}

/// The app's own colours (ESP-326 prototype, theme.ts), each one a light and a dark value. Blue belongs
/// to Nivo: the bear, the task card while it has the phone, the links to what it can do. Amber is your
/// turn, green is done, red is a problem. Surfaces, text and separators are the system's own semantic
/// colours, so they follow Increase Contrast and elevated sheets as the system's apps do.
enum Tint {
    /// Nivo's primary brand colour: deep indigo #303456 (0.5.3 palette).
    static let blue = Color(hex: 0x303456)
    /// The asleep image's background: deep indigo black.
    static let night = Color(hex: 0x14162A)
    static let blueSoft = Color(light: 0xECEDF4, dark: 0x24273F)
    /// Brand words on the page: indigo in light, pale indigo in dark, for contrast.
    static let blueText = Color(light: 0x303456, dark: 0xC8CAE6)
    static let blueLine = Color(light: 0xD2D4E4, dark: 0x3E4266)

    static let amber = Color(hex: 0xFFB020)
    static let amberSoft = Color(light: 0xFFF4DC, dark: 0x33270A)
    static let amberInk = Color(light: 0x7A4B00, dark: 0xFFD280)
    static let amberLine = Color(light: 0xF6DFAE, dark: 0x5C4410)

    static let green = Color(hex: 0x1FB86A)
    static let greenSoft = Color(light: 0xE4F6EC, dark: 0x0D2E1D)
    static let greenInk = Color(light: 0x0E6B3C, dark: 0x74E3A8)

    static let red = Color(light: 0xE5484D, dark: 0xF2555A)
    static let redSoft = Color(light: 0xFDECEC, dark: 0x3A1517)
    static let redInk = Color(light: 0x8C1D22, dark: 0xFFA3A6)

    /// Your own solid buttons (Hold to Allow, Done): ink in light, white in dark.
    static let solid = Color(.label)
    static let onSolid = Color(.systemBackground)
    /// Your bubble and the quiet fills: grey, never blue.
    static let fill = Color(.secondarySystemBackground)
    /// A hairline around a blue block in dark, where a shadow would read as a glow; nothing in light.
    static let ring = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.18) : .clear })
    /// The soft shadow under a brand block in light (indigo at 18 %); none in dark.
    static let blueShadow = Color(UIColor { $0.userInterfaceStyle == .dark ? .clear : UIColor(hex: 0x303456).withAlphaComponent(0.18) })
    /// The conversation's page: warm white in light, deep indigo black in dark.
    static let page = Color(light: 0xFFF9F2, dark: 0x14162A)
    /// The conversations drawer: warm off-white in light, deep indigo in dark.
    static let sidebar = Color(light: 0xF6F2EB, dark: 0x181A2E)
    /// The drawer's selected row, a breath of Nivo's indigo.
    static let sidebarSelected = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0xC8CAE6).withAlphaComponent(0.14) : UIColor(hex: 0x303456).withAlphaComponent(0.08) })
    /// The drawer's faint day headings, an indigo grey.
    static let sidebarHeading = Color(light: 0x6E7185, dark: 0x8F94AD)
    /// The Settings gear in the drawer: deep indigo in light, pale indigo in dark.
    static let sidebarInk = Color(light: 0x303456, dark: 0xC8CAE6)
    /// The round ground of Nivo's picture in the top bar.
    static let portrait = Color(light: 0xECEDF4, dark: 0x24273F)
    /// The shadow under Nivo's white bubble (0 2 12, ink at 5 %); none in dark.
    static let bubbleShadow = Color(UIColor { $0.userInterfaceStyle == .dark ? .clear : UIColor(hex: 0x11191C).withAlphaComponent(0.05) })
    /// Words on the home page's gradient, each measured there for contrast (ESP-376's table, 5.3 to 7.8
    /// against the least favourable pixels): the line under the title, the message field's
    /// placeholder, and the line under the bear when it rests.
    static let homeSecondary = Color(light: 0x5F676C, dark: 0x8E959A)
    static let homePlaceholder = Color(light: 0x3D4549, dark: 0xC7CCD6)
    static let homeNote = Color(light: 0x444C51, dark: 0xC7CCD6)
    /// The hairline around a card and around a picture on it: the prototype's line (#EEEEF0, #25282D),
    /// which is the system's lightest grey but one.
    static let line = Color(.systemGray5)

    // MARK: 0.5.3 brand

    // The internal visual direction for 0.5.3 (Nivo iOS 内部 UI 视觉方向): one palette inherited from
    // the new app icon. The deep indigo carries titles, navigation and primary buttons; the warm
    // white carries pages and the companion; the ink draws the companion's eyes and smile. Neutral
    // greys stay for secondary words, borders and quiet areas.

    /// The app icon's ground: deep indigo #303456.
    static let brandIndigo = Color(hex: 0x303456)
    /// The app icon's face: warm white #FFF9F2, for pages and the companion.
    static let brandCream = Color(hex: 0xFFF9F2)
    /// The app icon's features: ink #353044, for the companion's eyes and smile.
    static let brandInk = Color(hex: 0x353044)
    /// Words and symbols on the indigo ground.
    static let brandOnIndigo = Color(hex: 0xFFF9F2)
    /// A page ground that carries the brand: warm white in light, a deep indigo black in dark.
    static let brandPage = Color(light: 0xFFF9F2, dark: 0x14162A)
    /// A card or block that carries the brand's indigo, a touch lighter in dark so it separates
    /// from the page.
    static let brandCard = Color(light: 0x303456, dark: 0x272A47)
    /// Secondary words on the warm page, kept above 4.5 to 1 against it in both schemes.
    static let brandSecondary = Color(light: 0x5A5E72, dark: 0xB9BDD0)
    /// The hairline around a brand card: indigo at low strength in light, warm white in dark.
    static let brandLine = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(hex: 0xFFF9F2).withAlphaComponent(0.16)
        : UIColor(hex: 0x303456).withAlphaComponent(0.12) })
    /// A quiet indigo fill for chips and secondary buttons on the warm page.
    static let brandSoft = Color(light: 0xECEDF4, dark: 0x24273F)
    /// Link words and small accents: the indigo in light, a pale indigo that keeps its contrast on
    /// the dark page. Indigo itself is too dark to read on the dark ground.
    static let brandLinkText = Color(light: 0x303456, dark: 0xC8CAE6)
}

extension Color {
    /// One colour with a light and a dark value.
    init(light: UInt32, dark: UInt32) {
        self.init(UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
