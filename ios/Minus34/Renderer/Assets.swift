import Foundation
import Metal
import simd

/// Small accessor for the baked scene description.
struct JS {
    let v: Any?
    init(_ v: Any?) { self.v = v is NSNull ? nil : v }
    subscript(_ k: String) -> JS { JS((v as? [String: Any])?[k]) }
    subscript(_ i: Int) -> JS { let a = v as? [Any]; return JS(a.flatMap { $0.indices.contains(i) ? $0[i] : nil }) }
    var arr: [JS] { (v as? [Any])?.map { JS($0) } ?? [] }
    var keys: [String] { (v as? [String: Any]).map { Array($0.keys) } ?? [] }
    var d: Double { (v as? NSNumber)?.doubleValue ?? 0 }
    var i: Int { (v as? NSNumber)?.intValue ?? 0 }
    var b: Bool { (v as? NSNumber)?.boolValue ?? false }
    var str: String { v as? String ?? "" }
    var ds: [Double] { (v as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? [] }
    var has: Bool { v != nil }
    var d3: D3 { let a = ds; return D3(a[0], a[1], a[2]) }
    var d4: D4 { let a = ds; return D4(a[0], a[1], a[2], a[3]) }
    var quat: DQ { let a = ds; return DQ(ix: a[0], iy: a[1], iz: a[2], r: a[3]) }
}

/// Everything static: geometry, textures, materials and node graph of the original scene.
final class Assets {
    let gpu: GPU, doc: JS, bin: MTLBuffer
    private(set) var tex: [Int: Tex] = [:], geo: [Int: Geo] = [:], mat: [Int: GMat] = [:], node: [Int: Node] = [:]
    private(set) var unis: [Int: Uni] = [:]
    /// shared uniforms by name: world lighting and screen passes
    private(set) var L: [String: Uni] = [:], U: [String: Uni] = [:]
    let textureInfo: [Int: JS]
    private(set) var sprintNoise: [UInt8] = []

    init(gpu: GPU, folder: URL, progress: ((Double) -> Void)? = nil) throws {
        self.gpu = gpu
        func file(_ n: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(n), options: .mappedIfSafe) }
        doc = JS(try JSONSerialization.jsonObject(with: file("world.json")))
        let b = try file("world.bin"), t = try file("textures.bin")
        bin = b.withUnsafeBytes { gpu.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! }
        textureInfo = Dictionary(uniqueKeysWithValues: doc["texs"].arr.map { ($0["id"].i, $0) })
        let shaders = try JSONSerialization.jsonObject(with: file("shaders.json")) as! [String: Any]
        try gpu.compile(shaders) { progress?($0 * 0.8) }
        loadTextures(t)
        let nz = doc["sprint"]["noise"].arr.map { $0.i }
        sprintNoise = Array(t[(t.startIndex + nz[2])..<(t.startIndex + nz[2] + nz[0] * nz[1] * 4)])
        progress?(0.9)
        for k in doc["geos"].keys { geo[Int(k)!] = makeGeo(doc["geos"][k]) }
        for (n, u) in [("L", "Lref"), ("u", "Uref")] {
            for k in doc[u].keys { let x = uni(doc[u][k].i, doc[n][k]); if n == "L" { L[k] = x } else { U[k] = x } }
        }
        for m in doc["mats"].arr { let g = makeMat(m); mat[g.id] = g }
        for n in doc["nodes"].arr { let x = makeNode(n); node[x.id] = x }
        for n in doc["nodes"].arr { if let p = node[n["up"].i], let c = node[n["id"].i] { p.add(c) } }
        progress?(1)
    }
    func n(_ j: JS) -> Node { node[j["node"].i]! }

    private static func flat(_ j: JS) -> [Float]? {
        if let x = j.v as? NSNumber { return [x.floatValue] }
        if let a = j.v as? [Any] { return a.map { ($0 as? NSNumber)?.floatValue ?? 0 } }
        if j["arr"].has { var o: [Float] = []; for x in j["arr"].arr { guard let f = flat(x) else { return nil }; o += f }; return o }
        return nil
    }
    private func value(_ j: JS) -> Uni {
        let u = Uni(Self.flat(j) ?? [0])
        if j["tex"].has { u.tex = tex[j["tex"].i] }
        return u
    }
    private func uni(_ id: Int, _ j: JS) -> Uni {
        if let u = unis[id] { return u }
        let u = value(j); unis[id] = u
        return u
    }
    private func makeMat(_ j: JS) -> GMat {
        var u: [String: Uni] = [:]
        for k in j["u"].keys {
            let v = j["u"][k]
            u[k] = uni(j["ref"][k].i, v)
            for (i, x) in v["arr"].arr.enumerated() where x["obj"].has { for f in x["obj"].keys { u["\(k)[\(i)].\(f)"] = value(x["obj"][f]) } }
        }
        let m = GMat(id: j["id"].i, prog: j["prog"].has ? j["prog"].i : -1, uniforms: u)
        m.side = j["side"].i; m.transparent = j["transparent"].b; m.blending = j["blending"].i
        m.be = j["be"].i; m.bs = j["bs"].i; m.bd = j["bd"].i
        if j["bsa"].has { m.bsa = j["bsa"].i }; if j["bda"].has { m.bda = j["bda"].i }
        m.premult = j["pm"].b; m.depthTest = j["depthTest"].b; m.depthWrite = j["depthWrite"].b; m.colorWrite = j["colorWrite"].b
        return m
    }
    func attr(_ j: JS) -> Attr { Attr(buffer: bin, offset: j[2].i, n: j[0].i, count: j[1].i, instanced: j[3].i == 1) }
    private func makeGeo(_ j: JS) -> Geo {
        let g = Geo()
        for k in j["a"].keys { g.attrs[k] = attr(j["a"][k]) }
        if j["i"].has { g.index = bin; g.index32 = j["i"][0].i == 1; g.count = j["i"][1].i; g.indexOffset = j["i"][2].i }
        else { g.count = g.attrs["position"]?.count ?? 0 }
        if j["n"].i >= 0 { g.instances = j["n"].i }
        g.start = j["r"][0].i
        if j["r"][1].i >= 0 { g.count = min(g.count, j["r"][1].i) }
        g.groups = j["gr"].arr.map { ($0[0].i, min($0[1].i, g.count - $0[0].i), $0[2].i) }
        if j["s"].has { g.sphere = j["s"].d4 }
        if j["morph"].has { packMorph(g, j["morph"]) }
        return g
    }
    /// WebGLMorphtargets layout: per target, per vertex: position texel then normal texel.
    private func packMorph(_ g: Geo, _ j: JS) {
        let p = j["p"].arr.map(attr), n = j["nrm"].arr.map(attr), stride = n.isEmpty ? 1 : 2, verts = g.attrs["position"]!.count
        var w = verts * stride, h = 1
        let maxW = 4096
        if w > maxW { h = Int((Double(w) / Double(maxW)).rounded(.up)); w = maxW }
        let d = MTLTextureDescriptor(); d.textureType = .type2DArray; d.pixelFormat = .rgba32Float; d.width = w; d.height = h; d.arrayLength = p.count; d.usage = .shaderRead; d.storageMode = .shared
        let t = gpu.device.makeTexture(descriptor: d)!
        for i in p.indices {
            var a = [Float](repeating: 0, count: w * h * 4)
            for (k, s) in [p[i]] .enumerated() + (n.isEmpty ? [] : [(1, n[i])]) {
                let q = (s.buffer.contents() + s.offset).assumingMemoryBound(to: Float.self)
                for v in 0..<verts { for c in 0..<3 { a[(v * stride + k) * 4 + c] = q[v * s.n + c] } }
            }
            t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, slice: i, withBytes: a, bytesPerRow: w * 16, bytesPerImage: w * h * 16)
        }
        g.morph = Tex(t, gpu.sampler(wrapS: 1001, wrapT: 1001, mag: 1003, min: 1003)); g.morphWidth = w; g.morphHeight = h
    }
    private func makeNode(_ j: JS) -> Node {
        let n = Node(id: j["id"].i)
        n.name = j["name"].str; n.visible = j["v"].b; n.order = j["o"].i; n.cast = j["cast"].b; n.recv = j["recv"].b; n.cull = j["cull"].b
        n.layer = Int(UInt32(truncatingIfNeeded: j["L"].i)).trailingZeroBitCount
        if j["m"].has { n.fixed = M4(j["m"].ds) }
        n.p = j["p"].d3; n.q = j["q"].quat; n.s = j["s"].d3
        if j["g"].has { n.geo = geo[j["g"].i]; n.mats = j["mat"].arr.map { mat[$0.i]! } }
        if j["morph"].has { n.influences = .init(repeating: 0, count: j["morph"].i) }
        if j["im"].has, let base = n.geo {   // small static instanced meshes of the cabin
            let g = Geo(sharing: base), a = attr(j["im"])
            g.instances = j["count"].i
            for c in 0..<4 { g.attrs["instanceMatrix_\(c)"] = Attr(buffer: a.buffer, offset: a.offset + c * 16, n: 4, count: a.count, instanced: true) }
            if j["ic"].has { var c = attr(j["ic"]); c.instanced = true; g.attrs["instanceColor"] = c }
            n.geo = g
        }
        return n
    }

    static func format(type: Int, srgb: Bool, elem: String) -> MTLPixelFormat {
        switch elem { case "f32": return .rgba32Float; case "f16": return .rgba16Float; default: return srgb ? .rgba8Unorm_srgb : .rgba8Unorm }
    }
    private func loadTextures(_ data: Data) {
        let cb = gpu.queue.makeCommandBuffer()!, blit = cb.makeBlitCommandEncoder()!
        for (id, j) in textureInfo {
            let s = gpu.sampler(wrapS: j["wrapS"].i, wrapT: j["wrapT"].i, mag: j["mag"].i, min: j["min"].i, aniso: j["aniso"].i, compare: j["type"].i == 1014 && j["mag"].i == 1006)
            guard j["at"].has else {     // render targets and generated maps: filled in by the renderer
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false); d.usage = .shaderRead
                tex[id] = Tex(gpu.device.makeTexture(descriptor: d)!, s); continue
            }
            let w = j["w"].i, h = j["h"].i, f = Self.format(type: j["type"].i, srgb: j["cs"].str == "srgb", elem: j["elem"].str), mips = j["mips"].b
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: mips)
            d.usage = [.shaderRead, .renderTarget]; d.storageMode = .shared
            let t = gpu.device.makeTexture(descriptor: d)!, row = w * (f == .rgba32Float ? 16 : f == .rgba16Float ? 8 : 4)
            data.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress! + j["at"].i, bytesPerRow: row) }
            if mips { blit.generateMipmaps(for: t) }
            tex[id] = Tex(t, s)
        }
        blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
    }
}

extension Forest {
    /// random per-model values that the baked tree meshes were made with
    static func configure(_ f: JS) {
        profiles = f["profiles"].arr.map { Profile(offsetX: $0["offsetX"].d, offsetZ: $0["offsetZ"].d, radius: $0["radius"].d, height: $0["height"].d) }
        seedAfterModels = UInt32(f["seed"].i)
    }
}
