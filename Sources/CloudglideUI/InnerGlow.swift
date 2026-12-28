import SwiftUI

/// The island while nothing waits for a yes: lit from inside its edge in the colors of the icon, blue from above and peach
/// from below, breathing slowly. Nothing leaves the pill. Look C in design/glow.html, with the same numbers. The S takes the
/// same light, see `MarkFrame.dawns`. Not orange, because orange means that something needs the owner.
struct InnerGlow: View {
    let radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    /// The dark behind it.
    static let glass = Color(red: 0.082, green: 0.078, blue: 0.098)
    /// How far in, how soft, and the color above and below. The wide one lies under the narrow one.
    private static let light: [(spread: CGFloat, blur: CGFloat, above: Color, below: Color)] = [
        (3, 11, Color(red: 0.247, green: 0.408, blue: 0.741), Color(red: 0.851, green: 0.502, blue: 0.345)),
        (1, 4.5, Color(red: 0.427, green: 0.604, blue: 0.941), Color(red: 1, green: 0.698, blue: 0.498))
    ]
    private static let edge = Gradient(colors: [Color(red: 0.561, green: 0.706, blue: 1), Color(red: 0.788, green: 0.702, blue: 0.812), Color(red: 1, green: 0.780, blue: 0.608)])
    static let dimmest = 0.62, breath = 3.4

    var body: some View {
        Group {
            // Without motion it stays at its brightest, so it is always seen.
            if reduceMotion { drawing } else {
                drawing.phaseAnimator([1, Self.dimmest]) { view, strength in view.opacity(strength) } animation: { _ in .easeInOut(duration: Self.breath) }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var drawing: some View {
        let strong = contrast == .increased
        return Canvas { context, size in
            let whole = CGRect(origin: .zero, size: size)
            context.clip(to: outline(whole, in: 0))
            func height(_ share: CGFloat) -> CGPoint { CGPoint(x: size.width / 2, y: size.height * share) }
            for (spread, blur, above, below) in Self.light {
                // Each fades out towards the other side.
                for (color, full, gone) in [(above, 0.08, 0.78), (below, 0.92, 0.22)] {
                    context.drawLayer { layer in
                        layer.addFilter(.blur(radius: blur))
                        var around = Path(whole.insetBy(dx: -60, dy: -60))
                        around.addPath(outline(whole, in: spread))
                        layer.fill(around, with: .linearGradient(Gradient(colors: [color, color.opacity(0)]), startPoint: height(full), endPoint: height(gone)), style: FillStyle(eoFill: true))
                    }
                }
            }
            let width: CGFloat = strong ? 2 : 1
            context.stroke(outline(whole, in: width / 2), with: .linearGradient(Self.edge, startPoint: height(0), endPoint: height(1)), lineWidth: width)
        }
    }

    private func outline(_ whole: CGRect, in distance: CGFloat) -> Path {
        RoundedRectangle(cornerRadius: max(0, radius - distance), style: .continuous).path(in: whole.insetBy(dx: distance, dy: distance))
    }
}
