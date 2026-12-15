import Metal
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation

struct RenderUniforms {
    var viewportPoints: SIMD2<Float>
    var pointToPixel: Float
}

// Offscreen visual test: runs the same simulation and the same Metal
// shaders as the app, renders one frame over a fake desktop scene.

let W = 1280, H = 800
let scale: Float = 2.0

let sim = SnowSimulation(screenSize: CGSize(width: W, height: H))
sim.targetFlakeCount = Int(Float(W) * Float(SnowIntensity.medium.flakesPerScreenWidth))
sim.windStrength = Float(WindStrength.breeze.rawValue)

let windows: [UInt32: CGRect] = [
    100: CGRect(x: 120, y: 170, width: 520, height: 360),
    101: CGRect(x: 730, y: 330, width: 440, height: 300),
    102: CGRect(x: 500, y: 80, width: 380, height: 250),
]
sim.syncSurfaces(windowFrames: windows)

// Fast-forward 60 simulated seconds so caps and the ground drift build up.
for _ in 0..<(60 * 60) { sim.update(dt: 1.0 / 60.0) }

guard let device = MTLCreateSystemDefaultDevice(),
      let queue = device.makeCommandQueue() else {
    fatalError("no Metal device")
}
let library = try! device.makeLibrary(source: metalShaderSource, options: nil)

func makePipeline(_ vs: String, _ fs: String) -> MTLRenderPipelineState {
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = library.makeFunction(name: vs)!
    d.fragmentFunction = library.makeFunction(name: fs)!
    d.colorAttachments[0].pixelFormat = .bgra8Unorm
    d.colorAttachments[0].isBlendingEnabled = true
    d.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
    d.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
    d.colorAttachments[0].sourceAlphaBlendFactor = .sourceAlpha
    d.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
    return try! device.makeRenderPipelineState(descriptor: d)
}

let columnPipeline = makePipeline("columnVS", "columnFS")
let flakePipeline = makePipeline("flakeVS", "flakeFS")

let maxFlakes = 8000, maxColumns = 4096
let flakeBuffer = device.makeBuffer(length: maxFlakes * MemoryLayout<FlakeRenderData>.stride, options: .storageModeShared)!
let columnBuffer = device.makeBuffer(length: maxColumns * MemoryLayout<ColumnRenderData>.stride, options: .storageModeShared)!

let texDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                       width: W * Int(scale),
                                                       height: H * Int(scale),
                                                       mipmapped: false)
texDesc.usage = [.renderTarget, .shaderRead]
texDesc.storageMode = .managed
let texture = device.makeTexture(descriptor: texDesc)!

let pass = MTLRenderPassDescriptor()
pass.colorAttachments[0].texture = texture
pass.colorAttachments[0].loadAction = .clear
pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
pass.colorAttachments[0].storeAction = .store

var uniforms = RenderUniforms(viewportPoints: SIMD2<Float>(Float(W), Float(H)), pointToPixel: scale)

let cmd = queue.makeCommandBuffer()!
let enc = cmd.makeRenderCommandEncoder(descriptor: pass)!

let columnCount = sim.columnRenderData(into: columnBuffer.contents().bindMemory(to: ColumnRenderData.self, capacity: maxColumns), capacity: maxColumns)
print("columns:", columnCount)
if columnCount > 0 {
    enc.setRenderPipelineState(columnPipeline)
    enc.setVertexBuffer(columnBuffer, offset: 0, index: 0)
    enc.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: columnCount)
}

let flakeCount = sim.flakeRenderData(into: flakeBuffer.contents().bindMemory(to: FlakeRenderData.self, capacity: maxFlakes), capacity: maxFlakes)
print("flakes:", flakeCount)
if flakeCount > 0 {
    enc.setRenderPipelineState(flakePipeline)
    enc.setVertexBuffer(flakeBuffer, offset: 0, index: 0)
    enc.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: flakeCount)
}

enc.endEncoding()
let blit = cmd.makeBlitCommandEncoder()!
blit.synchronize(resource: texture)
blit.endEncoding()
cmd.commit()
cmd.waitUntilCompleted()

// Read back the snow layer.
let pxW = W * Int(scale), pxH = H * Int(scale)
var pixels = [UInt8](repeating: 0, count: pxW * pxH * 4)
texture.getBytes(&pixels, bytesPerRow: pxW * 4, from: MTLRegionMake2D(0, 0, pxW, pxH), mipmapLevel: 0)

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let snowCtx = CGContext(data: &pixels, width: pxW, height: pxH, bitsPerComponent: 8,
                              bytesPerRow: pxW * 4, space: colorSpace,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let snowImage = snowCtx.makeImage() else {
    fatalError("image readback failed")
}

// Composite over a fake desktop: night gradient + dark window rects.
guard let out = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8,
                          bytesPerRow: 0, space: colorSpace,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("no out ctx")
}
let grad = CGGradient(colorsSpace: colorSpace,
                      colors: [CGColor(red: 0.10, green: 0.12, blue: 0.34, alpha: 1),
                               CGColor(red: 0.32, green: 0.22, blue: 0.55, alpha: 1)] as CFArray,
                      locations: [0, 1])!
out.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: CGFloat(pxH)), options: [])
out.setFillColor(CGColor(red: 0.13, green: 0.13, blue: 0.16, alpha: 1))
for (_, f) in windows {
    // CGContext is y-up; sim coordinates are y-down — flip here.
    let rect = CGRect(x: f.origin.x * CGFloat(scale),
                      y: (CGFloat(H) - f.origin.y - f.height) * CGFloat(scale),
                      width: f.width * CGFloat(scale),
                      height: f.height * CGFloat(scale))
    out.fill(rect)
    // fake title bar
    out.setFillColor(CGColor(red: 0.22, green: 0.22, blue: 0.25, alpha: 1))
    out.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 28 * CGFloat(scale)))
    out.setFillColor(CGColor(red: 0.13, green: 0.13, blue: 0.16, alpha: 1))
}
out.draw(snowImage, in: CGRect(x: 0, y: 0, width: pxW, height: pxH))

let final = out.makeImage()!
let url = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "preview.png")
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, final, nil)
CGImageDestinationFinalize(dest)
print("saved:", url.path)
