import SwiftUI

/// The 0.5.3 companion: a warm-white, rounded character that peeks in from the bottom edge. It is
/// drawn from the same 256-point geometry as the app icon, so the mark on the Home Screen and the
/// one inside the app are the same character.
///
/// The internal visual direction gives it four jobs: the welcome, an empty state, a waiting state
/// and a small success note. It never covers the content it accompanies — place it at the bottom
/// edge of the card or page that carries it, and let that container clip it.
struct NivoCompanion: View {
    /// The face. Warm white on the indigo card, or the indigo itself on a warm page.
    var tint: Color = Tint.brandCream
    /// The eyes and the smile.
    var ink: Color = Tint.brandInk

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 256
            let origin = CGPoint(x: (size.width - 256 * scale) / 2,
                                 y: (size.height - 256 * scale) / 2)
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
            }

            // The body: one closed path, its bottom edge on the drawing box's bottom edge.
            var body = Path()
            body.move(to: point(51, 256))
            body.addLine(to: point(51, 181))
            body.addCurve(to: point(77, 133), control1: point(51, 157), control2: point(59, 142))
            body.addLine(to: point(77, 120))
            body.addCurve(to: point(87, 109), control1: point(77, 113), control2: point(81, 109))
            body.addCurve(to: point(103, 122), control1: point(94, 109), control2: point(99, 114))
            body.addCurve(to: point(153, 122), control1: point(119, 115), control2: point(137, 115))
            body.addCurve(to: point(169, 109), control1: point(157, 114), control2: point(162, 109))
            body.addCurve(to: point(179, 120), control1: point(175, 109), control2: point(179, 113))
            body.addLine(to: point(179, 133))
            body.addCurve(to: point(205, 181), control1: point(197, 142), control2: point(205, 157))
            body.addLine(to: point(205, 256))
            body.closeSubpath()
            context.fill(body, with: .color(tint))

            // Eyes.
            for x in [100.5, 144.5] {
                context.fill(Path(ellipseIn: CGRect(x: origin.x + x * scale,
                                                    y: origin.y + 163.5 * scale,
                                                    width: 11 * scale, height: 11 * scale)),
                             with: .color(ink))
            }

            // A short, restrained smile.
            var smile = Path()
            smile.move(to: point(120, 188))
            smile.addQuadCurve(to: point(136, 188), control: point(128, 195))
            context.stroke(smile, with: .color(ink),
                           style: StrokeStyle(lineWidth: 3 * scale, lineCap: .round))
        }
        .accessibilityHidden(true)
    }
}

/// The companion on the indigo card: the welcome and empty-state arrangement from the visual
/// direction. The caller supplies the words, so they stay in the catalog.
struct NivoBrandHero<Content: View>: View {
    /// The companion's side, in points. Its body stands on the card's bottom edge and the card is
    /// tall enough under the words to leave it room.
    var companionSide: CGFloat = 108
    @ViewBuilder var content: Content

    var body: some View {
        content
            .foregroundStyle(Tint.brandOnIndigo)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            // The whole companion band stays under the words, so its body (and the eyes and smile)
            // never cross the last line.
            .padding(.bottom, companionSide + 6)
            .background {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Tint.brandCard)
            }
            .overlay(alignment: .bottomTrailing) {
                NivoCompanion()
                    .frame(width: companionSide, height: companionSide)
                    .padding(.trailing, 14)
                    // The companion stands on the card's ground with its feet just inside the edge,
                    // so the card's clip never cuts it flat.
                    .padding(.bottom, 8)
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Tint.brandLine, lineWidth: 0.5)
            }
    }
}
