import MetalKit

/// Draws one screen's snowfall: two instanced draw calls per frame
/// (settled snow, then falling flakes) into a transparent MTKView.
final class SnowRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let flakePipeline: MTLRenderPipelineState
    private let columnPipeline: MTLRenderPipelineState

    private let flakeBuffer: MTLBuffer
    private let columnBuffer: MTLBuffer

    private let maxFlakes = 8000
    private let maxColumns = 4096

    private var lastTimestamp: CFTimeInterval = 0

    let sim: SnowSimulation

    init?(sim: SnowSimulation) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.commandQueue = queue
        self.sim = sim

        guard let library = try? device.makeLibrary(source: metalShaderSource, options: nil),
              let flakeVS = library.makeFunction(name: "flakeVS"),
              let flakeFS = library.makeFunction(name: "flakeFS"),
              let columnVS = library.makeFunction(name: "columnVS"),
              let columnFS = library.makeFunction(name: "columnFS") else { return nil }

        func makePipeline(vertex: MTLFunction, fragment: MTLFunction) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = vertex
            d.fragmentFunction = fragment
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            d.colorAttachments[0].isBlendingEnabled = true
            d.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            d.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            d.colorAttachments[0].sourceAlphaBlendFactor = .sourceAlpha
            d.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: d)
        }

        guard let fp = makePipeline(vertex: flakeVS, fragment: flakeFS),
              let cp = makePipeline(vertex: columnVS, fragment: columnFS) else { return nil }
        self.flakePipeline = fp
        self.columnPipeline = cp

        guard let fb = device.makeBuffer(length: maxFlakes * MemoryLayout<FlakeRenderData>.stride,
                                         options: .storageModeShared),
              let cb = device.makeBuffer(length: maxColumns * MemoryLayout<ColumnRenderData>.stride,
                                         options: .storageModeShared) else { return nil }
        self.flakeBuffer = fb
        self.columnBuffer = cb

        super.init()
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt: Float
        if lastTimestamp == 0 {
            dt = 1.0 / 60.0
        } else {
            dt = Float(now - lastTimestamp)
        }
        lastTimestamp = now

        syncSettings()
        sim.update(dt: dt)

        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let command = commandQueue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }

        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store

        var uniforms = RenderUniforms(
            viewportPoints: SIMD2<Float>(Float(sim.screenSize.width), Float(sim.screenSize.height)),
            pointToPixel: Float(view.drawableSize.width) / Float(sim.screenSize.width)
        )

        // 1. Settled snow (behind the falling flakes).
        let columnCount = sim.columnRenderData(
            into: columnBuffer.contents().bindMemory(to: ColumnRenderData.self, capacity: maxColumns),
            capacity: maxColumns
        )
        if columnCount > 0 {
            encoder.setRenderPipelineState(columnPipeline)
            encoder.setVertexBuffer(columnBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: columnCount)
        }

        // 2. Falling flakes.
        let flakeCount = sim.flakeRenderData(
            into: flakeBuffer.contents().bindMemory(to: FlakeRenderData.self, capacity: maxFlakes),
            capacity: maxFlakes
        )
        if flakeCount > 0 {
            encoder.setRenderPipelineState(flakePipeline)
            encoder.setVertexBuffer(flakeBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: flakeCount)
        }

        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }

    private func syncSettings() {
        let s = Settings.shared
        sim.snowEnabled = s.snowEnabled
        sim.accumulationEnabled = s.accumulationEnabled
        sim.windStrength = Float(s.wind.rawValue)
        sim.targetFlakeCount = Int(Float(sim.screenSize.width) * Float(s.intensity.flakesPerScreenWidth))
    }
}

/// Mirrors RenderUniforms in Shaders.metal.
struct RenderUniforms {
    var viewportPoints: SIMD2<Float>
    var pointToPixel: Float
}
