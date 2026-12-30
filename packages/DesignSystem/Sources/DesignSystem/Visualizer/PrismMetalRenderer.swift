import Foundation
#if canImport(MetalKit)
import MetalKit
import QuartzCore
#endif

/// Candidate-only clock storage. No timer, playback or observation authority.
struct PrismNoiseUniform: Sendable {
    var fraction: SIMD2<Float> = .zero
    var origin: SIMD2<UInt32> = .zero
}

struct PrismNoiseTranslation: Sendable {
    private(set) var fraction: SIMD2<Double>
    private(set) var origin: SIMD2<UInt32>

    init(fraction: SIMD2<Double> = .zero, origin: SIMD2<UInt32> = .zero) {
        self.fraction = fraction
        self.origin = origin
    }

    mutating func advance(by delta: SIMD2<Double>) {
        // The clock admits at most 0.019 shader-time units per frame.
        guard delta.x.isFinite, delta.y.isFinite,
              abs(delta.x) <= 1, abs(delta.y) <= 1 else { return }
        for lane in 0..<2 {
            let next = fraction[lane] + delta[lane]
            let carry = next.rounded(.down)
            fraction[lane] = next - carry
            origin[lane] = origin[lane] &+ UInt32(truncatingIfNeeded: Int64(carry))
        }
    }

    var packed: PrismNoiseUniform {
        var value = PrismNoiseUniform(origin: origin)
        for lane in 0..<2 {
            let rounded = Float(fraction[lane])
            // A rounded Float(1) belongs to the next integer cell, never this cell.
            if rounded == 1 {
                value.fraction[lane] = 0
                value.origin[lane] = value.origin[lane] &+ 1
            } else {
                value.fraction[lane] = rounded
            }
        }
        return value
    }
}

struct PrismBoundedClock: Sendable {
    private(set) var angularTurns: Double = 0
    private(set) var colorTurns: Double = 0
    private(set) var vortex = PrismNoiseTranslation()
    private(set) var topography = PrismNoiseTranslation()
    private(set) var nebula = PrismNoiseTranslation()
    private(set) var glassX = PrismNoiseTranslation()
    private(set) var glassY = PrismNoiseTranslation()
    private(set) var ink = PrismNoiseTranslation()

    mutating func advance(delta: Double) {
        guard delta.isFinite, delta > 0 else { return }
        let shaderDelta = min(0.1, delta) * 0.19
        angularTurns = Self.unit(angularTurns + shaderDelta / (200 * Double.pi))
        colorTurns = Self.unit(colorTurns + shaderDelta / 1_000)
        vortex.advance(by: SIMD2(shaderDelta * 0.08, 0))
        topography.advance(by: SIMD2(shaderDelta * 0.12, -shaderDelta * 0.08))
        nebula.advance(by: SIMD2(-shaderDelta * 0.18, 0))
        glassX.advance(by: SIMD2(shaderDelta * 0.16, 0))
        glassY.advance(by: SIMD2(0, -shaderDelta * 0.13))
        ink.advance(by: SIMD2(0, shaderDelta * 0.26))
    }

    static func unit(_ value: Double) -> Double { value - value.rounded(.down) }

    static func packedUnit(_ value: Double) -> Float {
        let rounded = Float(unit(value))
        return rounded == 1 ? 0 : rounded
    }

    var angularPhase: Float { Self.packedUnit(angularTurns) }
    var colorPhase: Float { Self.packedUnit(colorTurns) }
}

extension PrismVisualizerStatus {
    /// Preserve the motion request so Metal can retry without requesting audio.
    mutating func drawableUnavailable() {
        actualWidth = nil
        actualHeight = nil
        detail = "A Metal drawable is temporarily unavailable. Waiting to retry."
    }
}

#if canImport(MetalKit)
/// UI and delegate callbacks are MainActor-isolated by the installed MetalKit SDK.
@MainActor
final class PrismMetalRenderer: NSObject, MTKViewDelegate {
    private weak var view: PrismMetalSurface?
    private var input: PrismVisualizerInput?
    private var resources: PrismMetalResources?
    private var setupTask: Task<Void, Never>?
    private var stillTask: Task<Void, Never>?
    private var reporter: (@MainActor (PrismVisualizerStatus) -> Void)?
    private var currentStatus = PrismVisualizerStatus()
    private var deliveredStatus: PrismVisualizerStatus?
    private var uniforms = PrismVisualizerUniforms(palette: nil, width: 1_920, height: 1_080)
    private let availableFrames = DispatchSemaphore(value: 2)
    private var configuration = 0
    private var needsVerification = true
    private var waitingForDrawable = false
    private var needsStill = false
    private var lastTime: CFTimeInterval?
    private var clock = PrismBoundedClock()
    private var isShutdown = false

    func makeView() -> PrismMetalSurface {
        let surface = PrismMetalSurface(frame: .zero, device: nil)
        surface.autoResizeDrawable = false
        surface.drawableSize = CGSize(width: 1_920, height: 1_080)
        surface.preferredFramesPerSecond = 30
        surface.colorPixelFormat = .bgra8Unorm
        surface.framebufferOnly = true
        surface.depthStencilPixelFormat = .invalid
        surface.sampleCount = 1
        surface.clearColor = MTLClearColorMake(0, 0, 0, 0)
        surface.enableSetNeedsDisplay = false
        surface.isPaused = true
        #if os(macOS)
        surface.wantsLayer = true
        #else
        surface.isOpaque = false
        surface.backgroundColor = .clear
        #endif
        let metalLayer = surface.layer as? CAMetalLayer
        metalLayer?.isOpaque = false
        metalLayer?.maximumDrawableCount = 3
        metalLayer?.allowsNextDrawableTimeout = true
        metalLayer?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        #if os(macOS)
        metalLayer?.displaySyncEnabled = true
        #endif
        surface.delegate = self
        surface.visibilityChanged = { [weak self] in self?.updateActivity() }
        view = surface
        return surface
    }

    func update(_ newInput: PrismVisualizerInput, report: @escaping @MainActor (PrismVisualizerStatus) -> Void) {
        guard !isShutdown else { return }
        reporter = report
        let changedQuality = input?.quality != newInput.quality
        let changedArtwork = input?.palette != newInput.palette
        let changedContent = changedArtwork || input?.style != newInput.style || input?.colors != newInput.colors
        let resumed = input?.allowsStill != true && newInput.allowsStill
        input = newInput
        if changedQuality || changedContent {
            configuration += 1
            needsVerification = true
            waitingForDrawable = false
            if changedQuality {
                currentStatus = PrismVisualizerStatus(quality: newInput.quality)
            } else {
                currentStatus.actualWidth = nil
                currentStatus.actualHeight = nil
            }
            view?.isPaused = true
        }
        if changedQuality {
            view?.drawableSize = CGSize(width: newInput.quality.pixelWidth, height: newInput.quality.pixelHeight)
        }
        if changedQuality || changedContent {
            uniforms = PrismVisualizerUniforms(palette: newInput.palette, style: newInput.style, colors: newInput.colors,
                width: newInput.quality.pixelWidth, height: newInput.quality.pixelHeight)
        }
        if changedQuality || changedContent || resumed { needsStill = true }
        if resources == nil, setupTask == nil, currentStatus.failure == nil, newInput.allowsStill { prepareResources() }
        updateActivity()
    }

    private func prepareResources() {
        setupTask = Task { [weak self] in
            do {
                let prepared = try await PrismMetalResources.make()
                guard !Task.isCancelled, let self, !isShutdown else { return }
                resources = prepared
                view?.device = prepared.device
                setupTask = nil
                updateActivity()
            } catch is CancellationError { }
            catch {
                guard let self, !isShutdown else { return }
                setupTask = nil
                fail("Metal could not prepare the visualizer on this device.")
            }
        }
    }

    private func updateActivity() {
        guard let input, let view, !isShutdown else { return }
        let available = resources != nil && currentStatus.failure == nil
        let running = input.animates && view.isOnscreen && available
        view.isPaused = !running
        if !running { lastTime = nil }
        currentStatus.isAnimating = running
        if currentStatus.failure == nil {
            if waitingForDrawable, input.allowsStill, view.isOnscreen, available { currentStatus.drawableUnavailable() }
            else if let pauseReason = input.pauseReason { currentStatus.detail = pauseReason }
            else if !view.isOnscreen { currentStatus.detail = "Paused while offscreen." }
            else if !available { currentStatus.detail = "Preparing Metal visualizer…" }
            else if currentStatus.actualWidth == nil { currentStatus.detail = "Waiting to verify the requested drawable resolution…" }
            else { currentStatus.detail = input.hasAudioLevels ? "Level-reactive artwork · 30 fps requested." : "Ambient artwork · audio levels unavailable · 30 fps requested." }
        }
        emitStatus()
        if !running, input.allowsStill, view.isOnscreen, available, needsStill, stillTask == nil {
            stillTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                stillTask = nil
                guard let input = self.input, input.allowsStill, let view = self.view, view.isOnscreen else { return }
                view.draw()
            }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // The acquired texture, rather than this anticipated size, is the verification authority.
    }

    func draw(in view: MTKView) {
        guard !isShutdown, let surface = self.view, surface.isOnscreen,
              let input, input.allowsStill, let resources, currentStatus.failure == nil,
              input.animates || needsStill else { return }
        // Nonblocking admission bounds GPU work; Metal drawable acquisition can still time out.
        guard availableFrames.wait(timeout: .now()) == .success else { return }
        var committed = false
        defer { if !committed { availableFrames.signal() } }
        guard let drawable = view.currentDrawable else {
            // Fence a pending completion from before the loss, even at the same
            // quality. An active MTKView retries on its own next draw.
            if !waitingForDrawable { configuration &+= 1 }
            waitingForDrawable = true
            needsVerification = true
            needsStill = true
            lastTime = nil
            currentStatus.drawableUnavailable()
            emitStatus()
            return
        }
        waitingForDrawable = false
        let width = drawable.texture.width
        let height = drawable.texture.height
        guard width == input.quality.pixelWidth, height == input.quality.pixelHeight else {
            currentStatus.actualWidth = width
            currentStatus.actualHeight = height
            fail("Requested \(input.quality.pixelWidth) × \(input.quality.pixelHeight), but Metal provided \(width) × \(height). Rendering paused.")
            return
        }
        guard let descriptor = view.currentRenderPassDescriptor,
              let command = resources.queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else {
            fail("Metal could not create the next visualizer frame.")
            return
        }
        let now = CACurrentMediaTime()
        if input.animates, let lastTime { clock.advance(delta: now - lastTime) }
        lastTime = input.animates ? now : nil
        let reactive = input.animates && currentStatus.actualWidth == width && currentStatus.actualHeight == height
            && input.hasAudioLevels
        let rms = reactive ? Float(min(1, max(0, input.rms ?? 0))) : 0
        let peak = reactive ? Float(min(1, max(0, input.peak ?? 0))) : 0
        uniforms.motion = SIMD4(clock.angularPhase, rms, peak, reactive ? 1 : 0)
        uniforms.viewport = SIMD4(Float(width), Float(height), Float(input.style.shaderIndex), clock.colorPhase)
        uniforms.vortex = clock.vortex.packed
        uniforms.topography = clock.topography.packed
        uniforms.nebula = clock.nebula.packed
        uniforms.glassX = clock.glassX.packed
        uniforms.glassY = clock.glassY.packed
        uniforms.ink = clock.ink.packed
        encoder.setRenderPipelineState(resources.pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PrismVisualizerUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        let frameConfiguration = configuration
        let verifiesResolution = needsVerification
        let permits = availableFrames
        command.addCompletedHandler { [weak self] buffer in
            permits.signal()
            let failed = buffer.status == .error
            if verifiesResolution || failed {
                Task { @MainActor [weak self] in
                    guard let self, !isShutdown, configuration == frameConfiguration else { return }
                    if failed { fail("The GPU could not finish the visualizer frame. Rendering paused.") }
                    else {
                        currentStatus.actualWidth = width
                        currentStatus.actualHeight = height
                        updateActivity()
                    }
                }
            }
        }
        command.present(drawable)
        command.commit()
        committed = true
        needsVerification = false
        needsStill = false
    }

    private func fail(_ message: String) {
        currentStatus.failure = message
        currentStatus.detail = message
        currentStatus.isAnimating = false
        view?.isPaused = true
        emitStatus()
    }

    private func emitStatus() {
        let value = currentStatus
        guard deliveredStatus != value else { return }
        // Defers bindings written by representable updates and discards superseded reports.
        Task { @MainActor [weak self] in
            guard let self, !isShutdown, currentStatus == value, deliveredStatus != value else { return }
            deliveredStatus = value
            reporter?(value)
        }
    }

    func shutdown() {
        isShutdown = true
        setupTask?.cancel()
        stillTask?.cancel()
        setupTask = nil
        stillTask = nil
        view?.isPaused = true
        view?.delegate = nil
        view?.visibilityChanged = nil
        view?.releaseDrawables()
        reporter = nil
        resources = nil
    }
}
#endif
