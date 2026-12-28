import CloudglideCore
import CloudglideMacOS
import SwiftUI

/// Settings, Appearance: a small screen with the island on it. A click on a place moves it there, and the switches below show on it too.
struct AppearancePage: View {
    @ObservedObject var vm: CloudglideViewModel
    @ObservedObject private var dock = DockVisibility.shared

    var body: some View {
        PageHead("Position")
        SmallScreen(vm: vm).padding(.bottom, 12)
        Line(title: "Particles") { Switch(name: "Particles", on: $vm.showsParticles) }
        Line(title: "Skybreak cursor") { Switch(name: "Skybreak cursor", on: $vm.ownCursor) }
        Line(title: "Dock icon") { Switch(name: "Dock icon", on: Binding(get: { !dock.isHidden }, set: { dock.setHidden(!$0) })) }
    }
}

private struct SmallScreen: View {
    @ObservedObject var vm: CloudglideViewModel
    @Environment(\.accessibilityReduceMotion) private var reduced
    private static let places: [(IslandPositionPreset, Alignment, String)] = [
        (.topCenter, .top, "Top"), (.bottomLeft, .bottomLeading, "Bottom left"), (.bottomCenter, .bottom, "Bottom"), (.bottomRight, .bottomTrailing, "Bottom right")
    ]

    var body: some View {
        ZStack {
            Ink.lowDawn
            if vm.showsParticles, let place = Self.places.first(where: { $0.0 == vm.islandPosition }) { Dust(around: place.1).transition(.opacity) }
            if vm.ownCursor {
                Pointer().fill(Color(white: 0.115)).overlay(Pointer().stroke(.white, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round)))
                    .frame(width: 14, height: 17).offset(x: 86, y: -4).transition(.opacity)
            }
            ForEach(Self.places, id: \.2) { preset, place, name in
                spot(preset, name).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: place)
            }
            .padding(16)
        }
        .frame(height: 244)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(reduced ? nil : .easeOut(duration: 0.2), value: vm.islandPosition)
        .animation(reduced ? nil : .easeOut(duration: 0.2), value: vm.showsParticles)
        .animation(reduced ? nil : .easeOut(duration: 0.2), value: vm.ownCursor)
    }

    private func spot(_ preset: IslandPositionPreset, _ name: String) -> some View {
        // A capsule this short draws a line at both ends of its border.
        let on = vm.islandPosition == preset, round = RoundedRectangle(cornerRadius: 18, style: .circular)
        return Button { vm.setIslandPosition(preset) } label: {
            ZStack {
                if on {
                    round.fill(vm.actsWithoutAsking ? InnerGlow.glass : Color(white: 0.067))
                    if vm.actsWithoutAsking { InnerGlow(radius: 18) } else { round.inset(by: 0.375).stroke(.white.opacity(0.3), lineWidth: 0.75) }
                    SkyMark().fill(.white.opacity(0.94)).frame(width: 26, height: 26)
                } else {
                    round.fill(.white.opacity(0.12)).overlay(round.inset(by: 0.75).stroke(.white.opacity(0.62), lineWidth: 1.5))
                }
            }
            .frame(width: 48, height: 36)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The island's drift, standing still. The same streaks each time.
private struct Dust: View {
    let around: Alignment

    var body: some View {
        Canvas { context, size in
            var seed = 7
            func next() -> Double {
                seed = seed * 16_807 % 2_147_483_647
                return Double(seed) / 2_147_483_647
            }
            let width = Double(size.width), height = Double(size.height)
            let midX: Double = around.horizontal == .leading ? 40 : around.horizontal == .trailing ? width - 40 : width / 2
            let midY: Double = around.vertical == .top ? 34 : height - 34
            for _ in 0..<430 {
                let angle: Double = next() * 2 * Double.pi, out: Double = pow(next(), 0.62)
                let wide: Double = 1 + 0.28 * sin(angle * 2 + 1) + 0.16 * sin(angle * 3 + 4), far: Double = out * wide
                let x: Double = midX + cos(angle) * 118 * far, y: Double = midY + sin(angle) * 46 * far
                let length: Double = 1.2 + next() * 2.2, strength: Double = 0.16 + 0.62 * next() * (1 - out * 0.55)
                let turn: Double = (sin(x / 19) + cos(y / 11)) * 16
                var streak = context
                streak.translateBy(x: x, y: y)
                streak.rotate(by: .degrees(turn))
                streak.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: length, height: 0.8), cornerRadius: 0.4), with: .color(.white.opacity(strength)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct Pointer: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.24, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.53, y: rect.minY + rect.height * 0.69))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.63))
            path.closeSubpath()
        }
    }
}
