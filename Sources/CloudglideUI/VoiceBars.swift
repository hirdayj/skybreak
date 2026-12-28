import SwiftUI

/// The owner's voice, next to the S while it listens. Quiet: five dots that stay still, so nothing is drawn for nothing.
struct VoiceBars: View {
    let level: Float
    let on: Bool
    /// In the light of the dawn, blue would be lost.
    var warm = false
    @State private var signal = GlideSignal.zero
    @Environment(\.accessibilityReduceMotion) private var reduced
    private static let shape = [0.6, 0.85, 1, 0.8, 0.55]

    static func height(_ index: Int, _ signal: GlideSignal) -> CGFloat { 3.5 + 18.5 * min(1, max(0, signal.samples[index + 1])) * shape[index] }

    var body: some View {
        HStack(spacing: 3.5) {
            ForEach(Self.shape.indices, id: \.self) { index in
                Capsule().fill(warm ? Color(red: 0.91, green: 0.87, blue: 0.90) : Color(red: 0.65, green: 0.81, blue: 1))
                    .frame(width: 3, height: Self.height(index, signal))
            }
        }
        .frame(height: 24)
        .onChange(of: level) { _, next in
            guard on, !reduced else { return }
            let heard = signal.heard(next)
            withAnimation(.smooth(duration: heard.samples[3] > signal.samples[3] ? 0.065 : 0.105)) { signal = heard }
        }
        .onChange(of: on) { if !on { withAnimation(reduced ? nil : .smooth(duration: 0.24)) { signal = .zero } } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
