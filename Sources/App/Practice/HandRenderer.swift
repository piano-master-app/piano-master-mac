import AppKit
import Metal
import PracticeKit
import simd

/// 看手的角度。dir 是注视点到相机的方向，at 是相对两手中间的注视点，fov 是镜头张角。
enum HandAngle: String, CaseIterable {
    case player = "弹琴者", top = "俯视", side = "侧面"
    var look: (dir: V3, at: V3, fov: Double) {
        switch self {
        case .player: (V3(0, 0.80, 0.74), V3(0, 14, -66), 32)
        case .top: (V3(0, 1, 0.16), V3(0, 10, -64), 26)
        case .side: (V3(-0.90, 0.36, 0.52), V3(0, 22, -66), 24)
        }
    }
    /// 编号贴在手指的哪里：从身后看，指尖常被自己的手指挡住，贴在中间一节上。j 是这根手指的四个关节。
    func spot(_ j: [V3], _ finger: Int) -> V3 { (self == .player && finger > 0 ? j[1] * 0.45 + j[2] * 0.55 : j[3] * 0.45 + j[2] * 0.55) + V3(0, 9, 0) }
}

/// 用 Metal 画琴键和双手。模型和着色器载入一次，全程序共用。
@MainActor
final class HandRenderer {
    static let shared = try? HandRenderer()
    static let format = MTLPixelFormat.bgra8Unorm_srgb, samples = 4, background = MTLClearColor(red: 0.030, green: 0.032, blue: 0.040, alpha: 1)
    static let shape: HandShape? = resource("shape.json").flatMap { try? HandShape($0) }

    let device: MTLDevice
    private let queue: MTLCommandQueue, solid: MTLRenderPipelineState, skin: MTLRenderPipelineState, solidShadow: MTLRenderPipelineState, skinShadow: MTLRenderPipelineState
    private let depth: MTLDepthStencilState, sampler: MTLSamplerState, shadow: MTLTexture
    private let solids: MTLBuffer, solidCount: Int, hand: MTLBuffer, vertexBytes: Int, indexCount: Int
    private struct Frame { var view = simd_float4x4(), light = simd_float4x4(), eye = SIMD4<Float>(), sun = SIMD4<Float>() }
    private struct BoneQ { var r = SIMD4<Float>(), d = SIMD4<Float>() }
    private var camera = simd_float4x4()
    /// 上一次画的时候相机在哪。
    private(set) var eye = V3()

    private static func resource(_ name: String) -> Data? { Bundle.main.resourceURL.flatMap { try? Data(contentsOf: $0.appendingPathComponent("hand/\(name)")) } }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(), let source = Self.resource("hand.metal"), let mesh = Self.resource("hand.bin"), let keys = Self.resource("keys.bin") else { throw ScoreFormatError(loc("这台 Mac 画不了手势")) }
        self.device = device; self.queue = queue
        // 着色器在启动时编译，构建时就不需要另装 Metal 工具链
        let lib = try device.makeLibrary(source: String(decoding: source, as: UTF8.self), options: nil)
        func pipe(_ v: String, _ f: String?) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor(); d.vertexFunction = lib.makeFunction(name: v); d.depthAttachmentPixelFormat = .depth32Float
            if let f { d.fragmentFunction = lib.makeFunction(name: f); d.colorAttachments[0].pixelFormat = Self.format; d.rasterSampleCount = Self.samples }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        solid = try pipe("solidVertex", "paint"); skin = try pipe("skinVertex", "paint"); solidShadow = try pipe("solidShadow", nil); skinShadow = try pipe("skinShadow", nil)
        let ds = MTLDepthStencilDescriptor(); ds.depthCompareFunction = .less; ds.isDepthWriteEnabled = true; depth = device.makeDepthStencilState(descriptor: ds)!
        let sm = MTLSamplerDescriptor(); sm.compareFunction = .lessEqual; sm.minFilter = .linear; sm.magFilter = .linear; sampler = device.makeSamplerState(descriptor: sm)!
        let st = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: 2048, height: 2048, mipmapped: false); st.usage = [.renderTarget, .shaderRead]; st.storageMode = .private; shadow = device.makeTexture(descriptor: st)!
        func u32(_ d: Data, _ o: Int) -> Int { Int(d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) }) }
        func buffer(_ d: Data, from o: Int) -> MTLBuffer { d.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress! + o, length: d.count - o)! } }
        solidCount = u32(keys, 0); solids = buffer(keys, from: 4)
        vertexBytes = u32(mesh, 0) * 48; indexCount = u32(mesh, 4); hand = buffer(mesh, from: 8)
    }

    private static func perspective(_ fov: Double, _ aspect: Double, _ near: Double, _ far: Double) -> simd_double4x4 {
        let y = 1 / tan(fov * .pi / 360), k = far / (near - far)
        return simd_double4x4(SIMD4(y / aspect, 0, 0, 0), SIMD4(0, y, 0, 0), SIMD4(0, 0, k, -1), SIMD4(0, 0, k * near, 0))
    }
    private static func looking(_ eye: V3, _ at: V3, _ up: V3) -> simd_double4x4 {
        let z = simd_normalize(eye - at), x = simd_normalize(simd_cross(up, z)), y = simd_cross(z, x)
        return simd_double4x4(SIMD4(x.x, y.x, z.x, 0), SIMD4(x.y, y.y, z.y, 0), SIMD4(x.z, y.z, z.z, 0), SIMD4(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1))
    }
    private static func float(_ m: simd_double4x4) -> simd_float4x4 { simd_float4x4(SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1), SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)) }

    /// shown：画哪只手；center：画面中间的横坐标；span：至少要看到多宽（毫米）；fromRight：侧面看时从右边看。
    func draw(_ p: HandPerformer, _ shown: Set<Hand>, at t: Double, angle: HandAngle, fromRight: Bool, center: Double, span: Double, into pass: MTLRenderPassDescriptor, size: CGSize, then finish: (MTLCommandBuffer) -> Void) {
        let look = angle.look, aspect = max(size.width / max(size.height, 1), 0.2), dir = simd_normalize(V3(look.dir.x * (fromRight ? -1 : 1), look.dir.y, look.dir.z))
        // 又宽又矮的画面里，手的高度也要放得下
        let half = tan(look.fov * .pi / 360), distance = max(span / (2 * half * aspect), 235 / (2 * half)), at = V3(center, 0, 0) + look.at, eye = at + dir * distance
        let view = Self.perspective(look.fov, aspect, 60, 6000) * Self.looking(eye, at, angle == .top ? V3(0, 0, -1) : V3(0, 1, 0))
        let sun = simd_normalize(V3(-0.42, 1, 0.34)), mid = V3(center, 0, -70), w = max(distance * half * aspect * 1.35, 330) // 看得到的范围都要有阴影
        let ortho = simd_double4x4(SIMD4(1 / w, 0, 0, 0), SIMD4(0, 1 / 330, 0, 0), SIMD4(0, 0, -1 / 1700, 0), SIMD4(0, 0, 0, 1))
        var f = Frame(view: Self.float(view), light: Self.float(ortho * Self.looking(mid + sun * 900, mid, V3(0, 0, -1))), eye: SIMD4(SIMD3<Float>(eye), 1), sun: SIMD4(SIMD3<Float>(sun), 0))
        camera = f.view; self.eye = eye
        var keys = zip(p.keys(t), p.upcoming(t)).map { a, b in SIMD4<Float>(Float(abs(a)), Float(abs(b)), (a != 0 ? a : b) > 0 ? 1 : 0, 0) }
        func pack(_ h: HandPose) -> [BoneQ] { h.bones.map { b in BoneQ(r: SIMD4<Float>(b.q.vector), d: SIMD4<Float>((Q(real: 0, imag: b.t / 2) * b.q).vector)) } }
        let hands = [(Hand.left, p.left, Float(-1)), (.right, p.right, Float(1))].filter { shown.contains($0.0) }.map { (pack($0.1), $0.2) }
        guard let cb = queue.makeCommandBuffer() else { return }
        func encode(_ e: MTLRenderCommandEncoder, _ a: MTLRenderPipelineState, _ b: MTLRenderPipelineState) {
            e.setDepthStencilState(depth); e.setVertexBytes(&f, length: MemoryLayout<Frame>.stride, index: 1)
            e.setCullMode(.none); e.setRenderPipelineState(a); e.setVertexBuffer(solids, offset: 0, index: 0); e.setVertexBytes(&keys, length: keys.count * 16, index: 2); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: solidCount)
            e.setCullMode(.back); e.setRenderPipelineState(b); e.setVertexBuffer(hand, offset: 0, index: 0)
            for (bones, side) in hands {
                var s = side; e.setFrontFacing(side > 0 ? .counterClockwise : .clockwise)
                e.setVertexBytes(bones, length: bones.count * MemoryLayout<BoneQ>.stride, index: 2); e.setVertexBytes(&s, length: 4, index: 3)
                e.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: hand, indexBufferOffset: vertexBytes)
            }
        }
        let sp = MTLRenderPassDescriptor(); sp.depthAttachment.texture = shadow; sp.depthAttachment.loadAction = .clear; sp.depthAttachment.storeAction = .store; sp.depthAttachment.clearDepth = 1
        if let s = cb.makeRenderCommandEncoder(descriptor: sp) { encode(s, solidShadow, skinShadow); s.endEncoding() }
        if let e = cb.makeRenderCommandEncoder(descriptor: pass) {
            e.setFragmentBytes(&f, length: MemoryLayout<Frame>.stride, index: 1); e.setFragmentTexture(shadow, index: 0); e.setFragmentSamplerState(sampler, index: 0)
            encode(e, solid, skin); e.endEncoding()
        }
        finish(cb)
    }

    /// 上一次画的画面里，某个位置在哪（左下角为原点，0–1）。
    func project(_ p: V3) -> CGPoint? {
        let q = camera * SIMD4<Float>(Float(p.x), Float(p.y), Float(p.z), 1)
        return q.w > 0 ? CGPoint(x: Double(q.x / q.w) * 0.5 + 0.5, y: Double(q.y / q.w) * 0.5 + 0.5) : nil
    }
}
