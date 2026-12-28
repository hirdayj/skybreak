import AppKit
import QuartzCore
import SwiftUI
import CloudglideCore

/// What it shows on the screen itself: a spotlight on a thing, a small note beside it, and a line when somebody asks it to draw.
@MainActor
final class SpatialInk {
    private unowned let host: NSView
    private var drawings: [CALayer] = []
    private var labels: [(text: String, target: CGRect, callout: Bool, delay: Double)] = []
    private var renderedLabelCount: Int = 0
    private var epoch: CFTimeInterval = 0
    private(set) var drawingDuration: Double = 0
    var remainingDrawingDuration: Double { max(0, (epoch + drawingDuration) - CACurrentMediaTime()) }
    private var captions: [AnswerCard] = []
    private var answer: AnswerCard?
    private var answerTimeout: Task<Void, Never>?
    private var lastWritten: (text: String, at: Date)?
    private var targets: [CGRect] = []
    /// All strokes lie on it, so that they can go along with their window.
    private let paper = CALayer()
    private(set) var shift = CGSize.zero
    let spotlight = Spotlight()
    /// Which hole belongs to which target.
    private var lit: [Int] = []
    /// Where the drawing is, for finding its window.
    var firstTarget: CGRect? { targets.first }
    var hasDrawing: Bool { !targets.isEmpty }
    private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var safe: CGRect { host.bounds.insetBy(dx: 3, dy: 3) }
    private var cardArea: CGRect {
        guard let window = host.window, let screen = window.screen else { return safe }
        let visible = window.convertFromScreen(screen.visibleFrame)
        return host.bounds.intersection(visible).insetBy(dx: 12, dy: 12)
    }

    init(host: NSView) { self.host = host }

    func clearDrawing() {
        drawings.forEach { $0.removeFromSuperlayer() }
        drawings.removeAll()
        paper.removeFromSuperlayer()
        paper.position = .zero
        shift = .zero
        captions.forEach { $0.removeFromSuperview() }
        captions.removeAll()
        spotlight.hide()
        lit.removeAll()
        targets.removeAll()
        labels.removeAll()
        renderedLabelCount = 0
        drawingDuration = 0
        epoch = CACurrentMediaTime()
    }

    /// The window under the drawing moved, so everything that belongs to it goes along.
    func move(by step: CGSize) {
        guard hasDrawing else { return }
        shift = CGSize(width: shift.width + step.width, height: shift.height + step.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        paper.position = CGPoint(x: shift.width, y: shift.height)
        spotlight.move(by: step)
        targets = targets.map { $0.offsetBy(dx: step.width, dy: step.height) }
        for index in labels.indices { labels[index].target = labels[index].target.offsetBy(dx: step.width, dy: step.height) }
        for card in captions { card.setFrameOrigin(CGPoint(x: card.frame.minX + step.width, y: card.frame.minY + step.height)) }
        if let answer {
            // The words stay on the screen, also when the window doesn't.
            let area = cardArea, size = answer.frame.size
            answer.setFrameOrigin(CGPoint(x: max(area.minX, min(answer.frame.minX + step.width, area.maxX - size.width)),
                                          y: max(area.minY, min(answer.frame.minY + step.height, area.maxY - size.height))))
        }
        CATransaction.commit()
    }

    func clearAnswer() {
        answerTimeout?.cancel()
        answerTimeout = nil
        answer?.dismiss()
        answer = nil
    }

    @discardableResult
    func write(_ text: String, fallback point: CGPoint) -> Double {
        // The last one may not have been read yet. Then it stays, above the new one.
        var text = text
        if answer != nil, let last = lastWritten, last.text != text, Date().timeIntervalSince(last.at) < Self.readingDuration(for: last.text) * 0.7 {
            lastWritten = (text, Date())
            text = last.text + "\n\n" + text
        } else {
            lastWritten = (text, Date())
        }
        clearAnswer()
        captions.forEach { $0.removeFromSuperview() }
        captions.removeAll()
        let card = AnswerCard(text: text, width: min(354, cardArea.width), height: cardArea.height)
        let target = targets.last ?? CGRect(origin: point, size: .zero)
        card.setFrameOrigin(position(card.frame.size, outside: target, gap: hasDrawing ? 17 : 30))
        host.addSubview(card)
        answer = card
        card.present(reduced: reduced)
        let seconds = Self.readingDuration(for: text)
        answerTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds), tolerance: .milliseconds(35)) } catch { return }
            self?.clearAnswer()
        }
        return seconds
    }

    /// Balanced reading-speed lifetime for speech/answer cards:
    /// snappy for short confirmations (~3.8s), comfortable for explanations (~6-14s), capped at 18s.
    static func readingDuration(for text: String) -> Double {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = trimmed.count
        let words = trimmed.split(whereSeparator: \.isWhitespace).count
        if chars <= 28 && words <= 4 {
            return 3.8
        }
        // ~14 chars/sec + 2.4s visual orienting time, smoothly bounded to 5.0...18.0s
        let estimated = 2.4 + Double(chars) / 14.0
        return min(18.0, max(5.0, estimated))
    }

    // Resolve the placement once at the destination. Include the island's
    // actual frame, which changes with the Dock, display and composer state.
    private func position(_ size: CGSize, outside target: CGRect, gap: CGFloat) -> CGPoint {
        let area = cardArea
        let island = NSApp.windows.compactMap { $0 as? FloatingIslandPanel }
            .first(where: { $0.isVisible }).flatMap { host.window?.convertFromScreen($0.frame) }
        let cards = captions.map(\.frame) + (answer.map { [$0.frame] } ?? [])
        // Bound exclusion geometry when many freehand strokes are active so placement stays <0.1 ms on MainActor.
        let targetBoxes: [CGRect]
        if targets.count > 16 {
            let union = targets.reduce(CGRect.null) { $0.union($1) }
            targetBoxes = union.isNull ? [] : [union]
        } else {
            targetBoxes = targets
        }
        let exclusions = (cards + targetBoxes).map { $0.insetBy(dx: -9, dy: -9) }
            + [target.insetBy(dx: -gap + 1, dy: -gap + 1)]
        func around(_ box: CGRect, margin: CGFloat) -> [CGPoint] {
            [
                CGPoint(x: box.maxX + margin, y: target.midY - size.height / 2),
                CGPoint(x: box.minX - size.width - margin, y: target.midY - size.height / 2),
                CGPoint(x: target.midX - size.width / 2, y: box.maxY + margin),
                CGPoint(x: target.midX - size.width / 2, y: box.minY - size.height - margin)
            ]
        }
        var best = area.origin
        var minimum = CGFloat.infinity
        func evaluate(_ origin: CGPoint) -> CGPoint? {
            let candidate = CGRect(x: max(area.minX, min(origin.x, area.maxX - size.width)),
                                   y: max(area.minY, min(origin.y, area.maxY - size.height)),
                                   width: size.width, height: size.height)
            var penalty: CGFloat = 0
            if let island, candidate.intersects(island.insetBy(dx: -8, dy: -8)) { penalty += 1e9 }
            for box in exclusions where candidate.intersects(box) {
                let overlap = candidate.intersection(box)
                penalty += 1000 + overlap.width * overlap.height
            }
            if penalty == 0 { return candidate.origin }
            if penalty < minimum { best = candidate.origin; minimum = penalty }
            return nil
        }

        // Fast path: evaluate direct cardinal candidates around target, island, and nearby boxes first.
        var direct = around(target, margin: gap)
        if let island { direct += around(island, margin: 12) }
        for box in cards + targetBoxes { direct += around(box, margin: 12) }
        for origin in direct {
            if let perfect = evaluate(origin) { return perfect }
        }

        // Fallback corner grid (bounded to <= 12 x 12 axes so MainActor never stutters).
        let xs = Array(Set(direct.map(\.x) + [area.minX, area.maxX - size.width])).sorted().prefix(12)
        let ys = Array(Set(direct.map(\.y) + [area.minY, area.maxY - size.height])).sorted().prefix(12)
        for x in xs {
            for y in ys {
                if let perfect = evaluate(CGPoint(x: x, y: y)) { return perfect }
            }
        }
        return best
    }

    private static func color(_ hex: String) -> NSColor {
        let hex = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = hex.dropFirst()
        guard hex.first == "#",
              digits.count == 6 || digits.count == 8, digits.allSatisfy(\.isHexDigit),
              let value = UInt32(digits, radix: 16) else {
            return NSColor(srgbRed: 247/255, green: 217/255, blue: 110/255, alpha: 1)
        }
        let rgba = digits.count == 6 ? (value << 8) | 0xff : value
        func channel(_ shift: Int) -> CGFloat { CGFloat((rgba >> shift) & 255) / 255 }
        return NSColor(srgbRed: channel(24), green: channel(16), blue: channel(8), alpha: channel(0))
    }

    private func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(safe.maxX, max(safe.minX, point.x)), y: min(safe.maxY, max(safe.minY, point.y)))
    }

    private func fit(_ rect: CGRect) -> CGRect {
        let width = min(safe.width, max(16, rect.width))
        let height = min(safe.height, max(16, rect.height))
        return CGRect(x: min(safe.maxX - width, max(safe.minX, rect.midX - width / 2)),
                      y: min(safe.maxY - height, max(safe.minY, rect.midY - height / 2)),
                      width: width, height: height)
    }

    func draw(_ item: ScreenAnnotation, rect: CGRect?, point: CGPoint?, end: CGPoint?, points: [CGPoint], strokes: [[CGPoint]] = []) {
        guard safe.width > 0, safe.height > 0 else { return }
        let ink = Self.color(item.colorHex)
        let point = point.map(clamp)
        let rect = rect.flatMap { $0.midX.isFinite && $0.midY.isFinite ? $0.standardized : nil }
        let box = rect ?? point.map { CGRect(x: $0.x - 29, y: $0.y - 22, width: 58, height: 44) }
        let target: CGRect
        /// The thing itself, for the spotlight.
        var thing: CGRect?
        switch item.kind {
        case .highlightBox, .targetRing, .underline, .arrow:
            // An arrow means what it points at.
            let tip = item.kind == .arrow ? end.map(clamp) : nil
            guard let box = tip.map({ CGRect(x: $0.x - 29, y: $0.y - 22, width: 58, height: 44) }) ?? box else { return }
            target = fit(box)
            thing = target
        case .freehand:
            let rawStrokes: [[CGPoint]] = !strokes.isEmpty ? strokes : (points.isEmpty ? [] : [points])
            var unionBox: CGRect = .null
            for raw in rawStrokes {
                let vertices = raw.filter { $0.x.isFinite && $0.y.isFinite }.map(clamp)
                guard vertices.count > 1 else { continue }
                let path = CGMutablePath()
                path.move(to: vertices[0])
                var length: CGFloat = 0
                for i in 1..<vertices.count {
                    let a = vertices[max(0, i - 2)], b = vertices[i - 1]
                    let c = vertices[i], d = vertices[min(vertices.count - 1, i + 1)]
                    length += hypot(c.x - b.x, c.y - b.y)
                    let first = clamp(CGPoint(x: b.x + (c.x - a.x) / 6, y: b.y + (c.y - a.y) / 6))
                    let last = clamp(CGPoint(x: c.x - (d.x - b.x) / 6, y: c.y - (d.y - b.y) / 6))
                    path.addCurve(to: c, control1: first, control2: last)
                }
                guard length > 0 else { continue }
                unionBox = unionBox.isNull ? path.boundingBoxOfPath : unionBox.union(path.boundingBoxOfPath)
                trace(path, ink: ink, duration: min(0.95, 0.14 + length / 950))
            }
            guard !unionBox.isNull else { return }
            target = unionBox
        case .callout:
            guard let at = point ?? rect.map({ clamp(CGPoint(x: $0.midX, y: $0.midY)) }),
                  item.label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return }
            target = rect ?? CGRect(origin: at, size: .zero)
        }
        // Drawn where it was in the picture. The paper has moved along since.
        let place = target.offsetBy(dx: shift.width, dy: shift.height)
        if thing != nil, let surface = host.layer {
            lit.append(targets.count)
            spotlight.show(place, on: surface, scale: host.window?.backingScaleFactor ?? 2)
        }
        targets.append(place)
        if let text = item.label?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            labels.append((text, place, item.kind == .callout, drawingDuration))
        }
    }

    /// What the spotlight is on, and how to move it there once the app has said where the thing really is.
    var lights: [CGRect] { lit.map { targets[$0] } }
    func fit(_ index: Int, to box: CGRect) {
        guard lit.indices.contains(index) else { return }
        targets[lit[index]] = box
        spotlight.fit(index, to: box)
    }

    /// Too small to be seen at once, so it gets its words beside it. Everything else is said on the island.
    private static func isTiny(_ box: CGRect) -> Bool { max(box.width, box.height) <= 48 }

    func finishDrawing() {
        guard let target = targets.last else { return }
        if let answer {
            self.answer = nil
            answer.setFrameOrigin(position(answer.frame.size, outside: target, gap: 17))
            self.answer = answer
            return
        }
        var seen = Set<String>(captions.compactMap { _ in nil })
        if renderedLabelCount < labels.count {
            let pending = labels[renderedLabelCount...]
            renderedLabelCount = labels.count
            for label in pending where label.callout || targets.count > 1 || Self.isTiny(label.target) {
                guard seen.insert(label.text).inserted else { continue }
                let card = AnswerCard(text: label.text, width: min(242, cardArea.width),
                                      height: min(140, cardArea.height), note: true)
                card.setFrameOrigin(position(card.frame.size, outside: label.target, gap: 14))
                host.addSubview(card)
                captions.append(card)
                card.present(reduced: reduced, delay: label.delay)
            }
        }
    }

    private func trace(_ path: CGPath, ink: NSColor, duration: Double) {
        guard let surface = host.layer else { return }
        let layer = paper
        if paper.superlayer == nil { surface.addSublayer(paper) }
        let line = CAShapeLayer()
        line.bounds = path.boundingBoxOfPath.insetBy(dx: -6, dy: -6)
        line.position = CGPoint(x: line.bounds.midX, y: line.bounds.midY)
        line.path = path
        line.contentsScale = host.window?.backingScaleFactor ?? 2
        line.fillColor = nil
        line.shadowColor = NSColor.black.cgColor
        line.shadowOffset = CGSize(width: 0, height: -0.6)
        line.shadowOpacity = 0.53
        line.shadowRadius = 1.1
        line.lineWidth = 2.15
        line.strokeColor = ink.cgColor
        line.lineCap = .round
        line.lineJoin = .round
        layer.addSublayer(line)
        drawings.append(line)
        guard !reduced else { return }

        // Anchor to max(now, epoch + drawingDuration) so streamed strokes appended asynchronously
        // follow the line before them without ever scheduling in the past.
        let now = CACurrentMediaTime()
        if drawings.count == 1 {
            epoch = now
            drawingDuration = 0
        }
        let start = max(now, epoch + drawingDuration)
        drawingDuration = (start - epoch) + duration + 0.08
        let timing = CAMediaTimingFunction(name: .linear)
        let stroke = CABasicAnimation(keyPath: "strokeEnd")
        stroke.fromValue = 0
        stroke.toValue = 1
        stroke.duration = duration
        stroke.fillMode = .backwards
        stroke.beginTime = start
        stroke.timingFunction = timing
        line.add(stroke, forKey: "stroke")

    }
}

/// Keep the text and mark above the native backdrop, with identical optical
/// padding on systems using the visual-effect fallback.
@MainActor
private final class AnswerCard: NSView {
    init(text: String, width: CGFloat, height: CGFloat, note: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = note ? 1 : 2
        style.lineBreakMode = .byWordWrapping
        let string = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: note ? 12 : 13, weight: .medium),
            .paragraphStyle: style, .foregroundColor: NSColor(white: 0.97, alpha: 1)
        ])
        let leading: CGFloat = note ? 11 : 33
        let trailing: CGFloat = note ? 11 : 13
        let padding: CGFloat = note ? 6 : 8
        let limit = CGSize(width: max(1, width - leading - trailing - 2), height: max(1, min(520, height - 2 * padding)))
        let size = content.boundingRect(with: limit, options: [.usesLineFragmentOrigin, .usesFontLeading]).integral.size
        let textRect = CGRect(x: leading, y: padding, width: min(size.width, limit.width) + 2,
                              height: min(size.height, limit.height))
        super.init(frame: CGRect(x: 0, y: 0, width: textRect.maxX + trailing, height: textRect.maxY + padding))
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let radius = min(bounds.height / 2, note ? 12 : 15)
        if !solid {
            if #available(macOS 26, *) {
                let glass = NSGlassEffectView(frame: bounds)
                glass.style = .regular
                glass.cornerRadius = radius
                addSubview(glass)
            } else {
                let frost = NSVisualEffectView(frame: bounds)
                frost.blendingMode = .behindWindow
                frost.state = .active
                frost.material = .hudWindow
                frost.wantsLayer = true
                frost.layer?.cornerRadius = radius
                frost.layer?.cornerCurve = .continuous
                frost.layer?.masksToBounds = true
                addSubview(frost)
            }
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOffset = CGSize(width: 0, height: -3)
            layer?.shadowOpacity = 0.24
            layer?.shadowRadius = 8
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        let surface = NSView(frame: bounds)
        surface.wantsLayer = true
        surface.layer?.backgroundColor = NSColor(white: 0.068, alpha: solid ? 1 : 0.79).cgColor
        surface.layer?.cornerRadius = radius
        surface.layer?.cornerCurve = .continuous
        surface.layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        surface.layer?.borderWidth = 0.65
        addSubview(surface)
        let edge = CAGradientLayer()
        edge.frame = CGRect(x: radius, y: bounds.height - 0.65, width: bounds.width - 2 * radius, height: 0.65)
        edge.startPoint = CGPoint(x: 0, y: 0.5)
        edge.endPoint = CGPoint(x: 1, y: 0.5)
        edge.colors = [NSColor.clear.cgColor, NSColor(white: 1, alpha: 0.16).cgColor, NSColor.clear.cgColor]
        surface.layer?.addSublayer(edge)
        if !note {
            let mark = CAShapeLayer()
            mark.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            mark.frame = CGRect(x: 11, y: bounds.height - padding - 15, width: 14, height: 14)
            mark.setAffineTransform(CGAffineTransform(scaleX: 1, y: -1))
            mark.path = SkyMark().path(in: mark.bounds).cgPath
            mark.fillColor = NSColor(white: 1, alpha: 0.8).cgColor
            surface.layer?.addSublayer(mark)
        }
        let label = NSTextField(wrappingLabelWithString: string)
        label.isSelectable = false
        label.attributedStringValue = content
        label.frame = textRect.insetBy(dx: -2, dy: 0)
        surface.addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    func present(reduced: Bool, delay: TimeInterval = 0) {
        guard !reduced else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.beginTime = CACurrentMediaTime() + delay
        fade.fillMode = .backwards
        fade.duration = 0.15
        layer?.add(fade, forKey: "appear")
    }

    func dismiss() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { removeFromSuperview(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        }
    }
}
