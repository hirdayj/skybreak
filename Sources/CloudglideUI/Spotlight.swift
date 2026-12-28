import AppKit
import CloudglideMacOS
import QuartzCore

/// Shows where something is: the screen gets darker, and what it is about stays bright. There at once, because nothing is drawn by hand.
@MainActor final class Spotlight {
    static let room: CGFloat = 4, radius: CGFloat = 9, dark: CGFloat = 0.5

    private(set) var holes: [CGRect] = []
    /// For the island, which stays bright as well.
    var onChange: @MainActor (Bool) -> Void = { _ in }
    private var shade: CAShapeLayer?
    private var edges: CAShapeLayer?
    private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func show(_ box: CGRect, on surface: CALayer, scale: CGFloat) {
        holes.append(box.insetBy(dx: -Self.room, dy: -Self.room))
        if shade == nil {
            let shade = CAShapeLayer(), edges = CAShapeLayer()
            shade.fillColor = NSColor.black.withAlphaComponent(Self.dark).cgColor
            shade.fillRule = .evenOdd
            edges.fillColor = nil
            edges.strokeColor = NSColor.white.withAlphaComponent(0.85).cgColor
            edges.lineWidth = 1
            for layer in [shade, edges] {
                layer.frame = surface.bounds
                layer.contentsScale = scale
            }
            shade.addSublayer(edges)
            // Below every note and the cursor.
            surface.insertSublayer(shade, at: 0)
            if !reduced { fade(shade, from: 0, to: 1) }
            (self.shade, self.edges) = (shade, edges)
            onChange(true)
        }
        update()
    }

    /// The real place of the thing, a moment after the guess. The screen is still getting dark then, so nobody sees it move.
    func fit(_ index: Int, to box: CGRect) {
        guard holes.indices.contains(index) else { return }
        holes[index] = box.insetBy(dx: -Self.room, dy: -Self.room)
        update()
    }

    /// Its window was moved.
    func move(by step: CGSize) {
        guard !holes.isEmpty else { return }
        holes = holes.map { $0.offsetBy(dx: step.width, dy: step.height) }
        update()
    }

    func hide() {
        guard let old = shade else { return }
        holes = []
        shade = nil
        edges = nil
        onChange(false)
        guard !reduced else { old.removeFromSuperlayer(); return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { old.removeFromSuperlayer() } }
        old.opacity = 0
        fade(old, from: 1, to: 0)
        CATransaction.commit()
    }

    private func update() {
        guard let shade, let edges else { return }
        let all = CGMutablePath(), rims = CGMutablePath()
        all.addRect(shade.bounds)
        // Two that touch are one, or the darkness would come back where they lie over each other.
        for hole in Self.joined(holes) {
            let corner = min(Self.radius, hole.width / 2, hole.height / 2)
            all.addRoundedRect(in: hole, cornerWidth: corner, cornerHeight: corner)
            rims.addRoundedRect(in: hole, cornerWidth: corner, cornerHeight: corner)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.path = all
        edges.path = rims
        CATransaction.commit()
    }

    static func joined(_ boxes: [CGRect]) -> [CGRect] {
        var out: [CGRect] = []
        for box in boxes {
            var box = box
            while let place = out.firstIndex(where: { $0.intersects(box) }) { box = box.union(out.remove(at: place)) }
            out.append(box)
        }
        return out
    }

    private func fade(_ layer: CALayer, from: Float, to: Float) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = to
        fade.duration = 0.2
        layer.add(fade, forKey: "fade")
    }
}

/// The first click or scroll of the owner. Skybreak's own clicks don't count.
@MainActor final class OwnersHand {
    private var monitors: [Any] = []

    func waits(for mask: NSEvent.EventTypeMask, then act: @escaping @MainActor (NSEvent) -> Void) {
        stop()
        let saw: @MainActor (NSEvent) -> Void = { event in
            // A page that still rolls from the scroll before isn't a new one.
            guard event.type != .scrollWheel || event.momentumPhase.isEmpty, !Self.isOwn(event) else { return }
            act(event)
        }
        if let everywhere = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { event in saw(event) }) { monitors.append(everywhere) }
        if let here = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in saw(event); return event }) { monitors.append(here) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    static func isOwn(_ event: NSEvent) -> Bool {
        guard let cg = event.cgEvent else { return false }
        return cg.getIntegerValueField(.eventSourceUserData) == MacOSInputController.syntheticEventMarker
            || cg.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
    }
}
