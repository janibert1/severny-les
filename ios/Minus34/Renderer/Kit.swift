import Foundation
import Metal
import simd

typealias D3 = SIMD3<Double>
typealias D4 = SIMD4<Double>
typealias M4 = simd_double4x4
typealias DQ = simd_quatd

// MARK: matrices (three.js conventions, computed in double and rounded once when written to the GPU)
extension simd_double4x4 {
    static let identity = matrix_identity_double4x4
    init(_ a: [Double]) { self.init(columns: (D4(a[0], a[1], a[2], a[3]), D4(a[4], a[5], a[6], a[7]), D4(a[8], a[9], a[10], a[11]), D4(a[12], a[13], a[14], a[15]))) }
    static func compose(_ p: D3, _ q: DQ, _ s: D3) -> M4 {
        let r = simd_double3x3(q)
        return M4(columns: (D4(r.columns.0 * s.x, 0), D4(r.columns.1 * s.y, 0), D4(r.columns.2 * s.z, 0), D4(p, 1)))
    }
    static func perspective(fov: Double, aspect: Double, near: Double, far: Double) -> M4 {
        let top = near * tan(fov * .pi / 360), h = 2 * top, w = aspect * h
        return M4(columns: (D4(2 * near / w, 0, 0, 0), D4(0, 2 * near / h, 0, 0),
                            D4(0, 0, -(far + near) / (far - near), -1), D4(0, 0, -2 * far * near / (far - near), 0)))
    }
    static func ortho(_ l: Double, _ r: Double, _ t: Double, _ b: Double, _ n: Double, _ f: Double) -> M4 {
        M4(columns: (D4(2 / (r - l), 0, 0, 0), D4(0, 2 / (t - b), 0, 0), D4(0, 0, -2 / (f - n), 0),
                     D4(-(r + l) / (r - l), -(t + b) / (t - b), -(f + n) / (f - n), 1)))
    }
    var position: D3 { D3(columns.3.x, columns.3.y, columns.3.z) }
    func point(_ p: D3) -> D3 { let v = self * D4(p, 1); return D3(v.x, v.y, v.z) / v.w }
    /// rigid part only
    var rotation: simd_double3x3 {
        simd_double3x3(simd_normalize(D3(columns.0.x, columns.0.y, columns.0.z)), simd_normalize(D3(columns.1.x, columns.1.y, columns.1.z)), simd_normalize(D3(columns.2.x, columns.2.y, columns.2.z)))
    }
    var upper: simd_double3x3 { simd_double3x3(D3(columns.0.x, columns.0.y, columns.0.z), D3(columns.1.x, columns.1.y, columns.1.z), D3(columns.2.x, columns.2.y, columns.2.z)) }
    var maxScale: Double { sqrt(max(simd_length_squared(upper.columns.0), simd_length_squared(upper.columns.1), simd_length_squared(upper.columns.2))) }
    static func lookAt(eye: D3, target: D3, up: D3) -> simd_double3x3 {
        var z = eye - target
        if simd_length_squared(z) == 0 { z.z = 1 }
        z = simd_normalize(z)
        var x = simd_cross(up, z)
        if simd_length_squared(x) == 0 {
            if abs(up.z) == 1 { z.x += 1e-4 } else { z.z += 1e-4 }
            z = simd_normalize(z); x = simd_cross(up, z)
        }
        x = simd_normalize(x)
        return simd_double3x3(x, simd_cross(z, x), z)
    }
}
enum EulerOrder { case xyz, yxz }
extension simd_quatd {
    static let one = DQ(ix: 0, iy: 0, iz: 0, r: 1)
    init(axis: D3, _ a: Double) { let s = sin(a / 2); self.init(ix: axis.x * s, iy: axis.y * s, iz: axis.z * s, r: cos(a / 2)) }
    init(euler e: D3, _ order: EulerOrder = .xyz) {
        let c1 = cos(e.x / 2), c2 = cos(e.y / 2), c3 = cos(e.z / 2), s1 = sin(e.x / 2), s2 = sin(e.y / 2), s3 = sin(e.z / 2)
        switch order {
        case .xyz: self.init(ix: s1 * c2 * c3 + c1 * s2 * s3, iy: c1 * s2 * c3 - s1 * c2 * s3, iz: c1 * c2 * s3 + s1 * s2 * c3, r: c1 * c2 * c3 - s1 * s2 * s3)
        case .yxz: self.init(ix: s1 * c2 * c3 + c1 * s2 * s3, iy: c1 * s2 * c3 - s1 * c2 * s3, iz: c1 * c2 * s3 - s1 * s2 * c3, r: c1 * c2 * c3 + s1 * s2 * s3)
        }
    }
    /// three.js Quaternion.setFromUnitVectors
    init(unit a: D3, to b: D3) {
        var r = simd_dot(a, b) + 1
        var v: D3
        if r < 1e-8 { r = 0; v = abs(a.x) > abs(a.z) ? D3(-a.y, a.x, 0) : D3(0, -a.z, a.y) } else { v = simd_cross(a, b) }
        let l = sqrt(simd_length_squared(v) + r * r); v /= l
        self.init(ix: v.x, iy: v.y, iz: v.z, r: r / l)
    }
}

// MARK: uniforms
/// Shared by reference between materials, exactly like three's `{ value }` objects.
final class Uni {
    var f: [Float]
    var tex: Tex?
    var texs: [Tex?] = []
    init(_ f: [Float] = [0]) { self.f = f }
    convenience init(_ x: Double) { self.init([Float(x)]) }
    var x: Double { get { Double(f[0]) } set { f[0] = Float(newValue) } }
    func set(_ v: D3) { f[0] = Float(v.x); f[1] = Float(v.y); f[2] = Float(v.z) }
    func set(_ v: D4, at i: Int = 0) { let k = i * 4; f[k] = Float(v.x); f[k + 1] = Float(v.y); f[k + 2] = Float(v.z); f[k + 3] = Float(v.w) }
    func set(_ x: Double, _ y: Double) { f[0] = Float(x); f[1] = Float(y) }
    func set(_ m: M4, at i: Int = 0) { let m = simd_float4x4(m); var k = i * 16; for c in [m.columns.0, m.columns.1, m.columns.2, m.columns.3] { f[k] = c.x; f[k + 1] = c.y; f[k + 2] = c.z; f[k + 3] = c.w; k += 4 } }
    var d3: D3 { D3(Double(f[0]), Double(f[1]), Double(f[2])) }
    func d4(_ i: Int = 0) -> D4 { D4(Double(f[i * 4]), Double(f[i * 4 + 1]), Double(f[i * 4 + 2]), Double(f[i * 4 + 3])) }
}
extension simd_float4x4 { init(_ m: simd_double4x4) { self.init(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1), SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3))) } }

final class Tex {
    var mtl: MTLTexture
    let sampler: MTLSamplerState
    init(_ t: MTLTexture, _ s: MTLSamplerState) { mtl = t; sampler = s }
}

// MARK: geometry
struct Attr { var buffer: MTLBuffer; var offset: Int; var n: Int; var count: Int; var instanced = false; var short4 = false }
final class Geo {
    var attrs: [String: Attr] = [:] { didSet { layout = 0 } }
    var index: MTLBuffer?, indexOffset = 0, index32 = false
    var count = 0                       // indices (or vertices when unindexed)
    var start = 0                       // drawRange
    var groups: [(start: Int, count: Int, mat: Int)] = []
    var instances = 1
    var sphere = D4(0, 0, 0, 0)         // centre, radius
    var layout = 0
    var morph: Tex?, morphWidth = 0, morphHeight = 0
    init() {}
    /// same buffers, own draw range
    init(sharing g: Geo) { attrs = g.attrs; index = g.index; indexOffset = g.indexOffset; index32 = g.index32; count = g.count; start = g.start; groups = g.groups; instances = g.instances; sphere = g.sphere; morph = g.morph; morphWidth = g.morphWidth; morphHeight = g.morphHeight }
}

// MARK: programs
struct Field { let name: String, offset: Int, type: Int, comps: Int, count: Int, stride: Int }   // type 0 float 1 int 2 mat3 3 mat4
final class Program {
    let id: Int
    let attrs: [(name: String, n: Int, index: Int)]
    let vu: [Field], fu: [Field], vsize: Int, fsize: Int, vb: Int, fb: Int
    let vt: [(String, Int, Int)], ft: [(String, Int, Int)], vs: [(String, Int, Int)], fs: [(String, Int, Int)]
    let vsrc: String, fsrc: String
    var vfn: MTLFunction!, ffn: MTLFunction!
    let vertexBase: Int                 // first vertex buffer index free for attributes
    init(id: Int, _ e: [String: Any]) {
        self.id = id
        func fields(_ k: String) -> [Field] {
            (e[k] as! [[Any]]).map { f in
                let t = f[2] as! String, n = (f[3] as! NSNumber).intValue, st = (f[4] as! NSNumber).intValue
                let info: (Int, Int) = ["float": (0, 1), "int": (1, 1), "vec2": (0, 2), "vec3": (0, 3), "vec4": (0, 4), "ivec2": (1, 2), "mat3": (2, 9), "mat4": (3, 16)][t]!
                return Field(name: f[0] as! String, offset: (f[1] as! NSNumber).intValue, type: info.0, comps: info.1, count: n, stride: st)
            }
        }
        func tx(_ k: String) -> [(String, Int, Int)] { (e[k] as! [[Any]]).map { ($0[0] as! String, ($0[1] as! NSNumber).intValue, ($0[2] as! NSNumber).intValue) } }
        attrs = (e["a"] as! [[Any]]).map { a in let t = a[1] as! String; return (a[0] as! String, t == "float" ? 1 : Int(String(t.last!))!, (a[2] as! NSNumber).intValue) }
        vu = fields("vu"); fu = fields("fu")
        vsize = (e["vsize"] as! NSNumber).intValue; fsize = (e["fsize"] as! NSNumber).intValue
        vb = (e["vb"] as! NSNumber).intValue; fb = (e["fb"] as! NSNumber).intValue
        vt = tx("vt"); ft = tx("ft"); vs = tx("vs"); fs = tx("fs")
        vsrc = e["v"] as! String; fsrc = e["f"] as! String
        vertexBase = max(vb, 0) + 1
    }
}

// MARK: materials
final class GMat {
    let id: Int
    var prog: Int
    var uniforms: [String: Uni]
    var side = 0, transparent = false, blending = 1, be = 100, bs = 204, bd = 205, bsa: Int?, bda: Int?, premult = false
    var depthTest = true, depthWrite = true, colorWrite = true
    /// written once per pass, then only object uniforms change
    struct Block { var epoch = -1; var v: [UInt8] = []; var f: [UInt8] = []; var objV: [Field] = [], objF: [Field] = []; var vtex: [(Int, Tex?)] = [], ftex: [(Int, Tex?)] = []; var vsmp: [(Int, Tex?)] = [], fsmp: [(Int, Tex?)] = [] }
    var blocks: [Int: Block] = [:]
    var blendKey: Int {
        if !transparent && blending == 1 { return 0 }
        if blending == 1 { return premult ? 2 : 1 }
        return 3 | (be == 104 ? 4 : 0) | (bs - 200) << 4 | (bd - 200) << 8 | ((bsa ?? bs) - 200) << 12 | ((bda ?? bd) - 200) << 16
    }
    init(id: Int, prog: Int, uniforms: [String: Uni]) { self.id = id; self.prog = prog; self.uniforms = uniforms }
    func clone() -> GMat {
        let m = GMat(id: id, prog: prog, uniforms: uniforms)
        m.side = side; m.transparent = transparent; m.blending = blending; m.be = be; m.bs = bs; m.bd = bd; m.bsa = bsa; m.bda = bda; m.premult = premult
        m.depthTest = depthTest; m.depthWrite = depthWrite; m.colorWrite = colorWrite
        return m
    }
}

// MARK: scene graph
final class Node {
    let id: Int
    var name = ""
    weak var parent: Node?
    var children: [Node] = []
    var p = D3(0, 0, 0), q = DQ.one, s = D3(1, 1, 1)
    var fixed: M4?                      // matrixAutoUpdate = false
    var visible = true, order = 0, cast = false, recv = false, cull = true, layer = 0
    var geo: Geo?, mats: [GMat] = []
    var influences: [Float]?
    var world = M4.identity
    init(id: Int) { self.id = id }
    var local: M4 { fixed ?? .compose(p, q, s) }
    func update(_ parentWorld: M4) { world = parentWorld * local; for c in children { c.update(world) } }
    func updateChain() -> M4 { world = (parent?.updateChain() ?? .identity) * local; return world }
    func add(_ n: Node) { children.append(n); n.parent = self }
    func each(_ f: (Node) -> Void) { f(self); for c in children { c.each(f) } }
}

struct Camera {
    var projection = M4.identity
    var world = M4.identity { didSet { view = world.inverse } }
    private(set) var view = M4.identity
    var orthographic = false
    var viewProjection: M4 { projection * view }
}
struct Frustum {
    var planes: [D4]
    init(_ m: M4) {
        let t = m.transpose, r = [t.columns.3 - t.columns.0, t.columns.3 + t.columns.0, t.columns.3 + t.columns.1, t.columns.3 - t.columns.1, t.columns.3 - t.columns.2, t.columns.3 + t.columns.2]
        planes = r.map { $0 / simd_length(D3($0.x, $0.y, $0.z)) }
    }
    func contains(_ c: D3, _ r: Double) -> Bool { for p in planes where p.x * c.x + p.y * c.y + p.z * c.z + p.w < -r { return false }; return true }
}

// MARK: GPU
final class GPU {
    let device: MTLDevice, queue: MTLCommandQueue
    var programs: [Int: Program] = [:]
    let zero: MTLBuffer
    static let frames = 3, ringSize = 6 << 20
    private var rings: [MTLBuffer] = [], ringAt = 0, ringIndex = 0
    private var transient: [[MTLBuffer]]
    let gate = DispatchSemaphore(value: GPU.frames)
    private var psos: [Int: MTLRenderPipelineState] = [:], depthStates: [Int: MTLDepthStencilState] = [:], layouts: [[Int]: Int] = [:]
    private(set) var epoch = 0
    var draws = 0
    /// optional per-pass GPU timing for benchmarks
    var probe: PassProbe?
    init(_ d: MTLDevice) {
        device = d; queue = d.makeCommandQueue()!
        zero = d.makeBuffer(length: 256, options: .storageModeShared)!
        memset(zero.contents(), 0, 256)
        rings = (0..<GPU.frames).map { _ in d.makeBuffer(length: GPU.ringSize, options: .storageModeShared)! }
        transient = .init(repeating: [], count: GPU.frames)
    }
    func nextFrame() { ringIndex = (ringIndex + 1) % GPU.frames; ringAt = 0; draws = 0; transient[ringIndex].removeAll(keepingCapacity: true) }
    func touch() { epoch += 1 }
    func alloc(_ n: Int) -> (MTLBuffer, Int, UnsafeMutableRawPointer) {
        let at = (ringAt + 255) & ~255
        if at + n > GPU.ringSize {      // never expected; keeps the frame valid if it happens
            let b = device.makeBuffer(length: n, options: .storageModeShared)!
            transient[ringIndex].append(b); return (b, 0, b.contents())
        }
        ringAt = at + n
        return (rings[ringIndex], at, rings[ringIndex].contents() + at)
    }
    func buffer<T>(_ a: [T]) -> MTLBuffer { a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: max($0.count, 16), options: .storageModeShared)! } }
    func buffer(length n: Int) -> MTLBuffer { device.makeBuffer(length: max(n, 16), options: .storageModeShared)! }

    func compile(_ sources: [String: Any], progress: ((Double) -> Void)? = nil) throws {
        let list = sources.map { Program(id: Int($0.key)!, $0.value as! [String: Any]) }.sorted { $0.fsrc.count > $1.fsrc.count }
        let lock = NSLock(); var failure: Error?, done = 0
        DispatchQueue.concurrentPerform(iterations: list.count) { i in
            let p = list[i], o = MTLCompileOptions(); o.languageVersion = .version2_3
            do {
                let v = try device.makeLibrary(source: p.vsrc, options: o), f = try device.makeLibrary(source: p.fsrc, options: o)
                p.vfn = v.makeFunction(name: "vs_\(p.id)"); p.ffn = f.makeFunction(name: "fs_\(p.id)")
            } catch { lock.lock(); failure = error; lock.unlock() }
            lock.lock(); done += 1; let k = Double(done) / Double(list.count); lock.unlock()
            progress?(k)
        }
        if let failure { throw failure }
        for p in list { programs[p.id] = p }
    }

    func sampler(wrapS: Int, wrapT: Int, mag: Int, min: Int, aniso: Int = 1, compare: Bool = false) -> MTLSamplerState {
        let d = MTLSamplerDescriptor()
        func w(_ v: Int) -> MTLSamplerAddressMode { v == 1000 ? .repeat : v == 1002 ? .mirrorRepeat : .clampToEdge }
        d.sAddressMode = w(wrapS); d.tAddressMode = w(wrapT)
        d.magFilter = mag == 1003 ? .nearest : .linear
        d.minFilter = min == 1003 || min == 1004 || min == 1005 ? .nearest : .linear
        d.mipFilter = min == 1003 || min == 1006 ? .notMipmapped : min == 1008 || min == 1005 ? .linear : .nearest
        d.maxAnisotropy = Swift.max(1, aniso)
        if compare { d.compareFunction = .lessEqual }
        return device.makeSamplerState(descriptor: d)!
    }
    func target(_ w: Int, _ h: Int, _ f: MTLPixelFormat, mips: Bool = false, nearest: Bool = false, compare: Bool = false, readable: Bool = false) -> Tex {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: mips)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = readable ? .shared : .private
        let k = nearest ? 1003 : 1006
        return Tex(device.makeTexture(descriptor: d)!, sampler(wrapS: 1001, wrapT: 1001, mag: k, min: mips ? 1008 : k, compare: compare))
    }

    private static let blendFactors: [MTLBlendFactor] = [.zero, .one, .sourceColor, .oneMinusSourceColor, .sourceAlpha, .oneMinusSourceAlpha, .destinationAlpha, .oneMinusDestinationAlpha, .destinationColor, .oneMinusDestinationColor]
    private func layoutID(_ g: Geo) -> Int {
        if g.layout != 0 { return g.layout }
        let key = g.attrs.keys.sorted().flatMap { k -> [Int] in let a = g.attrs[k]!; return [k.hashValue, a.n | (a.instanced ? 16 : 0) | (a.short4 ? 32 : 0)] }
        let v = layouts[key] ?? layouts.count + 1
        layouts[key] = v; g.layout = v
        return v
    }
    /// Cleared and discarded inside one encoder. Never use for a shadow map or the sampled world depth.
    func transientR32(_ w: Int, _ h: Int) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: w, height: h, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = device.supportsFamily(.apple2) ? .memoryless : .private
        return device.makeTexture(descriptor: d)!
    }
    func transientDepth(_ w: Int, _ h: Int) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = device.supportsFamily(.apple2) ? .memoryless : .private
        return device.makeTexture(descriptor: d)!
    }
    func multisample(_ w: Int, _ h: Int, _ f: MTLPixelFormat, _ n: Int) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
        d.textureType = .type2DMultisample; d.sampleCount = n; d.usage = .renderTarget; d.storageMode = device.supportsFamily(.apple2) ? .memoryless : .private
        return device.makeTexture(descriptor: d)!
    }
    func pipeline(_ p: Program, _ g: Geo, blend: Int, colorWrite: Bool, color: MTLPixelFormat, depth: MTLPixelFormat, depthOnly: Bool, samples: Int = 1, color1: MTLPixelFormat = .invalid, writeColor1: Bool = false) -> MTLRenderPipelineState {
        var h = Hasher(); h.combine(p.id); h.combine(layoutID(g)); h.combine(blend); h.combine(colorWrite); h.combine(color.rawValue); h.combine(depth.rawValue); h.combine(depthOnly); h.combine(samples); h.combine(color1.rawValue); h.combine(writeColor1)
        let key = h.finalize()
        if let s = psos[key] { return s }
        let d = MTLRenderPipelineDescriptor(), v = MTLVertexDescriptor()
        for (i, a) in p.attrs.enumerated() {
            let b = p.vertexBase + i
            v.attributes[a.index].bufferIndex = b
            if let s = g.attrs[a.name] {
                v.attributes[a.index].format = s.short4 ? .short4Normalized : [.float, .float2, .float3, .float4][s.n - 1]
                v.layouts[b].stride = s.short4 ? 8 : (a.name.hasPrefix("instanceMatrix") ? 64 : s.n * 4)
                v.layouts[b].stepFunction = s.instanced ? .perInstance : .perVertex
            } else {
                v.attributes[a.index].format = [.float, .float2, .float3, .float4][a.n - 1]
                v.layouts[b].stride = 16; v.layouts[b].stepFunction = .constant; v.layouts[b].stepRate = 0
            }
        }
        d.vertexFunction = p.vfn; d.vertexDescriptor = p.attrs.isEmpty ? nil : v
        d.fragmentFunction = depthOnly ? nil : p.ffn
        d.depthAttachmentPixelFormat = depth; d.rasterSampleCount = samples
        if color != .invalid {
            let c = d.colorAttachments[0]!
            c.pixelFormat = color
            if !colorWrite { c.writeMask = [] }
            if blend != 0 {
                c.isBlendingEnabled = true
                if blend == 1 || blend == 2 {
                    c.sourceRGBBlendFactor = blend == 1 ? .sourceAlpha : .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                } else {
                    let op: MTLBlendOperation = blend & 4 != 0 ? .max : .add
                    c.rgbBlendOperation = op; c.alphaBlendOperation = op
                    c.sourceRGBBlendFactor = GPU.blendFactors[blend >> 4 & 15]; c.destinationRGBBlendFactor = GPU.blendFactors[blend >> 8 & 15]
                    c.sourceAlphaBlendFactor = GPU.blendFactors[blend >> 12 & 15]; c.destinationAlphaBlendFactor = GPU.blendFactors[blend >> 16 & 15]
                }
            }
        }
        if color1 != .invalid {
            let c1 = d.colorAttachments[1]!
            c1.pixelFormat = color1
            if !writeColor1 { c1.writeMask = [] }
        }
        let s = try! device.makeRenderPipelineState(descriptor: d)
        psos[key] = s
        return s
    }
    func depthState(test: Bool, write: Bool) -> MTLDepthStencilState {
        let k = (test ? 1 : 0) | (write ? 2 : 0)
        if let s = depthStates[k] { return s }
        let d = MTLDepthStencilDescriptor(); d.depthCompareFunction = test ? .lessEqual : .always; d.isDepthWriteEnabled = test && write
        let s = device.makeDepthStencilState(descriptor: d)!; depthStates[k] = s
        return s
    }
}

final class PassProbe {
    let buffer: MTLCounterSampleBuffer; private(set) var labels: [String] = []
    init?(_ device: MTLDevice) {
        guard device.supportsCounterSampling(.atStageBoundary), let set = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) else { return nil }
        let d = MTLCounterSampleBufferDescriptor(); d.counterSet = set; d.sampleCount = 256; d.storageMode = .shared
        guard let b = try? device.makeCounterSampleBuffer(descriptor: d) else { return nil }
        buffer = b
    }
    func attach(_ d: MTLRenderPassDescriptor, _ label: String) {
        guard labels.count < 64 else { return }
        let a = d.sampleBufferAttachments[0]!, k = labels.count * 4
        a.sampleBuffer = buffer; a.startOfVertexSampleIndex = k; a.endOfVertexSampleIndex = k + 1; a.startOfFragmentSampleIndex = k + 2; a.endOfFragmentSampleIndex = k + 3
        labels.append(label)
    }
    /// label, vertex ms, fragment ms
    func read() -> [(String, Double, Double)] {
        defer { labels.removeAll() }
        guard !labels.isEmpty, let d = try? buffer.resolveCounterRange(0..<labels.count * 4) else { return [] }
        return d.withUnsafeBytes { r in let t = r.bindMemory(to: MTLCounterResultTimestamp.self); return labels.enumerated().map { i, l in (l, Double(t[i * 4 + 1].timestamp &- t[i * 4].timestamp) / 1e6, Double(t[i * 4 + 3].timestamp &- t[i * 4 + 2].timestamp) / 1e6) } }
    }
}

/// One render pass: camera, target formats and current encoder state.
final class Pass {
    let gpu: GPU, enc: MTLRenderCommandEncoder, camera: Camera, color: MTLPixelFormat, depth: MTLPixelFormat, color1: MTLPixelFormat
    var lights: [String: Uni] = [:]
    /// use the "+100" variants of programs where they exist (three cabin lamps on the sprint)
    var variant = false
    private let samples: Int
    private var pso: ObjectIdentifier?, ds = -1, cullKey = -1
    private let eye: D3, V: simd_float4x4, P: simd_float4x4
    static let objectNames: Set<String> = ["modelMatrix", "modelViewMatrix", "normalMatrix", "projectionMatrix", "viewMatrix", "cameraPosition", "isOrthographic", "receiveShadow", "morphTargetInfluences", "morphTargetBaseInfluence", "morphTargetsTextureSize", "partView"]
    init(_ gpu: GPU, _ cb: MTLCommandBuffer, camera: Camera, color: MTLTexture?, depth: MTLTexture?, clear: MTLClearColor? = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0), clearDepth: Bool = true, storeDepth: Bool = false, label: String, msaa: MTLTexture? = nil, color1: MTLTexture? = nil) {
        self.gpu = gpu; self.camera = camera
        let d = MTLRenderPassDescriptor()
        if let color { let a = d.colorAttachments[0]!; a.texture = color; a.loadAction = clear == nil ? .load : .clear; if let clear { a.clearColor = clear }; a.storeAction = .store }
        if let color1 { let a1 = d.colorAttachments[1]!; a1.texture = color1; a1.loadAction = .clear; a1.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0); a1.storeAction = .dontCare }
        if let msaa { let a = d.colorAttachments[0]!; a.resolveTexture = a.texture; a.texture = msaa; a.storeAction = .multisampleResolve }
        samples = msaa?.sampleCount ?? 1
        if let depth { let a = d.depthAttachment!; a.texture = depth; a.loadAction = clearDepth ? .clear : .load; a.clearDepth = 1; a.storeAction = storeDepth ? .store : .dontCare }
        gpu.probe?.attach(d, label)
        enc = cb.makeRenderCommandEncoder(descriptor: d)!; enc.label = label
        self.color = color?.pixelFormat ?? .invalid; self.depth = depth?.pixelFormat ?? .invalid; self.color1 = color1?.pixelFormat ?? .invalid
        eye = camera.world.position; V = simd_float4x4(camera.view); P = simd_float4x4(camera.projection)
        gpu.touch()
    }
    func viewport(_ x: Int, _ y: Int, _ w: Int, _ h: Int) {
        enc.setViewport(MTLViewport(originX: Double(x), originY: Double(y), width: Double(w), height: Double(h), znear: 0, zfar: 1))
        enc.setScissorRect(MTLScissorRect(x: x, y: y, width: w, height: h))
    }
    private static func put(_ f: Field, _ v: [Float], _ to: UnsafeMutableRawPointer) {
        let n = min(f.count, max(1, v.count / f.comps))
        v.withUnsafeBufferPointer { s in
            for i in 0..<n {
                let d = to + f.offset + i * f.stride, k = i * f.comps
                switch f.type {
                case 1: for c in 0..<f.comps where k + c < s.count { d.storeBytes(of: Int32(s[k + c]), toByteOffset: c * 4, as: Int32.self) }
                case 2: for c in 0..<3 { memcpy(d + c * 16, s.baseAddress! + k + c * 3, 12) }
                default: if k + f.comps <= s.count { memcpy(d, s.baseAddress! + k, f.comps * 4) }
                }
            }
        }
    }
    private func block(_ m: GMat, _ p: Program) -> GMat.Block {
        if let b = m.blocks[p.id], b.epoch == gpu.epoch { return b }
        var b = m.blocks[p.id] ?? {
            var b = GMat.Block()
            b.v = .init(repeating: 0, count: max(p.vsize, 16)); b.f = .init(repeating: 0, count: max(p.fsize, 16))
            b.objV = p.vu.filter { Pass.objectNames.contains($0.name) }; b.objF = p.fu.filter { Pass.objectNames.contains($0.name) }
            return b
        }()
        func find(_ n: String) -> Uni? { lights[n] ?? m.uniforms[n] }
        b.v.withUnsafeMutableBytes { d in for f in p.vu where !Pass.objectNames.contains(f.name) { if let u = find(f.name) { Pass.put(f, u.f, d.baseAddress!) } } }
        b.f.withUnsafeMutableBytes { d in for f in p.fu where !Pass.objectNames.contains(f.name) { if let u = find(f.name) { Pass.put(f, u.f, d.baseAddress!) } } }
        func list(_ l: [(String, Int, Int)]) -> [(Int, Tex?)] {
            l.flatMap { n, at, c -> [(Int, Tex?)] in let u = find(n); return (0..<c).map { (at + $0, c > 1 ? (u.flatMap { $0.texs.indices.contains($0.texs.startIndex) ? $0.texs : nil }?[$0]) : u?.tex) } }
        }
        b.vtex = list(p.vt); b.ftex = list(p.ft); b.vsmp = list(p.vs); b.fsmp = list(p.fs)
        b.epoch = gpu.epoch
        m.blocks[p.id] = b
        return b
    }
    /// Matrices followed by float3 colours in the current frame's ring.
    struct InstanceSlice {
        let buffer: MTLBuffer, offset: Int, count: Int
    }
    /// parts: extra matrix array of the batched cabin shadow program
    func draw(_ m: GMat, _ g: Geo, model: M4, prog: Int? = nil, instances: Int? = nil, first: Int? = nil, count: Int? = nil, receive: Bool = false,
              influences: [Float]? = nil, parts: [simd_float4x4]? = nil, side: Int? = nil, depthOnly: Bool = false, slice: InstanceSlice? = nil, writeColor1: Bool = false) {
        let n = count ?? g.count, inst = slice?.count ?? instances ?? g.instances
        guard n > 0, inst > 0, let p = (variant ? gpu.programs[(prog ?? m.prog) + 100] : nil) ?? gpu.programs[prog ?? m.prog] else { return }
        let b = block(m, p)
        let s = gpu.pipeline(p, g, blend: depthOnly ? 0 : m.blendKey, colorWrite: m.colorWrite, color: color, depth: depth, depthOnly: depthOnly, samples: samples, color1: color1, writeColor1: writeColor1)
        if pso != ObjectIdentifier(s) { enc.setRenderPipelineState(s); pso = ObjectIdentifier(s) }
        let dk = (m.depthTest ? 1 : 0) | (m.depthWrite ? 2 : 0)
        if dk != ds { ds = dk; if depth != .invalid { enc.setDepthStencilState(gpu.depthState(test: m.depthTest, write: m.depthWrite)) } }
        // clip space is flipped vertically so that texture row 0 is GL's bottom row; that also turns the winding around
        let sd = side ?? m.side, mirrored = simd_determinant(model.upper) < 0
        let ck = sd == 2 ? (mirrored ? 1 : 0) : ((sd == 1) != mirrored ? 3 : 2)
        if ck != cullKey { cullKey = ck; enc.setCullMode(sd == 2 ? .none : .back); enc.setFrontFacing(ck & 1 == 1 ? .counterClockwise : .clockwise) }
        func object(_ fields: [Field], _ d: UnsafeMutableRawPointer) {
            for f in fields {
                let to = d + f.offset
                switch f.name {
                case "modelMatrix": to.storeBytes(of: simd_float4x4(model), as: simd_float4x4.self)
                case "modelViewMatrix": to.storeBytes(of: simd_float4x4(camera.view * model), as: simd_float4x4.self)
                case "projectionMatrix": to.storeBytes(of: P, as: simd_float4x4.self)
                case "viewMatrix": to.storeBytes(of: V, as: simd_float4x4.self)
                case "normalMatrix":
                    let k = (camera.view * model).upper.inverse.transpose
                    for c in 0..<3 { to.storeBytes(of: SIMD4<Float>(SIMD4<Double>(k[c], 0)), toByteOffset: c * 16, as: SIMD4<Float>.self) }
                case "cameraPosition": let e = SIMD3<Float>(eye); to.storeBytes(of: e.x, as: Float.self); to.storeBytes(of: e.y, toByteOffset: 4, as: Float.self); to.storeBytes(of: e.z, toByteOffset: 8, as: Float.self)
                case "isOrthographic": to.storeBytes(of: camera.orthographic ? 1 : 0, as: Int32.self)
                case "receiveShadow": to.storeBytes(of: receive ? 1 : 0, as: Int32.self)
                case "morphTargetInfluences": if let v = influences { for i in 0..<min(f.count, v.count) { to.storeBytes(of: v[i], toByteOffset: i * f.stride, as: Float.self) } }
                case "morphTargetBaseInfluence": to.storeBytes(of: 1 - (influences ?? []).reduce(0, +), as: Float.self)   // absolute targets
                case "morphTargetsTextureSize": to.storeBytes(of: SIMD2<Int32>(Int32(g.morphWidth), Int32(g.morphHeight)), as: SIMD2<Int32>.self)
                case "partView": if let v = parts { v.withUnsafeBytes { memcpy(to, $0.baseAddress!, min($0.count, f.count * 64)) } }
                default: break
                }
            }
        }
        if p.vb >= 0 {
            let (buf, at, ptr) = gpu.alloc(p.vsize)
            b.v.withUnsafeBytes { memcpy(ptr, $0.baseAddress!, p.vsize) }; object(b.objV, ptr)
            enc.setVertexBuffer(buf, offset: at, index: p.vb)
        }
        if p.fb >= 0 && !depthOnly {
            let (buf, at, ptr) = gpu.alloc(p.fsize)
            b.f.withUnsafeBytes { memcpy(ptr, $0.baseAddress!, p.fsize) }; object(b.objF, ptr)
            enc.setFragmentBuffer(buf, offset: at, index: p.fb)
        }
        for (i, t) in b.vtex { enc.setVertexTexture((t ?? g.morph)?.mtl, index: i) }
        for (i, t) in b.vsmp { enc.setVertexSamplerState((t ?? g.morph)?.sampler, index: i) }
        if !depthOnly {
            for (i, t) in b.ftex { enc.setFragmentTexture(t?.mtl, index: i) }
            for (i, t) in b.fsmp { enc.setFragmentSamplerState(t?.sampler, index: i) }
        }
        for (i, a) in p.attrs.enumerated() {
            if let v = g.attrs[a.name] {
                if let slice, v.instanced {
                    let offset = a.name == "instanceColor" ? 64 * slice.count : v.offset
                    enc.setVertexBuffer(slice.buffer, offset: slice.offset + offset, index: p.vertexBase + i)
                } else { enc.setVertexBuffer(v.buffer, offset: v.offset, index: p.vertexBase + i) }
            }
            else { enc.setVertexBuffer(gpu.zero, offset: 0, index: p.vertexBase + i) }
        }
        let from = first ?? g.start
        if let ib = g.index {
            enc.drawIndexedPrimitives(type: .triangle, indexCount: n, indexType: g.index32 ? .uint32 : .uint16, indexBuffer: ib, indexBufferOffset: g.indexOffset + from * (g.index32 ? 4 : 2), instanceCount: inst)
        } else { enc.drawPrimitives(type: .triangle, vertexStart: from, vertexCount: n, instanceCount: inst) }
        gpu.draws += 1
    }
    /// Draw a node tree the way WebGLRenderer does: cull, opaque front to back, then transparent back to front.
    func draw(scene roots: [Node], layerMask: Int = 1, skip: ((Node) -> Bool)? = nil) {
        let vp = camera.viewProjection, fr = Frustum(vp)
        var opaque: [(Int, Double, Int, Node, GMat, Int)] = [], clear = opaque
        func visit(_ n: Node) {
            guard n.visible else { return }
            if let g = n.geo, layerMask >> n.layer & 1 == 1, !(skip?(n) ?? false) {
                let c = n.world * D4(g.sphere.x, g.sphere.y, g.sphere.z, 1)
                if !n.cull || fr.contains(D3(c.x, c.y, c.z), g.sphere.w * n.world.maxScale) {
                    let z = vp.point(n.world.position).z
                    if n.mats.count == 1 { let m = n.mats[0]; if m.transparent { clear.append((n.order, -z, n.id, n, m, -1)) } else { opaque.append((n.order, z, n.id, n, m, -1)) } }
                    else { for (i, gr) in g.groups.enumerated() where gr.mat < n.mats.count { let m = n.mats[gr.mat]; if m.transparent { clear.append((n.order, -z, n.id, n, m, i)) } else { opaque.append((n.order, z, n.id, n, m, i)) } } }
                }
            }
            for c in n.children { visit(c) }
        }
        for r in roots { visit(r) }
        for var list in [opaque, clear] {
            list.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2 }
            for (_, _, _, n, m, i) in list {
                let g = n.geo!
                draw(m, g, model: n.world, first: i < 0 ? nil : g.groups[i].start, count: i < 0 ? nil : g.groups[i].count, receive: n.recv, influences: n.influences)
            }
        }
    }
    func resetState() { pso = nil; ds = -1; cullKey = -1 }
    func end() { enc.endEncoding() }
}

/// Forsyth post-transform vertex cache optimization (32-entry LRU) for triangle index buffers.
func optimizeIndexBuffer(_ indices: [UInt32], vertexCount: Int) -> [UInt32] {
    let triCount = indices.count / 3
    if triCount < 16 || vertexCount == 0 { return indices }
    let cacheSize = 32
    var vValence = [Int32](repeating: 0, count: vertexCount)
    for idx in indices { vValence[Int(idx)] += 1 }
    var vOffset = [Int32](repeating: 0, count: vertexCount + 1)
    for i in 0..<vertexCount { vOffset[i + 1] = vOffset[i] + vValence[i] }
    var vTris = [Int32](repeating: 0, count: indices.count)
    var vCursor = vOffset
    for t in 0..<triCount {
        for c in 0..<3 {
            let v = Int(indices[t * 3 + c])
            vTris[Int(vCursor[v])] = Int32(t)
            vCursor[v] += 1
        }
    }
    var cacheScore = [Float](repeating: 0, count: cacheSize + 1)
    for i in 0..<cacheSize {
        if i < 3 { cacheScore[i] = 0.75 }
        else { let s = 1.0 - Float(i - 3) / Float(cacheSize - 3); cacheScore[i] = powf(s, 1.5) }
    }
    var valScore = [Float](repeating: 0, count: 64)
    for i in 1..<64 { valScore[i] = 2.0 * powf(Float(i), -0.5) }
    @inline(__always) func vScore(_ pos: Int, _ rem: Int32) -> Float {
        if rem <= 0 { return -1 }
        let cs: Float = pos >= 0 ? cacheScore[pos] : 0
        let vs: Float = rem < 64 ? valScore[Int(rem)] : 2.0 * powf(Float(rem), -0.5)
        return cs + vs
    }
    var vScoreArr = [Float](repeating: 0, count: vertexCount)
    for v in 0..<vertexCount { vScoreArr[v] = vScore(-1, vValence[v]) }
    var triScore = [Float](repeating: 0, count: triCount)
    var triAdded = [Bool](repeating: false, count: triCount)
    for t in 0..<triCount {
        triScore[t] = vScoreArr[Int(indices[t * 3])] + vScoreArr[Int(indices[t * 3 + 1])] + vScoreArr[Int(indices[t * 3 + 2])]
    }
    var out = [UInt32](); out.reserveCapacity(indices.count)
    var cache = [Int32](repeating: -1, count: cacheSize + 3)
    var cacheLen = 0, scanPtr = 0, bestTri = 0
    var bestScore: Float = -1
    for t in 0..<triCount { if triScore[t] > bestScore { bestScore = triScore[t]; bestTri = t } }

    for _ in 0..<triCount {
        if bestTri < 0 {
            while scanPtr < triCount && triAdded[scanPtr] { scanPtr += 1 }
            if scanPtr >= triCount { break }
            bestTri = scanPtr
        }
        let t = bestTri
        triAdded[t] = true
        let v0 = indices[t * 3], v1 = indices[t * 3 + 1], v2 = indices[t * 3 + 2]
        out.append(v0); out.append(v1); out.append(v2)
        for nv in [Int32(v0), Int32(v1), Int32(v2)] {
            vValence[Int(nv)] -= 1
            if let old = cache[0..<cacheLen].firstIndex(of: nv) {
                for j in stride(from: old, to: 0, by: -1) { cache[j] = cache[j - 1] }
                cache[0] = nv
            } else {
                let lim = min(cacheLen, cacheSize + 2)
                for j in stride(from: lim, to: 0, by: -1) { cache[j] = cache[j - 1] }
                cache[0] = nv
                if cacheLen < cacheSize + 3 { cacheLen += 1 }
            }
        }
        for i in 0..<cacheLen {
            let v = Int(cache[i])
            let ns = vScore(i < cacheSize ? i : -1, vValence[v])
            let ds = ns - vScoreArr[v]
            vScoreArr[v] = ns
            if ds != 0 {
                let lo = Int(vOffset[v]), hi = Int(vOffset[v + 1])
                for k in lo..<hi {
                    let tr = Int(vTris[k])
                    if !triAdded[tr] { triScore[tr] += ds }
                }
            }
        }
        if cacheLen > cacheSize { cacheLen = cacheSize }
        bestTri = -1; bestScore = -1
        for i in 0..<cacheLen {
            let v = Int(cache[i])
            let lo = Int(vOffset[v]), hi = Int(vOffset[v + 1])
            for k in lo..<hi {
                let tr = Int(vTris[k])
                if !triAdded[tr] && triScore[tr] > bestScore { bestScore = triScore[tr]; bestTri = tr }
            }
        }
    }
    return out
}
