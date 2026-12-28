import SwiftUI

/// The parts of the setup window. The whole window is one sky, and it gets lighter with each step. See "Setup" in docs/design.md.
enum SetupLook {
    static let navy = Color(red: 0.11, green: 0.247, blue: 0.471), night = Color(red: 0.078, green: 0.137, blue: 0.247)
    static let card: CGFloat = 430, tiles: CGFloat = 560
}

/// Taller than the window, and moves up behind it.
struct SetupSky: View {
    let dawn: Double
    private static let colors = Gradient(stops: [
        .init(color: Color(red: 0.055, green: 0.122, blue: 0.259), location: 0), .init(color: SetupLook.navy, location: 0.26),
        .init(color: Color(red: 0.29, green: 0.439, blue: 0.706), location: 0.52), .init(color: Color(red: 0.835, green: 0.573, blue: 0.467), location: 0.82),
        .init(color: Color(red: 0.953, green: 0.741, blue: 0.549), location: 1)
    ])

    var body: some View {
        GeometryReader { room in
            LinearGradient(gradient: Self.colors, startPoint: UnitPoint(x: 0.445, y: 0), endPoint: UnitPoint(x: 0.555, y: 1))
                .frame(width: room.size.width, height: room.size.height * 2.1)
                .offset(y: -room.size.height * 1.1 * dawn)
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// The logo, with as many strokes lit as there are steps done.
struct SetupMark: View {
    let strokes: Int
    var body: some View {
        ZStack { ForEach(SkyMark.strokes.indices, id: \.self) { SkyStroke(index: $0).fill(.white).opacity($0 < strokes ? 1 : 0.26) } }
    }
}

/// White is the one button that goes on. The quiet ones are dark.
struct SkyButton: ButtonStyle {
    var quiet = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 15, weight: quiet ? .medium : .semibold)).foregroundStyle(quiet ? .white : SetupLook.navy)
            .fixedSize()
            .padding(.horizontal, 22).frame(height: 40)
            .background(Capsule().fill(quiet ? SetupLook.night.opacity(0.69) : .white)).contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Small print, readable at every height of the sun.
struct SkyNote: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12.5)).foregroundStyle(.white).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 13).fill(SetupLook.night.opacity(0.55)))
    }
}

extension View {
    fileprivate func onSky() -> some View {
        background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Ink.page).shadow(color: .black.opacity(0.32), radius: 16, y: 12))
    }
}

/// Everything that is asked on one page, line by line.
struct SetupCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            // The first line needs none above it.
            .overlay(alignment: .top) { Ink.page.frame(height: 1) }
            .padding(.vertical, 5).padding(.horizontal, 18)
            .frame(width: SetupLook.card)
            .foregroundStyle(Ink.text)
            .onSky()
    }
}

/// Pictures side by side in one card.
struct SetupTiles<Tile: View>: View {
    let count: Int
    @ViewBuilder let tile: (Int) -> Tile
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                tile(index).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .overlay(alignment: .leading) { if index > 0 { Ink.line.frame(width: 1) } }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: SetupLook.tiles)
        .foregroundStyle(Ink.text)
        .onSky()
    }
}

/// The island as it really looks, to get to know it.
struct PictureIsland: View {
    enum State: Equatable { case off, resting, listening, working(String), asking(String) }
    let state: State
    /// The owner's voice. Nil: a made-up one.
    var level: Float?
    /// In the light of "Bypass permissions".
    var bypasses = false
    @SwiftUI.State private var made: Float = 0
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var words: String? {
        switch state {
        case .working(let words), .asking(let words): words
        default: nil
        }
    }
    private var works: Bool { if case .working = state { true } else { false } }

    var body: some View {
        let hears = state == .listening, heard = level ?? made
        HStack(spacing: 0) {
            // Drawn on 64 points, with room around it.
            IslandMark(active: hears || words != nil, listening: hears, level: heard, floating: true, working: works, dawn: bypasses, off: state == .off)
                .frame(width: 30, height: 44)
            if hears { VoiceBars(level: heard, on: true).padding(.leading, 16) }
            if let words { Text(words.count > 40 ? words.prefix(39) + "\u{2026}" : words).font(.system(size: 13, weight: .medium)).foregroundStyle(IslandLook.text).lineLimit(1).padding(.leading, 9) }
        }
        .padding(.leading, words == nil ? 0 : 13).padding(.trailing, words == nil ? 0 : 17)
        .frame(width: words != nil ? nil : hears ? 108 : 56, height: 44)
        .fixedSize()
        .background(Capsule().fill(bypasses ? AnyShapeStyle(InnerGlow.glass) : AnyShapeStyle(IslandLook.glass))
            .overlay { if bypasses { InnerGlow(radius: 22) } else { Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.75) } }
            .shadow(color: .black.opacity(0.35), radius: 9, y: 6))
        .task(id: hears) {
            guard hears, level == nil, !reduced else { return }
            var time = 0.0
            while !Task.isCancelled {
                made = Float(0.12 + 0.3 * abs(sin(time * 2.3) * sin(time * 0.9 + 1)))
                time += 0.09
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words ?? (hears ? "Listening" : state == .resting ? "Resting" : "Off"))
    }
}

/// What the island does, one after the other: each is bright for a moment.
struct ListeningTiles: View {
    let always: Bool
    let word: String
    let key: String
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2.5)) { tick in
            let now = Int(tick.date.timeIntervalSinceReferenceDate / 2.5) % 3
            SetupTiles(count: 3) { index in
                tile(index).opacity(reduced || index == now ? 1 : 0.62)
            }
            .animation(reduced ? nil : .easeInOut(duration: 0.4), value: now)
        }
    }

    @ViewBuilder private func tile(_ index: Int) -> some View {
        switch index {
        case 0 where always: tile(.resting, "Resting", "Listens for the wake word \u{201C}\(word)\u{201D}", "or your own word")
        case 0: tile(.off, "Off", "The microphone is off")
        case 1: tile(.listening, "Listening", always ? "Say a task" : "After you press \(key)")
        default: tile(.working("Opening Gmail"), "Working", "Add more, or say \u{201C}stop\u{201D}")
        }
    }

    private func tile(_ state: PictureIsland.State, _ name: String, _ what: String, _ more: String? = nil) -> some View {
        VStack(spacing: 0) {
            PictureIsland(state: state).frame(height: 60)
            Text(name).font(.system(size: 15, weight: .semibold)).padding(.top, 12)
            Text(what).font(.system(size: 13)).foregroundStyle(Ink.quiet).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 5)
            if let more { Text(more).font(.system(size: 11.5)).foregroundStyle(Ink.quiet).padding(.top, 3) }
        }
        .padding(.top, 24).padding(.bottom, 20).padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }
}

/// One of two ways, as a picture to click on.
struct SetupChoice<Picture: View>: View {
    let title: String
    let detail: String
    let pick: @MainActor () -> Void
    @ViewBuilder let picture: Picture
    @State private var over = false

    var body: some View {
        Button(action: pick) {
            VStack(spacing: 0) {
                picture.frame(height: 48)
                Text(title).font(.system(size: 15, weight: .semibold)).padding(.top, 13)
                Text(detail).font(.system(size: 13.5)).foregroundStyle(Ink.quiet).multilineTextAlignment(.center).padding(.top, 3)
            }
            .padding(.top, 22).padding(.bottom, 17)
            .frame(width: 229)
            .foregroundStyle(Ink.text)
            .onSky()
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(.white.opacity(over ? 0.55 : 0), lineWidth: 3).padding(-3))
            .contentShape(RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .accessibilityAddTraits(.isButton)
    }
}

/// A key as it is on the keyboard.
struct Keycap: View {
    let text: String
    var body: some View {
        Text(text.replacingOccurrences(of: "Space", with: " Space")).font(.system(size: 16, weight: .semibold)).foregroundStyle(SetupLook.navy).padding(.horizontal, 15).frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 9).fill(.white).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color(red: 0.79, green: 0.83, blue: 0.886)))
                .background(RoundedRectangle(cornerRadius: 9).fill(Color(red: 0.725, green: 0.773, blue: 0.847)).offset(y: 3)))
    }
}
