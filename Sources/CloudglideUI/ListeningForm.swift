import SwiftUI
import MetalKit

/// Skybreak's logo as it moves, in points around the middle of a fixed viewport. At rest it is the logo, exactly.
/// While it rests they move a little, as if it breathes. Switched off they are thin and still. A voice stretches them. While it works they slide along themselves, one after the other. Same as design/logomark.js.
struct MarkFrame {
    static let size = CGSize(width: 64, height: 64)
    /// The logo is drawn on 100 x 100, and shown 30 points wide.
    static let scale = 0.3
    /// All strokes lie the same way: up to the right by 30 degrees.
    static let axis = Double.pi / 3
    static let along = SIMD2(cos(Double.pi / 6), -sin(Double.pi / 6)), across = SIMD2(sin(Double.pi / 6), cos(Double.pi / 6))
    /// Middle, half the length without the round ends, and half the thickness.
    private(set) var strokes: [SIMD4<Float>] = []
    /// 0 is silver, 1 is blue.
    let blue: Double
    /// 1 is the light of `InnerGlow`: each stroke in its own color, from the blue above to the peach below.
    let dawn: Double
    /// Fainter while it is off.
    let strength: Double

    /// `off`: 1 is switched off.
    init(time: Double, hearing: Double, signal: GlideSignal, working: Double, dawn: Double = 0, off: Double = 0, still: Bool) {
        self.dawn = min(1, max(0, dawn))
        let off = min(1, max(0, off))
        strength = 1 - 0.28 * off
        let hear = min(1, max(0, hearing)), work = min(1, max(0, working))
        blue = max(work, hear * 0.9)
        strokes.reserveCapacity(SkyMark.strokes.count)
        for (index, stroke) in SkyMark.strokes.enumerated() {
            let (offset, left, right) = stroke
            let i = Double(index), width = right - left
            var middle = (left + right) / 2, length = width
            if !still {
                let voice = min(1, max(0, signal.samples[index]))
                length = max(10, width + width * hear * (voice * (0.24 * sin(9 * time + 1.7 * i) + 0.08) - 0.12 * (1 - voice)))
                middle += work * 10 * sin(4.2 * time - 0.62 * i) + (1 - hear) * (1 - work) * (1 - off) * 3 * sin(1.5 * time - 0.35 * i)
            }
            let center = (Self.along * middle + Self.across * offset) * Self.scale
            let radius = SkyMark.thickness / 2 * (1 - 0.6 * off)
            strokes.append(SIMD4(Float(center.x), Float(center.y), Float((length / 2 - radius) * Self.scale), Float(radius * Self.scale)))
        }
    }

    /// One stroke, and the line its color runs along.
    func path(_ index: Int) -> (Path, from: CGPoint, to: CGPoint) {
        let stroke = strokes[index]
        let radius = CGFloat(stroke.w), length = CGFloat(stroke.z)
        let center = CGPoint(x: 32 + CGFloat(stroke.x), y: 32 + CGFloat(stroke.y))
        let edge = CGPoint(x: Self.across.x * radius, y: Self.across.y * radius)
        let turn = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: Self.axis)
        let path = Path(roundedRect: CGRect(x: -radius, y: -length - radius, width: 2 * radius, height: 2 * (length + radius)),
                        cornerSize: CGSize(width: radius, height: radius)).applying(turn)
        return (path, CGPoint(x: center.x - edge.x, y: center.y - edge.y), CGPoint(x: center.x + edge.x, y: center.y + edge.y))
    }

    /// Lit side and shaded side, at rest and in blue.
    static let silver = (SIMD3(1.0, 1.0, 1.0), SIMD3(0.77, 0.79, 0.82)), sky = (SIMD3(0.62, 0.80, 1.0), SIMD3(0.32, 0.58, 0.89))
    /// One for each stroke, from the top. The same as C in design/glow.html.
    static let dawns: [SIMD3<Double>] = [
        SIMD3(0.663, 0.784, 1), SIMD3(0.725, 0.776, 0.957), SIMD3(0.812, 0.765, 0.886), SIMD3(0.902, 0.757, 0.784), SIMD3(0.965, 0.749, 0.651), SIMD3(1, 0.729, 0.541)
    ]
    func colors(_ index: Int) -> [Color] {
        let lit = Self.silver.0 + (Self.sky.0 - Self.silver.0) * blue, shaded = Self.silver.1 + (Self.sky.1 - Self.silver.1) * blue, own = Self.dawns[index]
        return [lit + (own - lit) * dawn, shaded + (own * 0.9 - shaded) * dawn].map { Color(red: $0.x, green: $0.y, blue: $0.z) }
    }
}

struct ListeningForm: View, Animatable {
    nonisolated var hearing: Double
    nonisolated var signal: GlideSignal
    nonisolated var working: Double
    nonisolated var dawn = 0.0
    nonisolated var off = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var film = FilmState()

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<AnimatablePair<Double, Double>, GlideSignal>> {
        get { .init(.init(hearing, working), .init(.init(dawn, off), signal)) }
        set { hearing = newValue.first.first; working = newValue.first.second; dawn = newValue.second.first.first; off = newValue.second.first.second; signal = newValue.second.second }
    }

    var body: some View {
        let solid = opaque || contrast == .increased
        let inputs = FilmInputs(hearing: hearing, signal: signal, working: working, dawn: dawn, off: off, reduced: reduced)
        Group {
            if let renderer = film.renderer, !solid, !IslandPictures.drawing {
                FilmView(renderer: renderer, inputs: inputs)
            } else {
                TimelineView(.animation(minimumInterval: inputs.idle ? 1/20 : nil, paused: !inputs.moves)) { tick in
                    let frame = inputs.frame(at: tick.date)
                    Canvas { context, _ in
                        context.opacity = frame.strength
                        for index in frame.strokes.indices {
                            let (path, from, to) = frame.path(index)
                            context.fill(path, with: solid ? .color(.white) : .linearGradient(Gradient(colors: frame.colors(index)), startPoint: from, endPoint: to))
                        }
                    }
                }
            }
        }
        .frame(width: MarkFrame.size.width, height: MarkFrame.size.height)
        .task { film.renderer = await FilmRenderer.shared.value }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor private final class FilmState: ObservableObject {
    @Published var renderer: FilmRenderer?
}

private struct FilmInputs {
    let hearing: Double
    let signal: GlideSignal
    let working: Double
    let dawn: Double
    let off: Double
    let reduced: Bool

    var moves: Bool { !reduced && off < 1 }
    var idle: Bool { hearing == 0 && working == 0 }

    func frame(at date: Date) -> MarkFrame {
        MarkFrame(time: date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 20 * .pi), hearing: hearing, signal: signal, working: working, dawn: dawn, off: off, still: reduced)
    }
}

/// Only the ink is shaded. Devices without Metal keep the same animated silhouette.
final class FilmRenderer: Sendable {
    static let shared = Task.detached(priority: .userInitiated) { try? FilmRenderer() }
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let pipeline: any MTLRenderPipelineState

    init?() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: Self.source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "filmVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "filmInk")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    @MainActor func draw(_ frame: MarkFrame, in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer() else { return }
        encode(frame, pass: pass, into: buffer)
        buffer.present(drawable)
        buffer.commit()
    }

    /// The logo alone, four times the size and see-through, for tests and for looking at it without a screen.
    @MainActor func picture(of frame: MarkFrame) -> NSBitmapImageRep? {
        let side = Int(MarkFrame.size.width) * 4
        let plan = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        plan.usage = [.renderTarget]
        plan.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: plan), let buffer = queue.makeCommandBuffer(),
              let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: side * 4, bitsPerPixel: 32), let bytes = picture.bitmapData else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        encode(frame, pass: pass, into: buffer)
        buffer.commit()
        buffer.waitUntilCompleted()
        texture.getBytes(bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
        // Blue comes first there, red here.
        for i in stride(from: 0, to: side * side * 4, by: 4) { (bytes[i], bytes[i + 2]) = (bytes[i + 2], bytes[i]) }
        return picture
    }

    private func encode(_ frame: MarkFrame, pass: MTLRenderPassDescriptor, into buffer: any MTLCommandBuffer) {
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        var light = SIMD4(Float(frame.blue), Float(frame.dawn), Float(frame.strength), 0)
        encoder.setFragmentBytes(&light, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        MarkFrame.dawns.map { SIMD4(Float($0.x), Float($0.y), Float($0.z), 1) }.withUnsafeBytes { bytes in
            if let address = bytes.baseAddress { encoder.setFragmentBytes(address, length: bytes.count, index: 2) }
        }
        frame.strokes.withUnsafeBytes { bytes in
            if let address = bytes.baseAddress { encoder.setFragmentBytes(address, length: bytes.count, index: 1) }
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float4 position [[position]]; float2 point; };

    vertex Vertex filmVertex(uint id [[vertex_id]]) {
        float2 p = float2(id == 1 ? 3 : -1, id == 2 ? 3 : -1);
        return {float4(p, 0, 1), p * float2(32, -32)};
    }

    fragment float4 filmInk(Vertex v [[stage_in]], constant float4 &light [[buffer(0)]], constant float4 *strokes [[buffer(1)]],
                             constant float4 *dawns [[buffer(2)]]) {
        const float2 along = float2(.8660254, -.5), across = float2(.5, .8660254);
        float d = 50, side = 0;
        int nearest = 0;
        for (int i = 0; i < 6; ++i) {
            float4 stroke = strokes[i];
            float2 q = v.point - stroke.xy;
            float sdf = length(q - along * clamp(dot(q, along), -stroke.z, stroke.z)) - stroke.w;
            if (sdf < d) {
                d = sdf;
                nearest = i;
                side = saturate(dot(q, across) / stroke.w * .5 + .5);
            }
        }
        float aa = max(0.001f, 0.82f * length(float2(dfdx(d), dfdy(d))));
        float alpha = (1.0 - smoothstep(-aa, aa, d)) * light.z;
        float3 silver = mix(float3(1), float3(.77, .79, .82), side), sky = mix(float3(.62, .80, 1), float3(.32, .58, .89), side);
        float3 ink = mix(mix(silver, sky, light.x), dawns[nearest].rgb * mix(1.0, .9, side), light.y);
        return float4(ink * alpha, alpha);
    }
    """
}

private struct FilmView: NSViewRepresentable {
    let renderer: FilmRenderer
    let inputs: FilmInputs

    func makeNSView(context: Context) -> QuietMetalView { QuietMetalView(device: renderer.device, size: MarkFrame.size) }

    func updateNSView(_ view: QuietMetalView, context: Context) {
        view.still = { [renderer, inputs] in renderer.picture(of: inputs.frame(at: .now)) }
        // At rest the strokes move by a point in a second at most, so that is a tenth of a point each time. Off, nothing is drawn at all.
        view.show(rate: inputs.idle ? 12 : 60, moves: inputs.moves) { renderer.draw(inputs.frame(at: Date()), in: $0) }
    }
}

/// Draws only while somebody can see it: not behind a full window, not when hidden, and once when nothing moves.
///
/// Showing a picture costs about twenty times what working it out does, because the app wakes up for each one. So there are only as many as
/// can be told apart, and the screen's own clock asks for them. The one inside `MTKView` wakes up for every picture of the screen.
final class QuietMetalView: MTKView, MTKViewDelegate {
    private var paint: (@MainActor (MTKView) -> Void)?
    /// What it shows now, for the pictures, which leave Metal out.
    var still: (@MainActor () -> NSBitmapImageRep?)?
    private var rate = 60
    private var moves = true
    private var clock: CADisplayLink?

    init(device: any MTLDevice, size: CGSize) {
        super.init(frame: CGRect(origin: .zero, size: size), device: device)
        isPaused = true
        framebufferOnly = true
        colorPixelFormat = .bgra8Unorm
        autoResizeDrawable = true
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        layer?.isOpaque = false
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("made in code only") }

    /// `rate`: pictures a second.
    func show(rate: Int, moves: Bool, _ paint: @escaping @MainActor (MTKView) -> Void) {
        self.rate = rate
        self.moves = moves
        self.paint = paint
        updatePlayback()
    }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static let windowEvents = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didChangeScreenNotification]

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            for name in Self.windowEvents { NotificationCenter.default.removeObserver(self, name: name, object: window) }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            for name in Self.windowEvents { NotificationCenter.default.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: window) }
        }
        updatePlayback()
    }

    @objc private func windowChanged(_ notification: Notification) { updatePlayback() }

    override func viewDidHide() {
        super.viewDidHide()
        updatePlayback()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updatePlayback()
    }

    private func updatePlayback() {
        guard paint != nil, let window, window.isVisible, window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else {
            return stopClock()
        }
        if enableSetNeedsDisplay != !moves { enableSetNeedsDisplay = !moves }
        guard moves else {
            stopClock()
            needsDisplay = true
            return
        }
        if clock == nil {
            // It keeps this view until it is stopped, and leaving the window stops it.
            clock = displayLink(target: self, selector: #selector(tick))
            clock?.add(to: .main, forMode: .common)
        }
        let wanted = Float(min(rate, max(1, window.screen?.maximumFramesPerSecond ?? 60)))
        if clock?.preferredFrameRateRange.preferred != wanted { clock?.preferredFrameRateRange = CAFrameRateRange(minimum: wanted, maximum: wanted, preferred: wanted) }
    }

    @objc private func tick() { draw() }

    private func stopClock() {
        clock?.invalidate()
        clock = nil
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) { paint?(view) }
}
