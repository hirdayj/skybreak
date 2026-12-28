import AppKit
import CloudglideCore
import SwiftUI

/// Films the island while the line to type on opens and closes, and measures it on the screen: the edge it stands on may not move,
/// and it may only grow, or only shrink.
extension IslandPictures {
    struct Moment { let ms: Int, top: Double, bottom: Double, width: Double }

    public static func opensSmoothly(_ vm: CloudglideViewModel) async throws {
        let island = FloatingIslandWindowController(vm: vm)
        print("   Reduce Motion is \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? "on" : "off")")
        let before = vm.islandPosition, dust = vm.showsParticles
        // As the owner has it: with the pointer on it, and the particles around it.
        vm.showsParticles = true
        vm.hovered = true
        defer {
            island.hide()
            vm.hovered = false
            vm.showsParticles = dust
            vm.setIslandPosition(before)
        }
        for (preset, name, down) in [(IslandPositionPreset.bottomCenter, "at the bottom", false), (.topCenter, "at the top", true)] {
            vm.setIslandPosition(preset)
            island.show()
            try await Task.sleep(for: .milliseconds(700))
            for opens in [true, false] {
                guard let first = moment(island.panel, since: ContinuousClock.now) else { throw IslandChecks.Wrong(what: "the island isn't in its window") }
                let start = ContinuousClock.now
                opens ? vm.openComposer() : vm.collapseComposer()
                let held = Int((ContinuousClock.now - start) / .milliseconds(1))
                var film = [first]
                while ContinuousClock.now - start < .milliseconds(650) {
                    if let now = moment(island.panel, since: start) { film.append(now) }
                    try await Task.sleep(for: .milliseconds(8))
                }
                let edge = film.map { down ? $0.top : $0.bottom }, height = film.map { $0.top - $0.bottom }, width = film.map(\.width)
                let moved = (edge.map { abs($0 - edge[0]) }.max() ?? 0)
                let back = [height, width].map { size in zip(size, size.dropFirst()).map { opens ? $0 - $1 : $1 - $0 }.max() ?? 0 }.max() ?? 0
                print("   \(opens ? "opening" : "closing") \(name): \(film.count) pictures, its edge moved \(Int(moved)), went back \(Int(max(0, back))), "
                    + film.map { "\($0.ms):\(Int($0.width))x\(Int($0.top - $0.bottom))" }.joined(separator: " "))
                let far = abs((width.last ?? 0) - (width.first ?? 0))
                let begins = film.first { abs($0.width - width[0]) > 2 }?.ms ?? -1, ends = film.first { abs($0.width - (width.last ?? 0)) <= 2 }?.ms ?? -1
                let moving = zip(film, film.dropFirst()).filter { $1.ms >= begins && $0.ms <= ends }
                let gap = moving.map { $1.ms - $0.ms }.max() ?? 0, jump = moving.map { abs($1.width - $0.width) / max(1, far) }.max() ?? 0
                if opens {
                    guard begins <= 110, gap <= 45, jump <= 0.3 else {
                        throw IslandChecks.Wrong(what: "opening \(name) jerks: it begins after \(begins) ms, with up to \(gap) ms between two pictures and \(Int(jump * 100)) percent of the way in one")
                    }
                }
                print("      the click took \(held) ms, it begins after \(begins) ms and is there after \(ends) ms, at most \(gap) ms between two pictures and \(Int(jump * 100)) percent of the way in one")
                guard moved <= 3, back <= 3 else { throw IslandChecks.Wrong(what: "\(opens ? "opening" : "closing") \(name) jerks: the edge moved \(Int(moved)), and it went back \(Int(back))") }
                guard let from = width.first, let to = width.last, abs(to - from) > 30 else { throw IslandChecks.Wrong(what: "it didn't change its size") }
                let between = width.filter { (min(from, to) + 5...max(from, to) - 5).contains($0) }.count
                guard between >= 4 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw IslandChecks.Wrong(what: "\(opens ? "opening" : "closing") \(name) snaps: only \(between) sizes in between") }
            }
        }
    }

    /// One of each size, and what can stand below an answer.
    private static let looks: [(String, @MainActor (CloudglideViewModel) -> Void)] = [
        ("resting", { _ in }),
        ("pointed at", { $0.hovered = true }),
        ("listening", { $0.isListening = true }),
        ("working", { $0.state = .acting(label: "Opening the invoice") }),
        ("working with steps", { vm in
            for step in ["Opening the invoice", "Reading it"] { vm.state = .acting(label: step) }
            vm.upNext = ["Check Saturday"]
        }),
        ("asking", { vm in
            vm.pendingConfirmation = PendingConfirmation(action: DesktopAction(kind: .click, reason: "Send this reply"), riskReason: "This sends a message.", targetApp: "mail.example")
        }),
        ("missing something", { $0.showAmbientToast("This browser isn't connected, so it goes slower.", opens: .web) }),
        ("an answer", { _ = $0.island.say("They are waiting for your OK to print.") }),
        ("a question with answers", { vm in
            vm.island.heard(.choices(["30 minutes", "An hour"]))
            _ = vm.island.say("How long should it be?")
        }),
        ("typing", { $0.openComposer() })
    ]

    /// From each to each: it grows or shrinks in one movement, and the edge it stands on stays where it is.
    public static func changesSmoothly(_ vm: CloudglideViewModel) async throws {
        let island = FloatingIslandWindowController(vm: vm), before = vm.islandPosition
        defer {
            clear(vm)
            island.hide()
            vm.setIslandPosition(before)
        }
        vm.setIslandPosition(.topCenter)
        clear(vm)
        island.show()
        try await Task.sleep(for: .milliseconds(700))
        var wrong: [String] = [], films = 0
        for (from, first) in looks {
            for (to, then) in looks where to != from {
                clear(vm)
                first(vm)
                try await Task.sleep(for: .milliseconds(420))
                guard let start = moment(island.panel, since: ContinuousClock.now) else { throw IslandChecks.Wrong(what: "the island isn't in its window, \(from)") }
                let began = ContinuousClock.now
                clear(vm)
                then(vm)
                var film = [start]
                while ContinuousClock.now - began < .milliseconds(440) {
                    if let now = moment(island.panel, since: began) { film.append(now) }
                    try await Task.sleep(for: .milliseconds(8))
                }
                films += 1
                /// How far it goes past its goal or back again.
                func strays(_ values: [Double]) -> Double {
                    let low = min(values.first ?? 0, values.last ?? 0), high = max(values.first ?? 0, values.last ?? 0), grows = (values.last ?? 0) >= (values.first ?? 0)
                    let past = values.map { max($0 - high, low - $0) }.max() ?? 0
                    let back = zip(values, values.dropFirst()).map { grows ? $0 - $1 : $1 - $0 }.max() ?? 0
                    return max(0, past, back)
                }
                let height = film.map { $0.top - $0.bottom }, width = film.map(\.width), edge = film.map { abs($0.top - start.top) }.max() ?? 0
                func snaps(_ values: [Double]) -> Bool {
                    guard let a = values.first, let b = values.last, abs(a - b) > 30 else { return false }
                    return !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && values.filter { (min(a, b) + 4...max(a, b) - 4).contains($0) }.count < 3
                }
                if edge > 3 || strays(height) > 4 || strays(width) > 4 || snaps(height) || snaps(width) {
                    wrong.append("\(from) to \(to)")
                    print("   \(from) to \(to): edge \(Int(edge)), height \(Int(strays(height)))\(snaps(height) ? " snaps" : ""), width \(Int(strays(width)))\(snaps(width) ? " snaps" : ""), "
                        + film.map { "\($0.ms):\(Int($0.width))x\(Int($0.top - $0.bottom))" }.joined(separator: " "))
                }
            }
        }
        print("   \(films) ways between two states filmed, \(wrong.count) not smooth")
        guard wrong.isEmpty else { throw IslandChecks.Wrong(what: "not smooth: \(wrong.joined(separator: "; "))") }
    }

    /// Where the glass of the island is on the screen at this very moment, in the middle of a movement too. A picture drawn by AppKit only
    /// knows where the movement ends.
    private static func moment(_ window: NSWindow, since start: ContinuousClock.Instant) -> Moment? {
        let passed = ContinuousClock.now - start, frame = window.frame
        guard let view = window.contentView, let whole = view.layer, let root = whole.presentation() else { return nil }
        var best = CGRect.zero
        func look(_ layer: CALayer, _ above: Float) {
            let seen = above * layer.opacity
            guard !layer.isHidden, seen > 0.5 else { return }
            let box = layer.convert(layer.bounds, to: root)
            if (layer.backgroundColor?.alpha ?? 0) > 0.8, abs(box.midX - frame.width / 2) < 4, box.width >= 50, box.width * box.height > best.width * best.height { best = box }
            for next in layer.sublayers ?? [] { look(next, seen) }
        }
        look(root, 1)
        guard best.width > 0 else { return nil }
        let top = view.isFlipped ? frame.maxY - best.minY : frame.minY + best.maxY
        return Moment(ms: Int(passed / .milliseconds(1)), top: top, bottom: top - best.height, width: best.width)
    }
}
