#if os(tvOS)
import CoreModels
import CoreNetworking
import MetalKit
import SwiftUI

struct SpatialStageState: Equatable {
    enum DisplayMode { case sidebarPreview, fullScreenTest }

    let layout: ChannelLayout
    let activeChannel: SpeakerChannel?
    let audioLevel: Float
    let mode: DisplayMode
    var previewYaw: Float = 0

    static let frontAngle = Float.pi / 6
    static let sideFive = Float.pi * 110 / 180
    static let sideSeven = Float.pi / 2
    static let rearAngle = Float.pi * 145 / 180

    func angle(for channel: SpeakerChannel) -> Float? {
        switch channel {
        case .frontLeft: -Self.frontAngle
        case .center: 0
        case .frontRight: Self.frontAngle
        case .surroundLeft: layout == .fiveOne ? -Self.sideFive : -Self.sideSeven
        case .surroundRight: layout == .fiveOne ? Self.sideFive : Self.sideSeven
        case .rearLeft: layout == .sevenOne ? -Self.rearAngle : nil
        case .rearRight: layout == .sevenOne ? Self.rearAngle : nil
        case .subwoofer: nil
        }
    }
}

struct SpatialStageView: UIViewRepresentable {
    let state: SpatialStageState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase

    func makeCoordinator() -> Renderer { Renderer(state) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.backgroundColor = .black
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.colorPixelFormat = .bgra8Unorm
        view.isPaused = true
        view.delegate = context.coordinator
        context.coordinator.prepare(view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        let renderer = context.coordinator
        renderer.state = state
        renderer.still = reduceMotion
        renderer.opaque = reduceTransparency
        renderer.active = scenePhase == .active
        renderer.refresh(view)
    }

    static func dismantleUIView(_ view: MTKView, coordinator: Renderer) {
        view.isPaused = true
        view.delegate = nil
        coordinator.setup?.cancel()
    }

    @MainActor
    final class Renderer: NSObject, MTKViewDelegate {
        var state: SpatialStageState
        var still = false
        var opaque = false
        var active = false
        var setup: Task<Void, Never>?
        private var queue: MTLCommandQueue?
        private var pipeline: MTLRenderPipelineState?
        private var animation: SpatialStageMotion
        private var previous: CFTimeInterval = 0

        init(_ state: SpatialStageState) {
            self.state = state
            animation = SpatialStageMotion(state)
        }

        func prepare(_ view: MTKView) {
            guard let device = view.device, let queue = device.makeCommandQueue(),
                  let url = Bundle.main.url(forResource: "SpatialStage", withExtension: "metal", subdirectory: "HDMITests")
            else {
                PlozzLog.app.error("Spatial stage: Metal device or shader unavailable")
                return
            }
            self.queue = queue
            setup = Task { [weak self, weak view] in
                do {
                    let source = try String(contentsOf: url, encoding: .utf8)
                    let library = try await device.makeLibrary(source: source, options: nil)
                    let descriptor = MTLRenderPipelineDescriptor()
                    descriptor.vertexFunction = library.makeFunction(name: "stageVertex")
                    descriptor.fragmentFunction = library.makeFunction(name: "stageFragment")
                    descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
                    let pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)
                    guard let self, let view, !Task.isCancelled else { return }
                    self.pipeline = pipeline
                    self.refresh(view)
                } catch {
                    if !Task.isCancelled { PlozzLog.app.error("Spatial stage: shader setup failed (\((error as NSError).code))") }
                }
            }
        }

        func refresh(_ view: MTKView) {
            view.preferredFramesPerSecond = state.mode == .sidebarPreview ? 24 : 60
            view.enableSetNeedsDisplay = still
            view.isPaused = !active || still || pipeline == nil
            if still && active { view.setNeedsDisplay() }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard active, let pipeline, let buffer = queue?.makeCommandBuffer(),
                  let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            let now = CACurrentMediaTime()
            let dt = Float(min(now - previous, 0.1))
            previous = now
            animation.update(state, dt: dt, still: still)
            var uniforms = animation.uniforms(size: view.drawableSize, opaque: opaque)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SpatialStageMotion.Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
        }
    }
}

struct SpatialStageMotion {
    struct Uniforms {
        var viewport: SIMD4<Float>
        var light: SIMD4<Float>
        var effects: SIMD4<Float>
        var front: SIMD4<Float>
        var sides: SIMD4<Float>
    }

    private var layout: Float
    private var yaw: Float
    private var angle: Float = 0
    private var trail: Float = 0
    private var lit: Float = 0
    private var bass: Float = 0
    private var wave: Float = 0
    private var clock: Float = 0
    private var level: Float = 0
    private let front: SIMD4<Float>
    private let sides: SIMD4<Float>

    init(_ state: SpatialStageState) {
        layout = state.layout == .sevenOne ? 1 : 0
        yaw = state.mode == .sidebarPreview ? state.previewYaw : 0
        front = .init(-SpatialStageState.frontAngle, 0, SpatialStageState.frontAngle, 0)
        sides = .init(SpatialStageState.sideFive, SpatialStageState.sideSeven, SpatialStageState.rearAngle, 0)
    }

    mutating func update(_ state: SpatialStageState, dt: Float, still: Bool) {
        let ease: Float = still ? 1 : 1 - exp(-dt * 8)
        let target = state.activeChannel.flatMap(state.angle)
        let lfe = state.activeChannel == .subwoofer
        layout += ((state.layout == .sevenOne ? 1 : 0) - layout) * ease
        yaw += ((state.mode == .sidebarPreview ? state.previewYaw : 0) - yaw) * ease
        let targetLevel = state.audioLevel.isFinite ? min(1, max(0, state.audioLevel)) : 0
        level += (targetLevel - level) * (still ? 1 : 1 - exp(-dt * 22))
        if let target {
            let delta = atan2(sin(target - angle), cos(target - angle))
            let step = lit < 0.01 || still ? delta : delta * (1 - exp(-dt * 12))
            angle += step
            trail = still || lit < 0.01 ? 0 : trail * exp(-dt * 10) + step
        } else {
            trail = 0
        }
        lit += ((target == nil ? 0 : 1) - lit) * ease
        if lfe && bass < 0.01 { wave = still ? 0.5 : 0 }
        bass += ((lfe ? 1 : 0) - bass) * ease
        if !still {
            clock += dt
            if lfe { wave += dt * 0.55 }
        }
    }

    func uniforms(size: CGSize, opaque: Bool) -> Uniforms {
        .init(viewport: .init(Float(size.width), Float(size.height), clock, layout),
              light: .init(angle + yaw, lit, max(-0.75, min(0.75, trail)), level),
              effects: .init(yaw, bass, wave, opaque ? 1 : 0), front: front, sides: sides)
    }
}
#endif
