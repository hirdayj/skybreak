import SwiftUI
import AppKit
import CloudglideCore
import CloudglideProviders
import CloudglideMacOS

/// A single source of truth for the Settings switch and both AppKit menus.
@MainActor public final class DockVisibility: ObservableObject {
    public static let shared = DockVisibility()
    private static let key = "hideDockIcon"
    @Published public private(set) var isHidden = false

    private init() {}

    public func restore(in app: NSApplication) {
        let hidden = UserDefaults.standard.bool(forKey: Self.key)
        app.setActivationPolicy(hidden ? .accessory : .regular)
        isHidden = app.activationPolicy() == .accessory
    }

    public func setHidden(_ hidden: Bool) {
        guard NSApp.setActivationPolicy(hidden ? .accessory : .regular) else {
            NSSound.beep()
            return
        }
        isHidden = hidden
        UserDefaults.standard.set(hidden, forKey: Self.key)
    }
}

public struct FloatingIslandView: View {
    @ObservedObject public var vm: CloudglideViewModel
    @ObservedObject private var island: IslandState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    @GestureState private var pressing = false
    @State private var pressedAt: Date?
    @State private var hints = false

    public init(vm: CloudglideViewModel) {
        self.vm = vm
        island = vm.island
    }

    private var busy: Bool { vm.islandIsBusy }
    /// The light of "Act without asking". It fills while the S is held, and goes out when it is let go too early.
    private var lit: Bool { pressing && !busy ? !vm.actsWithoutAsking : vm.actsWithoutAsking }
    private var lighting: Animation? { reduceMotion ? nil : pressing ? .easeIn(duration: Self.holdFor) : .easeOut(duration: 0.25) }
    private var active: Bool { busy || vm.isListening || vm.microphoneStarting || vm.isWorkingItOut }

    /// Nobody is heard, also not for the wake word.
    private var isOff: Bool { !active && !vm.asleep }

    private var label: String { vm.islandLabel }

    public var body: some View {
        dock
    }

    private var dock: some View {
        let shape = IslandShape(vm, hovering: vm.hovered || voiceOver)
        let atTop = vm.islandOpensDown
        let anchor: Alignment = atTop ? .top : .bottom
        // The bar is 44 high on a place of 40, and 8 around it still counts as pointing at it.
        let inset: CGFloat = FloatingIslandWindowController.collapsedBottomPadding - 2 - 8
        let shift = vm.islandShift(shape)
        return ZStack(alignment: anchor) {
            pill(shape, anchor: anchor)
                .padding(8)
                .contentShape(Rectangle())
                .contextMenu {
                    if !vm.isExpanded && vm.pendingConfirmation == nil {
                        if vm.isListening || vm.microphoneStarting {
                            Button(vm.micButton.title, systemImage: "stop.fill") { vm.micOff() }
                        } else {
                            Button("Talk", systemImage: "mic") { vm.toggleVoiceListening() }
                        }
                        Button("Type", systemImage: "keyboard") { vm.openComposer() }
                        Divider()
                        Button("Settings", systemImage: "gearshape") { vm.openSettings() }
                        Button("Put the island back in the middle", systemImage: "align.horizontal.center") { vm.centerIsland() }
                        Divider()
                        Button("Hide the island", systemImage: "eye.slash") { vm.hideToBackground() }
                    }
                }
                .onHover { inside in
                    guard inside != vm.hovered else { return }
                    vm.hovered = inside
                }
            // Under the island, or above it at the bottom of the screen.
            if shape.kind != .missing {
                ZStack {
                    IslandNote(vm: vm)
                    if let kept = vm.keptForLater, !kept.isTucked, vm.ambientToast == nil, !vm.islandIsBusy, !vm.isExpanded {
                        KeptNote(kept: kept, goOn: vm.goOnWithKept, drop: vm.dropKept)
                    } else if hints, shape.kind == .hover, vm.ambientToast == nil, vm.actsWithoutAsking || HoldHint.isNew { HoldHint(acts: vm.actsWithoutAsking, word: vm.asleep ? vm.wakeWord.name : nil).transition(.opacity) }
                }
                .padding(atTop ? .top : .bottom, shape.height + 18)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hints)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: vm.ambientToast)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: vm.keptForLater)
        // Only for somebody who stays. On the way to a button it would be in the way.
        .task(id: vm.hovered) {
            hints = false
            guard vm.hovered else { return }
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            hints = true
            // Gone before it could be read, it doesn't count.
            do { try await Task.sleep(for: .milliseconds(1_200)) } catch { return }
            if IslandShape(vm).kind == .hover, !vm.actsWithoutAsking { HoldHint.wasRead() }
        }
        .offset(x: shift)
        .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: shift)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: anchor)
        .padding(atTop ? .top : .bottom, inset)
        .preferredColorScheme(.dark)
        .tint(.white)
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }

    private func pill(_ shape: IslandShape, anchor: Alignment) -> some View {
        let outline = RoundedRectangle(cornerRadius: shape.radius, style: .continuous)
        let animation: Animation? = reduceMotion ? nil : .smooth(duration: 0.32)
        let snapped = vm.isDraggingIsland && vm.isSnappedToCenter
        // One box for whatever is in it. Without it, SwiftUI gives every case of the switch its own glass and its own S,
        // and going from one to the other puts a new island in place of the old one instead of letting it grow.
        return ZStack(alignment: anchor) { content(shape, anchor: anchor) }
            .frame(width: shape.width, height: shape.height, alignment: anchor)
            .clipShape(outline)
            .background {
                IslandSurface(radius: shape.radius, awake: true, warm: lit)
                    .shadow(color: .black.opacity(vm.isExpanded ? 0 : 0.18), radius: 7, y: 3)
                    .overlay { outline.strokeBorder(.white.opacity(snapped ? 0.42 : 0), lineWidth: 1).allowsHitTesting(false) }
                    // Always visible while nothing waits for a yes.
                    .overlay { ZStack { if lit { InnerGlow(radius: shape.radius).transition(.opacity) } }.animation(lighting, value: lit) }
            }
            .overlay(alignment: .center) { mark(shape) }
            // On a bar all of it is the button.
            .overlay(alignment: .center) {
                if shape.isCard {
                    let place = spot(shape)
                    Button { vm.clickS() } label: { Color.clear.frame(width: 44, height: 44).contentShape(Rectangle()) }
                        .buttonStyle(StillStyle()).offset(x: place.x, y: place.y)
                        .accessibilityLabel(vm.micButton.title).help(vm.micButton.title)
                }
            }
            // In the same corner of every card, and only while there is something to stop. A question has its own two buttons.
            .overlay(alignment: .topTrailing) {
                if busy, shape.kind == .answer || shape.kind == .working && shape.isCard { IslandIcon(symbol: "stop.fill", title: "Stop · Esc", action: vm.stopOrPause).padding(13).transition(.opacity) }
            }
            .animation(animation, value: shape.kind)
            .animation(animation, value: shape.width)
            .animation(animation, value: shape.height)
    }

    @ViewBuilder private func content(_ shape: IslandShape, anchor: Alignment) -> some View {
        // A card has its full size from the start. The island opens over it, so nothing in it slides.
        switch shape.kind {
        case .working where shape.isCard: card(shape) { IslandCard(vm: vm, island: island, shape: shape) }
        case .rest, .hover, .listening, .working: bar(shape).frame(height: IslandShape.bar).frame(maxHeight: .infinity, alignment: anchor)
        case .asking: if let request = vm.pendingConfirmation { card(shape) { IslandAsking(vm: vm, request: request, rows: shape.rows) } }
        case .missing: if let words = IslandMissing.Words(vm) { card(shape) { IslandMissing(vm: vm, words: words) } }
        case .answer:
            if let answer = island.answer {
                card(shape) { IslandAnswer(vm: vm, text: answer, from: island.answerIsFrom, choices: island.choices, under: shape.under) }
            } else if let ended = island.justEnded {
                card(shape) { IslandAnswer(vm: vm, text: ended.title, from: "\(ended.steps) steps", choices: [], under: nil) }
            }
        case .typing: card(shape) { IslandTyping(vm: vm) }
        }
    }

    private func card(_ shape: IslandShape, @ViewBuilder _ inside: () -> some View) -> some View {
        inside().frame(width: shape.width, height: shape.height).transition(.opacity)
    }

    /// The logo, always the same one, so that it glides from place to place. On a card it is at the same height as the title.
    private func mark(_ shape: IslandShape) -> some View {
        let place = spot(shape)
        return IslandMark(active: active, listening: vm.isListening, level: vm.audioLevel, floating: true,
                          working: busy, dawn: lit, off: isOff && [.rest, .hover].contains(shape.kind))
            .offset(x: place.x, y: place.y)
            // As long as the island itself, or the S would dip on the way.
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: place)
            .allowsHitTesting(false)
    }

    /// Where the S is, from the middle.
    private func spot(_ shape: IslandShape) -> CGPoint {
        switch shape.kind {
        case .typing: CGPoint(x: -shape.width / 2 + 32, y: shape.height / 2 - 28)
        case .asking, .missing, .answer: CGPoint(x: -shape.width / 2 + 32, y: -shape.height / 2 + 28)
        case .working: shape.isCard ? CGPoint(x: -shape.width / 2 + 32, y: -shape.height / 2 + 28) : CGPoint(x: -shape.width / 2 + 28, y: 0)
        case .listening: CGPoint(x: -26, y: 0)
        default: .zero
        }
    }

    /// One line: what it is doing, with a button at each end. The buttons are always there and only fade,
    /// because one that is put in late would slide across the edge.
    private func bar(_ shape: IslandShape) -> some View {
        let hovering = shape.kind == .hover, working = shape.kind == .working, mic = vm.micButton
        let side = shape.width / 2 - 22
        return Button(action: letGo) { ZStack {
            HStack(spacing: 6) {
                if vm.showsDone { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(IslandLook.green) }
                Text(label).lineLimit(1).truncationMode(.tail)
                if busy { Waited(since: island.since) }
            }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(IslandLook.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 52).padding(.trailing, busy ? 46 : 18)
                .id(label)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 5)))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: label)
                .opacity(working ? 1 : 0)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle()) }
        // A button, with the long press beside it. As one gesture after the other, SwiftUI lost every short click.
        .buttonStyle(StillStyle())
        .simultaneousGesture(LongPressGesture(minimumDuration: Self.holdFor, maximumDistance: 6)
            .updating($pressing) { down, state, _ in state = down }
            .onChanged { _ in pressedAt = Date() }
            .onEnded { _ in heldLong(working: working) })
        .overlay {
            VoiceBars(level: vm.audioLevel, on: vm.isListening, warm: lit).offset(x: 20)
                .opacity(shape.kind == .listening ? 1 : 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(vm.actsWithoutAsking ? "Bypasses permissions" : "")
        .accessibilityHint(vm.hasTheMic ? "Stops listening." : "Starts listening.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { vm.switchMic() }
        .accessibilityAction(named: "Type") { vm.openComposer() }
        .accessibilityAction(named: vm.actsWithoutAsking ? "Turn permissions back on" : "Bypass permissions") { vm.setActsWithoutAsking(!vm.actsWithoutAsking) }
        .overlay {
            IslandIcon(symbol: "keyboard", title: "Type · " + vm.shortcuts.type.shown) { vm.openComposer() }
                .modifier(DockEdge(offset: -side, engaged: hovering, reduced: reduceMotion))
                .allowsHitTesting(hovering).accessibilityHidden(!hovering)
            IslandIcon(symbol: mic.symbol, title: mic.title + (vm.voiceShortcut.map { " · " + $0 } ?? ""), action: vm.switchMic)
                .modifier(DockEdge(offset: side, engaged: hovering, reduced: reduceMotion))
                .allowsHitTesting(hovering).accessibilityHidden(!hovering)
            IslandIcon(symbol: "stop.fill", title: "Stop · Esc", action: vm.stopOrPause)
                .modifier(DockEdge(offset: side, engaged: working && busy, reduced: reduceMotion))
                .allowsHitTesting(working && busy).accessibilityHidden(!(working && busy))
        }
    }

    /// Long enough that no slow click does it.
    static let holdFor = 0.8

    /// Held until the light was full: it stops asking, or asks again. Not in the middle of a task.
    private func heldLong(working: Bool) {
        if working { return }
        vm.setActsWithoutAsking(!vm.actsWithoutAsking)
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .default)
    }

    /// A click, or the end of a hold. One that was let go too early does nothing.
    private func letGo() {
        let long = pressedAt.map { Date().timeIntervalSince($0) > Self.holdFor * 0.55 } ?? false
        pressedAt = nil
        if !long { vm.clickS() }
    }
}

/// How long this step takes, once it takes long. A slow model looks stuck without it.
struct Waited: View {
    let since: Date
    static let long = 6

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { moment in
            let seconds = Int(moment.date.timeIntervalSince(since).rounded())
            if seconds >= Self.long { Text("\(seconds) s").monospacedDigit().foregroundStyle(IslandLook.soft).fixedSize() }
        }
    }
}

/// Reveal the controls once there is physical room for them. Driving this
/// from position keeps a reversed or interrupted transition in sync.
private struct DockEdge: ViewModifier, Animatable {
    nonisolated var offset: CGFloat
    let engaged: Bool
    let reduced: Bool

    nonisolated var animatableData: CGFloat {
        get { offset }
        set { offset = newValue }
    }

    func body(content: Content) -> some View {
        let t = min(1, max(0, (abs(offset) - 36) / 14))
        let reveal = reduced ? 1 : t * t * (3 - 2 * t)
        content
            .scaleEffect(0.74 + 0.26 * reveal)
            .opacity(engaged ? reveal : 0)
            .offset(x: offset)
    }
}

/// The bar is a button, but its words don't fade while it is pressed.
private struct StillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// How to switch "Act without asking", for somebody who stays on the island. Looks like `IslandNote`.
private struct HoldHint: View {
    private static let key = "holdHintsRead"
    /// Three times, and then it is known.
    static var isNew: Bool { UserDefaults.standard.integer(forKey: key) < 3 }
    static func wasRead() { UserDefaults.standard.set(UserDefaults.standard.integer(forKey: key) + 1, forKey: key) }

    let acts: Bool
    /// While it rests: what wakes it.
    let word: String?
    var body: some View {
        let hold = acts ? "old to turn permissions back on" : "old to bypass permissions"
        Text(word.map { "Say \u{201C}\($0)\u{201D}, or h" + hold } ?? "H" + hold)
            .font(.system(size: 12.5)).foregroundStyle(Color.white.opacity(0.8)).fixedSize()
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background { IslandSurface(radius: 15, awake: true).shadow(color: .black.opacity(0.18), radius: 6, y: 2) }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct IslandControlStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.91 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: configuration.isPressed ? 0.08 : 0.17),
                       value: configuration.isPressed)
    }
}
