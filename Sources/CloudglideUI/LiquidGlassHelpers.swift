import SwiftUI
import AppKit

/// Seven microphone samples travel as one animation vector. The final lane is padding, and the mark has six strokes.
struct GlideSignal: VectorArithmetic {
    var samples = SIMD8<Double>.zero
    static let zero = GlideSignal()
    static func + (a: Self, b: Self) -> Self { Self(samples: a.samples + b.samples) }
    static func - (a: Self, b: Self) -> Self { Self(samples: a.samples - b.samples) }
    mutating func scale(by rhs: Double) { samples *= rhs }
    var magnitudeSquared: Double { (samples * samples).sum() }

    /// A short, asymmetric history propagates out from the centre.
    /// Lower levels decay gently while consonants attack quickly.
    func heard(_ next: Float) -> Self {
        let old = samples
        let energy = sqrt(max(0, min(1, (Double(next) - 0.045) * 1.45)))
        let peak = max(energy, old[3] * 0.75)
        var values = old
        values[0] = old[1]
        values[1] = old[2]
        values[2] = old[3]
        values[3] = peak
        values[4] = (peak + old[3]) / 2
        values[5] = old[4]
        values[6] = old[5]
        return Self(samples: values)
    }
}

/// Skybreak's logo: six slanted strokes, a sun split across and slid apart into an S.
/// Same drawing as assets/logo.svg. Each stroke is (offset from the middle, left end, right end).
struct SkyMark: Shape {
    static let thickness = 8.3
    static let strokes: [(Double, Double, Double)] = [
        (-33, -11, 32), (-21.6, -22, 38), (-10.1, -27, 20), (10.1, -20, 27), (21.6, -38, 22), (33, -32, 11)
    ]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for index in Self.strokes.indices { path.addPath(Self.stroke(index, in: rect)) }
        return path
    }

    static func stroke(_ index: Int, in rect: CGRect) -> Path {
        let transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: rect.width / 100, y: rect.height / 100)
            .rotated(by: -30 * .pi / 180)
        let (offset, left, right) = strokes[index]
        var path = Path()
        path.addRoundedRect(in: CGRect(x: left, y: offset - 4.15, width: right - left, height: 8.3), cornerSize: CGSize(width: 4.15, height: 4.15))
        return path.applying(transform)
    }

    @MainActor static var menuIcon: NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(SkyMark().path(in: rect).cgPath)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// One stroke of the logo, in the same place.
struct SkyStroke: Shape {
    let index: Int
    func path(in rect: CGRect) -> Path { SkyMark.stroke(index, in: rect) }
}

@MainActor private final class MicEnvelope: ObservableObject {
    @Published var signal = GlideSignal.zero
}

public struct IslandMark: View {
    let active: Bool
    let listening: Bool
    let level: Float
    let floating: Bool
    let working: Bool
    let dawn: Bool
    let off: Bool
    @StateObject private var envelope = MicEnvelope()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(active: Bool, listening: Bool = false, level: Float = 0, floating: Bool = false, working: Bool = false, dawn: Bool = false, off: Bool = false) {
        self.active = active
        self.listening = listening
        self.level = level
        self.floating = floating
        self.working = working
        self.dawn = dawn
        self.off = off
    }
    @MainActor public static var menuIcon: NSImage { SkyMark.menuIcon }
    public var body: some View {
        let meter = listening && !reduceMotion
        ListeningForm(hearing: listening && !working ? 1 : 0, signal: envelope.signal, working: working ? 1 : 0, dawn: dawn ? 1 : 0, off: off ? 1 : 0)
            .animation(reduceMotion ? nil : .smooth(duration: 0.48), value: working)
            .animation(reduceMotion ? nil : .smooth(duration: 0.48), value: dawn)
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: off)
            .scaleEffect(floating ? 1.0 : 0.64)
            .frame(width: floating ? 64 : 41, height: floating ? 64 : 26)
            .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: listening)
            .animation(reduceMotion ? nil : .smooth(duration: 0.23), value: active)
            .onChange(of: meter, initial: true) { _, enabled in
                if !enabled {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
                        envelope.signal = .zero
                    }
                }
            }
            .onChange(of: level) { _, next in
                guard meter else { return }
                let heard = envelope.signal.heard(next)
                withAnimation(.smooth(duration: heard.samples[3] > envelope.signal.samples[3] ? 0.065 : 0.105)) {
                    envelope.signal = heard
                }
            }
            .accessibilityHidden(true)
    }
}

struct IslandSurface: View {
    let radius: CGFloat
    let awake: Bool
    /// While nothing waits for a yes.
    var warm = false
    @Environment(\.accessibilityReduceTransparency) var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let highContrast = contrast == .increased
        ZStack {
            if #available(macOS 26, *), !opaque {
                Color.clear.glassEffect(.regular, in: shape)
            } else if !opaque {
                shape.fill(.ultraThinMaterial)
            }
            shape.fill((warm ? InnerGlow.glass : IslandLook.glass).opacity(opaque ? 1 : 0.86))
                .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
            if highContrast {
                shape.strokeBorder(.white.opacity(0.72), lineWidth: 1)
            } else {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.36), .white.opacity(0.12), .white.opacity(0.21)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.75
                )
                .opacity(awake ? 1 : 0.68)
            }
        }
        .allowsHitTesting(false)
    }
}
