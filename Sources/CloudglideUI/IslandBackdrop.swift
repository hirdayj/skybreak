import AppKit
import MetalKit
import SkybreakPage
import SwiftUI

enum Particles {
    static let key = "showsParticles"

    /// Whoever had them before they were off for new people keeps them. Decided once, at the first start, because a new person
    /// is through with the setup at the next one too.
    static func areOn(in saved: UserDefaults = .standard) -> Bool {
        if let chosen = saved.object(forKey: key) as? Bool { return chosen }
        let had = saved.bool(forKey: "hasCompletedOnboarding")
        saved.set(had, forKey: key)
        return had
    }
}

/// Behind the island: Friday's drift, and your words next to it. A window of its own that lets every click through,
/// so that a speck of dust is never in the way.
struct IslandBackdrop: View {
    @ObservedObject var vm: CloudglideViewModel
    @ObservedObject var island: IslandState
    @Environment(\.accessibilityReduceMotion) private var reduced

    static let size = CGSize(width: 1_240, height: 440)
    /// The words are as wide as they need, up to this. Next to a wide card on a small screen there is less room.
    static let wordsWidth: CGFloat = 380
    static func words(room: CGFloat, reach: CGFloat) -> CGFloat { min(wordsWidth, max(120, room - reach - 10 - 8)) }

    var body: some View {
        let shape = IslandShape(vm)
        let shift = vm.islandShift(shape)
        // The first line of the island never moves. The rest opens away from the edge of the screen.
        let middle = (shape.height - IslandShape.bar) / 2 * (vm.islandOpensDown ? 1 : -1)
        let hears = vm.isListening && !vm.islandIsBusy
        ZStack {
            // Switched off, nothing of it is there, so it costs nothing either.
            if vm.showsParticles, !vm.isExpanded {
                Drift(across: shape.width / 2 + 38, down: shape.height / 2 + 26, hearing: hears ? 1 : 0,
                      working: vm.islandIsBusy ? 1 : 0, level: hears ? Double(vm.audioLevel) : 0)
                    .offset(x: shift, y: middle)
                    .transition(.opacity)
            }
            // Live, whatever the island shows.
            if !vm.shownWords.isEmpty || vm.hearsWithoutWords { words(shape, shift: shift).transition(.opacity) }
        }
        .animation(reduced ? nil : .smooth(duration: 0.32), value: shape.width)
        .animation(reduced ? nil : .smooth(duration: 0.32), value: shape.height)
        .animation(reduced ? nil : .smooth(duration: 0.4), value: vm.islandIsBusy)
        .animation(reduced ? nil : .smooth(duration: 0.4), value: hears)
        .animation(reduced ? nil : .easeOut(duration: 0.15), value: vm.isExpanded)
        .animation(reduced ? nil : .easeOut(duration: 0.15), value: vm.showsParticles)
        .animation(reduced ? nil : .easeOut(duration: 0.15), value: vm.shownWords.isEmpty && !vm.hearsWithoutWords)
        .frame(width: Self.size.width, height: Self.size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func words(_ shape: IslandShape, shift: CGFloat) -> some View {
        let right = IslandPlace.wordsGoRight(reach: shape.reach.right + shift, roomLeft: vm.islandRoom.width, roomRight: vm.islandRoom.height)
        let side = shape.width / 2, width = Self.words(room: right ? vm.islandRoom.height - shift : vm.islandRoom.width + shift, reach: side)
        let reach = side + 10 + width / 2
        return SpokenWords(vm: vm)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background { IslandSurface(radius: 17, awake: true).shadow(color: .black.opacity(0.18), radius: 7, y: 3) }
            .environment(\.colorScheme, .dark)
            .frame(width: width, alignment: right ? .leading : .trailing)
            .offset(x: shift + (right ? reach : -reach))
    }
}

/// The dust around the island, see `DriftSwarm`. It drifts faster while it works, and swells with your voice.
private struct Drift: View, Animatable {
    nonisolated var across: CGFloat
    nonisolated var down: CGFloat
    nonisolated var hearing: Double
    nonisolated var working: Double
    let level: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @StateObject private var state = DriftState()

    nonisolated var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<Double, Double>> {
        get { .init(.init(across, down), .init(hearing, working)) }
        set {
            across = newValue.first.first
            down = newValue.first.second
            hearing = newValue.second.first
            working = newValue.second.second
        }
    }

    var body: some View {
        Group {
            if let flow = state.flow {
                DriftView(flow: flow, across: across, down: down, hearing: hearing, working: working, level: level,
                          dark: scheme == .dark, moves: !reduced && !state.savesPower)
            } else {
                Color.clear
            }
        }
        .frame(width: DriftRenderer.size.width, height: DriftRenderer.size.height)
        .task { state.flow = await DriftFlow.shared.value }
    }
}

@MainActor private final class DriftState: ObservableObject {
    @Published var flow: DriftFlow?
    @Published var savesPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    init() {
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.savesPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
    }
}

/// One swarm for the whole time the app runs, so it goes on where it was when the island comes back.
@MainActor private final class DriftFlow {
    static let shared = Task { @MainActor () -> DriftFlow? in
        guard let renderer = await DriftRenderer.shared.value else { return nil }
        let swarm = await Task.detached(priority: .utility) { DriftSwarm() }.value
        return DriftFlow(renderer, swarm)
    }

    let renderer: DriftRenderer
    private var swarm: DriftSwarm
    /// Taken in turns, so that none is written while the last picture is still being drawn from it.
    private let buffers: [any MTLBuffer]
    private var turn = 0
    private var last = CACurrentMediaTime()

    private init?(_ renderer: DriftRenderer, _ swarm: DriftSwarm) {
        let length = MemoryLayout<DriftSwarm.Speck>.stride * DriftSwarm.count
        buffers = (0..<3).compactMap { _ in renderer.device.makeBuffer(length: length, options: .storageModeShared) }
        guard buffers.count == 3 else { return nil }
        self.renderer = renderer
        self.swarm = swarm
    }

    func draw(across: CGFloat, down: CGFloat, hearing: Double, working: Double, level: Double, dark: Bool, moves: Bool, in view: MTKView) {
        let now = CACurrentMediaTime()
        if moves { swarm.step(ms: (now - last) * 1_000, hearing: hearing, working: working, level: level) }
        last = now
        turn = (turn + 1) % buffers.count
        swarm.write(to: buffers[turn].contents().assumingMemoryBound(to: DriftSwarm.Speck.self), across: Float(across), down: Float(down))
        renderer.draw(buffers[turn], dark: dark, in: view)
    }
}

private struct DriftView: NSViewRepresentable {
    let flow: DriftFlow
    let across: CGFloat, down: CGFloat, hearing: Double, working: Double, level: Double, dark: Bool, moves: Bool

    func makeNSView(context: Context) -> QuietMetalView { QuietMetalView(device: flow.renderer.device, size: DriftRenderer.size) }

    func updateNSView(_ view: QuietMetalView, context: Context) {
        // From one picture to the next a speck moves by half a dot of the screen, at rest and at work. More pictures look the same and
        // cost twice as much. Fewer look like stutter.
        view.show(rate: hearing == 0 && working == 0 ? 30 : 60, moves: moves) { view in
            flow.draw(across: across, down: down, hearing: hearing, working: working, level: level, dark: dark, moves: moves, in: view)
        }
    }
}

final class DriftRenderer: Sendable {
    static let shared = Task.detached(priority: .utility) { try? DriftRenderer() }
    static let size = CGSize(width: 680, height: 430)

    let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState

    init?() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "driftSpeck")
        descriptor.fragmentFunction = library.makeFunction(name: "driftInk")
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        self.device = device
        self.queue = queue
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    @MainActor func draw(_ specks: any MTLBuffer, dark: Bool, in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable, let buffer = queue.makeCommandBuffer() else { return }
        encode(specks, dark: dark, scale: Float(view.drawableSize.width / Self.size.width), pass: pass, into: buffer)
        buffer.present(drawable)
        buffer.commit()
    }

    private func encode(_ specks: any MTLBuffer, dark: Bool, scale: Float, pass: MTLRenderPassDescriptor, into buffer: any MTLCommandBuffer) {
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let values: [SIMD4<Float>] = [
            SIMD4(Float(Self.size.width), Float(Self.size.height), scale, 0),
            dark ? SIMD4(0.93, 0.95, 0.98, 1) : SIMD4(0.216, 0.208, 0.184, 1),
            dark ? SIMD4(0.384, 0.659, 0.965, 1) : SIMD4(0.137, 0.514, 0.886, 1)
        ]
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(values, length: MemoryLayout<SIMD4<Float>>.stride * values.count, index: 0)
        encoder.setVertexBuffer(specks, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: DriftSwarm.count)
        encoder.endEncoding()
    }

    /// The dust alone, for tests and for looking at it without a screen. On sand or on night, twice the size.
    @MainActor func picture(of swarm: DriftSwarm, across: Float, down: Float, dark: Bool) -> NSBitmapImageRep? {
        let wide = Int(Self.size.width) * 2, high = Int(Self.size.height) * 2
        let plan = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: wide, height: high, mipmapped: false)
        plan.usage = [.renderTarget]
        plan.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: plan), let buffer = queue.makeCommandBuffer(),
              let specks = device.makeBuffer(length: MemoryLayout<DriftSwarm.Speck>.stride * DriftSwarm.count, options: .storageModeShared),
              let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: wide * 4, bitsPerPixel: 32), let bytes = picture.bitmapData else { return nil }
        swarm.write(to: specks.contents().assumingMemoryBound(to: DriftSwarm.Speck.self), across: across, down: down)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = dark ? MTLClearColorMake(0.16, 0.16, 0.18, 1) : MTLClearColorMake(0.85, 0.73, 0.6, 1)
        encode(specks, dark: dark, scale: 2, pass: pass, into: buffer)
        buffer.commit()
        buffer.waitUntilCompleted()
        texture.getBytes(bytes, bytesPerRow: wide * 4, from: MTLRegionMake2D(0, 0, wide, high), mipmapLevel: 0)
        // Blue comes first there, red here.
        for i in stride(from: 0, to: wide * high * 4, by: 4) { (bytes[i], bytes[i + 2]) = (bytes[i + 2], bytes[i]) }
        return picture
    }

    /// Each speck is a short line with round ends, from where it is to where it just was.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Speck {
        float4 position [[position]];
        float2 at;
        float2 head [[flat]];
        float2 tail [[flat]];
        float thick [[flat]];
        float4 color [[flat]];
    };

    vertex Speck driftSpeck(uint corner [[vertex_id]], uint i [[instance_id]], constant float4 *d [[buffer(0)]], const device float4 *specks [[buffer(1)]]) {
        float4 place = specks[2 * i], look = specks[2 * i + 1];
        float scale = d[0].z;
        Speck out;
        out.head = place.xy * scale;
        out.tail = out.head - place.zw * scale;
        out.thick = .425f * scale;
        float2 along = out.head - out.tail;
        along = length(along) > .01f ? normalize(along) : float2(1, 0);
        float room = out.thick + 1;
        out.at = ((corner & 1) ? out.head + along * room : out.tail - along * room) + float2(-along.y, along.x) * ((corner & 2) ? room : -room);
        out.position = float4(out.at.x / (d[0].x * scale * .5f), -out.at.y / (d[0].y * scale * .5f), 0, 1);
        float4 ink = mix(d[1], d[2], look.y);
        out.color = float4(ink.rgb * look.x, look.x);
        return out;
    }

    fragment float4 driftInk(Speck in [[stage_in]]) {
        float2 line = in.head - in.tail, from = in.at - in.tail;
        float part = saturate(dot(from, line) / max(dot(line, line), .0001f));
        return in.color * saturate(in.thick + .5f - length(from - line * part));
    }
    """
}
