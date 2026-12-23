import Foundation
import Metal
import simd

/// Road, forest, fixtures, sky, airborne snow and their shadow atlas.
final class WorldRenderer {
    let gpu: GPU, A: Assets
    private(set) var road: RoadSystem, side: Roadside
    let L: [String: Uni]
    static let lanternFirst = D3(2.2, 0.445, 0.255), lanternLast = D3(8.5, 8e-3, 4e-3), rose = D3(1, 0.56, 0.63)
    static func lanternColor(_ i: Int) -> D3 { lanternFirst + (lanternLast - lanternFirst) * (Double(i) / 9) }

    // road
    private struct Tile { var id: Int? = nil, revision = 0, geo = Geo(), shadow = Geo(), mat: GMat, start = 0.0, rim: Geo? = nil }
    private var tiles: [Tile] = []
    private let roadIndex: MTLBuffer, roadTiled: MTLBuffer, across: MTLBuffer, shadowIndex: MTLBuffer, shadowStride: Int, shadowCount: Int
    private lazy var rimIndex: MTLBuffer = Self.makeRimIndex(gpu)
    private let rimMat: GMat
    private var roadTexture: Tex
    // forest
    private struct Bounds {
        let centre: D3, half: D3

        // Union all representations so that one visibility test covers trunk, canopy and mirror meshes.
        init(_ meshes: [Geo]) {
            var lo = D3(repeating: .infinity), hi = -lo
            for mesh in meshes {
                let v = mesh.attrs["position"]!
                let p = (v.buffer.contents() + v.offset).assumingMemoryBound(to: Float.self)
                for i in 0..<v.count {
                    let j = i * v.n, point = D3(Double(p[j]), Double(p[j+1]), Double(p[j+2]))
                    lo = simd_min(lo, point); hi = simd_max(hi, point)
                }
            }
            centre = (hi + lo) * 0.5
            half = (hi - lo) * 0.5
        }
        init(_ local: Bounds, _ m: simd_float4x4) {
            let a = M4(columns: (D4(m.columns.0), D4(m.columns.1), D4(m.columns.2), D4(m.columns.3)))
            centre = a.point(local.centre)
            let r = a.upper
            // Leave room for single-precision projection at large rally distances.
            let pad = 0.1 + simd_length(centre) * 0.000002
            let ex = simd_abs(r.columns.0) * local.half.x
            let ey = simd_abs(r.columns.1) * local.half.y
            let ez = simd_abs(r.columns.2) * local.half.z
            half = ex + ey + ez + D3(repeating: pad)
        }
        func intersects(_ frustum: Frustum) -> Bool {
            for p in frustum.planes {
                let n = D3(p.x, p.y, p.z)
                if simd_dot(n, centre) + p.w + simd_dot(simd_abs(n), half) < 0 { return false }
            }
            return true
        }
    }
    private struct Part {
        let kind: Int, geo: [Geo], sphere: D4, bounds: [Bounds]
    }
    private struct Block { var revision = -1, start = 0.0, parts: [Part] = [] }
    private var localBounds: [Bounds] = []
    private var visibleIndices: [Int] = []
    private var blocks: [Block] = []
    private let variants: [[(Geo, GMat)]], trunks: [Geo], bark: GMat, far: GMat
    private let leafShadow: [Int: GMat]
    // fixtures
    private let poleMat: GMat, mast: Geo, housing: Geo, lens: Geo, wood: Geo, cable: Geo
    private var arms: [Double: Geo] = [:]
    private let armBase: Geo
    private var emitters: [GMat] = []
    private let lampLocal: [Node]
    private let markers: Geo, markerMat: GMat, chevrons: Geo, chevronMat: GMat, flags: Geo?
    private var markerCount = 0, chevronCount = 0
    // air
    private let powderMat: GMat, spans: [(lo: Double, hi: Double, geo: Geo)]
    let powder: Tex
    private let centreline: Tex
    private var snowCentre: Int?
    let flakes: Flakes
    private let sky: Node, skyMat: GMat, below: Node
    let words: LanternWords
    // shadows
    static let N = 640
    private let atlas: Tex, tileDepth: MTLTexture, beamDepth: MTLTexture
    private let depthPlain: GMat, depthInst: GMat
    private struct Slot { var key: Double?; let x: Int, y: Int; var matrix = M4.identity; let rect: D4 }
    private var slots: [Slot]
    private var markerDirty = false
    /// lamps sorted for this frame (xyz, kind; w < 0 dark)
    private(set) var sorted: [D4] = []
    var lampsSource: [Poles.Pole] = []
    private var curve = false
    var fogSteps = 6
    private let windU = Uni([0, 1])
    /// linear colour of each sorted lamp, worked out once per frame instead of per pixel
    private let lampTint: Uni

    init(assets: Assets, side: Roadside, language: String) {
        A = assets; gpu = assets.gpu; self.side = side; road = side.road; L = assets.L
        let gpu = self.gpu, cols = RoadMesh.cols, span = RoadMesh.span
        // One uniform for every world built on these assets. It must be bound before the road material is cloned.
        lampTint = assets.mat.values.compactMap { $0.uniforms["lampTint"] }.first ?? Uni([Float](repeating: 0, count: 24))
        for m in assets.mat.values where m.uniforms["lamps"] != nil { m.uniforms["lampTint"] = lampTint }
        // --- road index buffers
        var ix: [UInt16] = []; ix.reserveCapacity(span * (cols - 1) * 6)
        for j in 0..<span { for i in 0..<(cols - 1) { let p = j * cols + i, r = p + cols; ix += [p, p + 1, r + 1, p, r + 1, r].map { UInt16($0) } } }
        roadIndex = gpu.buffer(ix)
        var tiled: [UInt16] = []; tiled.reserveCapacity(ix.count)
        let tile = 8
        for start in stride(from: 0, to: span, by: tile) {
            for col in stride(from: 0, to: cols - 1, by: tile) {
                for j in start..<(start + tile) {
                    let lo = (j * (cols - 1) + col) * 6
                    tiled.append(contentsOf: ix[lo..<(lo + tile * 6)])
                }
            }
        }
        roadTiled = gpu.buffer(tiled)
        across = gpu.buffer((0...span).flatMap { _ in RoadMesh.xs.map { Float($0) } })
        var sx: [UInt16] = [], j = 0
        while j < span + 1 - 3 {
            var i = 0
            while i < cols - 1 {
                let k = min(i + (abs(Double(i) - Double(cols - 1) * 0.5) < 28 ? 5 : 1), cols - 1), a = j * cols + i, b = a + 3 * cols, c = j * cols + k
                sx += [a, c, b, b, c, c + 3 * cols].map { UInt16($0) }
                i = k
            }
            j += 3
        }
        shadowIndex = gpu.buffer(sx); shadowCount = sx.count; shadowStride = sx.count / (span / 3)
        let ids = A.doc["ids"]
        let base = A.mat[ids["road"].i]!
        for _ in 0..<RoadMesh.capacity { let m = base.clone(); m.uniforms["roadProfile"] = Uni(); m.uniforms["windU"] = windU; tiles.append(Tile(mat: m)) }
        rimMat = A.mat.values.first { $0.prog == 55 }!.clone()
        roadTexture = base.uniforms["snowGrain"]!.tex!
        // --- forest
        let f = A.doc["forest"]
        variants = f["variants"].arr.map { $0.arr.map { p in (assets.geo[p[0].i]!, assets.mat[p[1].i]!) } }
        trunks = f["trunks"].arr.map { assets.geo[$0.i]! }
        bark = A.mat[f["bark"].i]!; far = A.mat[f["far"].i]!
        localBounds = variants.indices.map { [variants, trunks] k in
            var meshes = variants[k].map { $0.0 }
            if k < 9 { meshes += [trunks[k], variants[10 + k % 4][0].0] }
            return Bounds(meshes)
        }
        var seenForest = Set<ObjectIdentifier>()
        func vcoForest(_ g: Geo) {
            let id = ObjectIdentifier(g)
            if seenForest.contains(id) { return }
            seenForest.insert(id)
            guard let ib = g.index, !g.index32, g.start == 0, g.count >= 48, let vc = g.attrs["position"]?.count else { return }
            let p = (ib.contents() + g.indexOffset).assumingMemoryBound(to: UInt16.self)
            let optI = optimizeIndexBuffer((0..<g.count).map { UInt32(p[$0]) }, vertexCount: vc)
            g.index = gpu.buffer(optI.map { UInt16($0) })
            g.indexOffset = 0
        }
        for v in variants { for (g, _) in v { vcoForest(g) } }
        for g in trunks { vcoForest(g) }
        blocks = side.forest.blocks.map { _ in Block() }
        // --- fixtures
        poleMat = A.mat[ids["pole_mat"].i]!
        let lamp = A.node[ids["lamp"].i]!, pole = A.node[ids["pole"].i]!
        lampLocal = lamp.children
        mast = lampLocal[0].geo!; armBase = lampLocal[1].geo!; housing = lampLocal[2].geo!; lens = lampLocal[3].geo!
        wood = pole.children[0].geo!; cable = A.node[ids["cable"].i]!.geo!
        func emitter(_ c: D3) -> GMat { let m = assets.mat[ids["white"].i]!.clone(), u = Uni([0, 0, 0]); u.set(c); m.uniforms["radiance"] = u; return m }
        emitters = [A.mat[ids["white"].i]!, A.mat[ids["amber"].i]!, emitter(Self.rose * 11.35)] + (0..<10).map { emitter(Self.lanternColor($0) * 11.35) }
        let mk = A.node[ids["markers"].i]!, cv = A.node[ids["chevrons"].i]!
        markers = Geo(sharing: mk.geo!); markerMat = mk.mats[0]; chevrons = Geo(sharing: cv.geo!); chevronMat = cv.mats[0]
        flags = road.endless ? nil : Self.finishFlags(gpu, road)
        // --- powder and sky
        powderMat = A.mat[0]!.clone(); if !road.endless { powderMat.prog = 100 }
        spans = (road.endless ? A.doc["spans"] : A.doc["sprint"]["spans"]).arr.map { ($0["lo"].d, $0["hi"].d, assets.geo[$0["geo"].i]!) }
        powder = base.uniforms["powderGrid"]!.tex!
        powder.mtl = gpu.target(480, 1280, .rgba16Float).mtl
        centreline = base.uniforms["centreline"]!.tex!
        flakes = Flakes(assets: A, node: A.node[ids["flakes"].i]!, sprint: !road.endless)
        sky = A.node[ids["sky"].i]!; skyMat = sky.mats[0]; below = A.node[ids["below"].i]!
        words = LanternWords(assets: A, road: road, language: language)
        // --- shadows
        atlas = L["winterDepth"]!.tex!
        atlas.mtl = gpu.target(Self.N * 4, Self.N * 2, .depth32Float).mtl
        tileDepth = gpu.target(Self.N, Self.N, .depth32Float).mtl; beamDepth = gpu.target(Self.N * 2, Self.N, .depth32Float).mtl
        L["shadowStep"]!.set(1 / Double(Self.N * 4), 1 / Double(Self.N * 2))
        depthPlain = GMat(id: -1, prog: 1, uniforms: [:]); depthInst = GMat(id: -2, prog: 2, uniforms: [:])
        depthPlain.side = 2; depthInst.side = 2
        var ls: [Int: GMat] = [:]
        for v in variants { for (_, m) in v where m.side == 2 && ls[m.id] == nil { let d = GMat(id: -3, prog: 3, uniforms: ["leafMap": m.uniforms["forestAlbedo"]!]); d.side = 2; ls[m.id] = d } }
        leafShadow = ls
        slots = (0..<6).map { i in let x = (i + 2) % 4, y = i < 2 ? 0 : 1; return Slot(key: nil, x: x * Self.N, y: y * Self.N, rect: D4(Double(x) / 4, Double(y) / 2, 0.25, 0.5)) }
        L["shadowOn"]!.x = 1
        // --- granular snow map of this seed
        let n = 512, d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: true)
        d.usage = [.shaderRead, .renderTarget]; d.storageMode = .shared
        let t = gpu.device.makeTexture(descriptor: d)!
        t.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: Self.snowBytes(road), bytesPerRow: n * 4)
        let cb = gpu.queue.makeCommandBuffer()!, bl = cb.makeBlitCommandEncoder()!; bl.generateMipmaps(for: t); bl.endEncoding(); cb.commit()
        base.uniforms["snowGrain"]!.tex!.mtl = t
        if !road.endless { snowProfileSprint() }
        ensure(0)
        _ = (occluderPipe, baseFogPipe3D, baseFogLampPipe3D, lampSpherePipe, lampFullPipe)
        if road.endless { prepareSignPipelines() }
    }
    private static func snowBytes(_ r: RoadSystem) -> [UInt8] { if let b = r.snowGrain { return b }; let b = r.surface.snowTexture(); r.snowGrain = b; return b }

    // MARK: streaming
    func ensure(_ s: Double) {
        side.ensure(s)
        for t in road.surface.tiles.indices {
            let src = road.surface.tiles[t]
            guard let id = src.id, src.row == RoadMesh.lines, tiles[t].id != id || tiles[t].revision != src.revision else { continue }
            upload(t, src, id)
        }
        for (i, b) in side.forest.blocks.enumerated() where blocks[i].revision != b.revision { blocks[i] = makeBlock(b) }
        if road.endless { streamProfile(s) }
        syncMarkers()
    }
    private func upload(_ i: Int, _ t: RoadMesh.Tile, _ id: Int) {
        let cols = RoadMesh.cols, verts = (RoadMesh.span + 1) * cols
        let pos = t.xyz.withUnsafeBufferPointer { gpu.device.makeBuffer(bytes: $0.baseAddress! + cols * 3, length: verts * 12, options: .storageModeShared)! }
        let nb = gpu.buffer(length: verts * 8), q = nb.contents().assumingMemoryBound(to: Int16.self)
        t.normal.withUnsafeBufferPointer { s in for v in 0..<verts { for c in 0..<3 { q[v * 4 + c] = s[(v + cols) * 3 + c] }; q[v * 4 + 3] = 0 } }
        let g = Geo()
        g.attrs = ["position": Attr(buffer: pos, offset: 0, n: 3, count: verts), "normal": Attr(buffer: nb, offset: 0, n: 3, count: verts, short4: true), "roadData": Attr(buffer: across, offset: 0, n: 1, count: verts)]
        g.index = roadIndex; g.count = RoadMesh.span * (cols - 1) * 6
        let sh = Geo(); sh.attrs = ["position": g.attrs["position"]!]; sh.index = shadowIndex; sh.count = shadowCount
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 512, height: RoadMesh.texRows, mipmapped: false); d.usage = .shaderRead; d.storageMode = .shared
        let tx = gpu.device.makeTexture(descriptor: d)!
        tx.replace(region: MTLRegionMake2D(0, 0, 512, RoadMesh.texRows), mipmapLevel: 0, withBytes: t.profile, bytesPerRow: 512 * 16)
        tiles[i].mat.uniforms["roadProfile"]!.tex = Tex(tx, centreline.sampler)
        tiles[i].id = id; tiles[i].revision = t.revision; tiles[i].geo = g; tiles[i].shadow = sh; tiles[i].start = Double(id * RoadMesh.span) / Double(RoadMesh.steps); tiles[i].rim = nil
        tiles[i].mat.blocks.removeAll()
    }
    private func makeBlock(_ b: Forest.Block) -> Block {
        var o = Block(); o.revision = b.revision; o.start = b.start ?? 0
        for k in 0..<14 where !b.matrices[k].isEmpty {
            let n = b.matrices[k].count, mb = gpu.buffer(b.matrices[k]), cb = gpu.buffer(b.shades[k].flatMap { [$0, $0, $0] })
            var lo = SIMD3<Float>(repeating: .infinity), hi = -lo, scale: Float = 0
            for m in b.matrices[k] { let p = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z); lo = min(lo, p); hi = max(hi, p); scale = max(scale, max(simd_length(m.columns.0), m.columns.1.y)) }
            let bs = variants[k][0].0.sphere, reach = Double(scale) * (simd_length(D3(bs.x, bs.y, bs.z)) + bs.w), c = D3((lo + hi) * 0.5), r = Double(simd_length(hi - lo)) * 0.5 + reach
            let geos = (variants[k].map { $0.0 } + (k < 9 ? [trunks[k], variants[10 + k % 4][0].0] : [])).map { src -> Geo in
                let g = Geo(sharing: src); g.instances = n
                for c in 0..<4 { g.attrs["instanceMatrix_\(c)"] = Attr(buffer: mb, offset: c * 16, n: 4, count: n, instanced: true) }
                g.attrs["instanceColor"] = Attr(buffer: cb, offset: 0, n: 3, count: n, instanced: true)
                return g
            }
            let bounds = b.matrices[k].map { Bounds(localBounds[k], $0) }
            o.parts.append(Part(kind: k, geo: geos, sphere: D4(c, r), bounds: bounds))
        }
        return o
    }
    /// Preserve the source order. Each camera, including each shadow light, gets its own slice.
    /// The arc shader bends world space, so its colour passes keep the original broad test.
    private func visibleTrees(_ part: Part, _ fr: Frustum) -> Pass.InstanceSlice? {
        visibleIndices.removeAll(keepingCapacity: true)
        for i in part.bounds.indices where part.bounds[i].intersects(fr) { visibleIndices.append(i) }
        let count = visibleIndices.count
        if count == part.bounds.count { return nil }
        if count == 0 { return Pass.InstanceSlice(buffer: gpu.zero, offset: 0, count: 0) }
        let attrs = part.geo[0].attrs
        let matrices = attrs["instanceMatrix_0"]!.buffer.contents()
        let colours = attrs["instanceColor"]!.buffer.contents()
        let (buffer, at, ptr) = gpu.alloc(count * 76)
        for (i, k) in visibleIndices.enumerated() {
            memcpy(ptr + i * 64, matrices + k * 64, 64)
            memcpy(ptr + count * 64 + i * 12, colours + k * 12, 12)
        }
        return Pass.InstanceSlice(buffer: buffer, offset: at, count: count)
    }

    private struct TreeBin {
        var matrices: [simd_float4x4] = [], colours: [SIMD3<Float>] = [], meshes: [Geo] = []
    }
    private var treeBins = Array(repeating: TreeBin(), count: 28)
    private func addTrees(_ part: Part, _ fr: Frustum, far: Bool) {
        let j = part.kind + (far ? 14 : 0)
        let attrs = part.geo[0].attrs
        let matrices = attrs["instanceMatrix_0"]!.buffer.contents().assumingMemoryBound(to: simd_float4x4.self)
        let colours = attrs["instanceColor"]!.buffer.contents().assumingMemoryBound(to: Float.self)
        treeBins[j].meshes = part.geo
        for i in part.bounds.indices where part.bounds[i].intersects(fr) {
            treeBins[j].matrices.append(matrices[i])
            treeBins[j].colours.append(SIMD3<Float>(colours[3 * i], colours[3 * i + 1], colours[3 * i + 2]))
        }
    }
    private var treeSlices = [Pass.InstanceSlice?](repeating: nil, count: 28)
    private func treeSlice(_ j: Int) -> Pass.InstanceSlice {
        let n = treeBins[j].matrices.count, (buffer, at, ptr) = gpu.alloc(n * 76)
        treeBins[j].matrices.withUnsafeBytes { _ = memcpy(ptr, $0.baseAddress!, n * 64) }
        for i in 0..<n {
            var c = treeBins[j].colours[i]
            memcpy(ptr + 64 * n + 12 * i, &c, 12)
        }
        return Pass.InstanceSlice(buffer: buffer, offset: at, count: n)
    }
    private func clearTrees(_ j: Int) {
        treeBins[j].matrices.removeAll(keepingCapacity: true)
        treeBins[j].colours.removeAll(keepingCapacity: true)
    }
    private func shadowTrees(_ p: Pass) {
        for j in treeBins.indices where !treeBins[j].matrices.isEmpty {
            let slice = treeSlice(j)
            for (i, v) in variants[j % 14].enumerated() {
                let g = treeBins[j].meshes[i]
                if let l = leafShadow[v.1.id] { p.draw(l, g, model: .identity, slice: slice) }
                else { p.draw(depthInst, g, model: .identity, depthOnly: true, slice: slice) }
            }
            clearTrees(j)
        }
    }
    /// Trunks and stumps have no holes: drawn first, they hide the road and leaves behind them before shading.
    private func solidTrees(_ p: Pass, rear: Bool) {
        for j in treeBins.indices where !treeBins[j].matrices.isEmpty {
            let k = j % 14, slice = treeSlice(j)
            treeSlices[j] = slice
            if k < 10 { p.draw(variants[k][0].1, treeBins[j].meshes[rear && k < 9 ? 2 : 0], model: .identity, slice: slice, writeColor1: true) }
        }
    }
    /// Leaf cards discard pixels, so they come after everything solid.
    private func leafTrees(_ p: Pass) {
        for j in treeBins.indices where !treeBins[j].matrices.isEmpty {
            let k = j % 14, slice = treeSlices[j]!
            if k >= 10 { p.draw(variants[k][0].1, treeBins[j].meshes[0], model: .identity, slice: slice, writeColor1: true) }
            else if k < 9 { p.draw(j >= 14 ? far : variants[k][1].1, treeBins[j].meshes[j >= 14 ? 3 : 1], model: .identity, slice: slice, writeColor1: true) }
            clearTrees(j)
        }
    }

    private func streamProfile(_ s: Double) {
        let centre = Int(floor(s / 128)) * 128
        if snowCentre == centre { return }
        var a = profile
        for p in (centre - 512)..<(centre + 512) {
            if let c = snowCentre, p >= c - 512, p < c + 512 { continue }
            let j = ((p + 128) & 1023) * 4, q = Double(p)
            a[j] = Float(road.roadX(q)); a[j + 1] = Float(road.roadLevel(q)); a[j + 2] = Float(road.roadTilt(q)); a[j + 3] = Float(road.roadSlope(q))
        }
        profile = a; snowCentre = centre
        putProfile(1)
    }
    private var profile = [Float](repeating: 0, count: 4096)
    private func putProfile(_ rows: Int) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 1024, height: rows, mipmapped: false); d.usage = .shaderRead; d.storageMode = .shared
        let t = gpu.device.makeTexture(descriptor: d)!
        t.replace(region: MTLRegionMake2D(0, 0, 1024, rows), mipmapLevel: 0, withBytes: profile, bytesPerRow: 16384)
        centreline.mtl = t
    }
    private func snowProfileSprint() {
        let rows = Int((Double(road.worldEnd + 256) / 1024).rounded(.up))
        profile = (0..<(1024 * rows)).flatMap { i -> [Float] in let q = Double(i - 128); return [Float(road.roadX(q)), Float(road.roadLevel(q)), Float(road.roadTilt(q)), Float(road.roadSlope(q))] }
        putProfile(rows)
    }
    private var markerRevision = -1, chevronRevision = -1
    // Signs can first appear kilometres into a rally. Build their pipelines on the
    // loading queue, after syncMarkers has set up the actual instance layouts.
    private func prepareSignPipelines() {
        for (mesh, material, defProg) in [(markers, markerMat, 209), (chevrons, chevronMat, 250)] {
            _ = gpu.pipeline(gpu.programs[defProg]!, mesh, blend: material.blendKey,
                             colorWrite: material.colorWrite, color: FrameRenderer.hdr,
                             depth: .depth32Float, depthOnly: false, color1: .r32Float, writeColor1: true)
            _ = gpu.pipeline(gpu.programs[material.prog]!, mesh, blend: material.blendKey,
                             colorWrite: material.colorWrite, color: FrameRenderer.hdr,
                             depth: .depth32Float, depthOnly: false, color1: .r32Float, writeColor1: false)
        }
        _ = gpu.pipeline(gpu.programs[depthInst.prog]!, markers, blend: 0,
                         colorWrite: depthInst.colorWrite, color: .invalid,
                         depth: .depth32Float, depthOnly: true)
    }

    private func syncMarkers() {
        func fill(_ g: Geo, _ m: MarkerMotion, _ extra: String, _ n: Int, _ v: [Float]) {
            // Empty batches need the same vertex layout but never issue a draw.
            let mb = m.poses.isEmpty ? gpu.zero : gpu.buffer(m.poses.map { $0.matrix })
            for c in 0..<4 { g.attrs["instanceMatrix_\(c)"] = Attr(buffer: mb, offset: c * 16, n: 4, count: m.poses.count, instanced: true) }
            g.attrs[extra] = Attr(buffer: v.isEmpty ? gpu.zero : gpu.buffer(v), offset: 0, n: n, count: m.poses.count, instanced: true)
            g.instances = m.poses.count
        }
        if side.delineators.revision != markerRevision {
            markerRevision = side.delineators.revision
            fill(markers, side.delineators, "detail", 2, side.markers.flatMap { [Float($0.side), Float(0.5 + 0.5 * sin($0.m * 9.163 + $0.side * 2.7))] })
        }
        if side.chevrons.revision != chevronRevision {
            chevronRevision = side.chevrons.revision
            fill(chevrons, side.chevrons, "turn", 1, side.chevrons.sites.map { _ in Float(side.chevronDirection) })
        }
    }

    // MARK: per frame lighting (upstream updateScene)
    func update(_ st: Motion, orientation: DQ, eye: M4) {
        let story = road.endless
        presentArc(st)
        let on = L["lanternArc"]!.f[3] > 0
        if story, on != curve { curve = on }
        words.update(st, L)
        let aim = orientation.act(D3(0, 0, -1)), up = orientation.act(D3(0, 1, 0))
        L["aim"]!.set(aim); L["beamUp"]!.set(up)
        L["car"]!.set(D3(st.x, 0.85 + st.ht + st.roadY, -st.s) + aim * 0.53)
        L["airTime"]!.x = st.t; L["unshadowedMist"]!.x = 0; L["fogSamples"]!.x = Double(fogSteps)
        func rank(_ l: D4) -> Double { let b = l.z + st.s; return abs(b) + (b > 70 ? 25 * 2.7 : 0) }
        sorted = side.poles.lamps.filter { $0.active && $0.lit && $0.light.w >= 0 }.map { $0.light }.sorted { let a = rank($0), b = rank($1); return a != b ? a < b : $0.z > $1.z }
        while sorted.count < 6 { sorted.append(D4(0, 4096, 4096 + 32 * Double(sorted.count), -1)) }
        for i in 0..<6 {
            L["lamps"]!.set(sorted[i], at: i)
            lampTint.set(D4(Self.surfaceTint(sorted[i].w), 0), at: i)
        }
        let s = st.s, sky = 0.45 + 0.21 * cos(0.031 * s - 0.46) + 0.12 * sin(0.069 * s)
        L["skyGlow"]!.x = sky
        L["clearing"]!.x = smoothEdge(1, 23, (road.gladeWidth(s, side: -1) + road.gladeWidth(s, side: 1)) * 0.5)
        background = D3(0.035 + 0.104 * sky, 0.044 + 0.106 * sky, 0.061 + 0.109 * sky)
        flakes.update(st, road)
    }
    /// lampSurfaceColor of the road and tree shaders
    private static func surfaceTint(_ kind: Double) -> D3 {
        if kind > 1.5 { return (kind < 2.5 ? rose : lanternFirst + (lanternLast - lanternFirst) * ((kind - 3) / 9)) * 1.29 }
        let white = D3(0.84, 0.888, 0.966), amber = D3(1.47, 0.69, 0.198)
        return white + (amber - white) * kind
    }
    private(set) var background = D3(0, 0, 0)
    static func lanternBend(_ m: Double) -> Double {
        if !(m > 48300 && m < 63300) { return 0 }
        let k = smoothEdge(48300, 48540, m) * (1 - smoothEdge(59600, 63300, m))
        return k < 5e-4 ? 0 : k
    }
    private func presentArc(_ st: Motion) {
        let k = road.endless ? Self.lanternBend(st.distance) : 0, u = L["lanternArc"]!
        if k == 0 { u.f[3] = 0; return }
        let start = road.roadStation(st.distance + 36), radius = 15.4
        u.set(D4(start, road.roadElevation(start), radius * 1.52, k / radius))
    }
    func opticalCentre(_ v: D3) -> D3 {
        let k = L["lanternArc"]!.d4(), d = -v.z - k.x
        if k.w <= 0 || d <= 0 { return v }
        let u = min(d, k.z), a = u * k.w, h = v.y - k.y, r = min(h, 10) + max(0, h - 10) * 0.18
        var o = v
        o.y += 2 * pow(sin(a * 0.5), 2) / k.w + (d - u) * sin(a) + r * (cos(a) - 1)
        o.z += d - sin(a) / k.w - (d - u) * cos(a) + r * sin(a)
        return o
    }
    func radiance(_ kind: Double) -> D3 { emitters[max(0, min(emitters.count - 1, Int(kind)))].uniforms["radiance"]!.d3 }

    // MARK: suspended powder
    func drawPowder(_ cb: MTLCommandBuffer, s: Double, t: Double) {
        let u = powderMat.uniforms
        if road.endless {
            let a = road.sector(s).straight, run = a ?? road.sector(s + 84).straight
            u["widening"]!.x = run?.shift ?? 0
            if let r = run { u["wideCentre"]!.x = r.centre; u["halfSpan"]!.x = r.span }
        } else { u["widening"]!.x = 0 }
        let origin = floor(s * 16) * 0.0625 - 20, pixel = 54.4 / 480
        u["windOrigin"]!.x = origin; u["windTime"]!.x = t
        let wcX = jsRound(road.roadX(origin + 40) / pixel) * pixel
        u["windCentre"]!.x = wcX
        let m = tiles[0].mat.uniforms
        m["windOrigin"]!.x = origin; m["windCentre"]!.x = wcX
        do {
            var loX = Double.infinity, hiX = -Double.infinity
            var q = origin - 2.0
            while q <= origin + 82.0 {
                let rx = road.roadX(q)
                if rx < loX { loX = rx }
                if rx > hiX { hiX = rx }
                q += 2.0
            }
            let pad = 5.4 + abs(u["widening"]!.x) + 4.5
            let uMin = max(0.0, 0.5 + (loX - pad - wcX) / 54.4)
            let uMax = min(1.0, 0.5 + (hiX + pad - wcX) / 54.4)
            windU.set(uMin, uMax)
        }
        var c = Camera(); c.projection = .ortho(-1, 1, 1, -1, 0, 2); c.orthographic = true
        let p = Pass(gpu, cb, camera: c, color: powder.mtl, depth: nil, label: "powder")
        for sp in spans {
            let o = road.endless ? 1024 * jsRound((origin - sp.lo) / 1024) : 0
            if sp.hi + o > origin - 40 && sp.lo + o < origin + 86 { p.draw(powderMat, sp.geo, model: .identity) }
        }
        p.end()
    }

    // MARK: shadow atlas
    /// `cull` may see less than the tile's own camera when nothing reads the rest.
    private func casters(_ p: Pass, _ cull: Camera, _ near: Double, _ far: Double) {
        let fr = Frustum(cull.viewProjection)
        for (i, b) in blocks.enumerated() where side.forest.blocks[i].start != nil && b.start <= far && b.start + 36 >= near {
            for part in b.parts where fr.contains(D3(part.sphere.x, part.sphere.y, part.sphere.z), part.sphere.w) {
                addTrees(part, fr, far: false)
            }
        }
        shadowTrees(p)
        // only road rows between the nearest and farthest corner of the view can cast
        let span = Self.stations(cull), near = max(near, span.lo - 0.6), far = min(far, span.hi + 0.6)
        let rows = shadowCount / shadowStride
        for t in tiles where t.id != nil {
            let from = max(0, Int(floor((near - t.start) * 7 / 3)) - 1), last = min(rows, Int(ceil((far - t.start) * 7 / 3)) + 1)
            if last > from { p.draw(depthPlain, t.shadow, model: .identity, first: from * shadowStride, count: (last - from) * shadowStride, depthOnly: true) }
        }
        for l in side.poles.lamps where l.active {
            let m = M4(l.pose) * .compose(D3(0, l.height * 0.5, 0), .one, D3(1, l.height / 7, 1))
            if fr.contains(m.position, l.height) { p.draw(depthPlain, mast, model: m, depthOnly: true) }
        }
        for u in side.poles.utilities where u.active {
            let m = M4(u.pose) * .compose(D3(0, u.height * 0.5, 0), .one, D3(1, 1, 1))
            if fr.contains(m.position, 5) { p.draw(depthPlain, wood, model: m, depthOnly: true) }
        }
        if markers.instances > 0 { p.draw(depthInst, markers, model: .identity, depthOnly: true) }
    }
    /// Stations covered by the corners of a camera's view.
    private static func stations(_ cam: Camera) -> (lo: Double, hi: Double) {
        let inv = cam.viewProjection.inverse
        var a = Double.infinity, z = -Double.infinity
        for i in 0..<8 { let v = -inv.point(D3(i & 1 != 0 ? 1 : -1, i & 2 != 0 ? 1 : -1, i & 4 != 0 ? 1 : -1)).z; a = min(a, v); z = max(z, v) }
        return (a, z)
    }
    private func tile(_ cb: MTLCommandBuffer, _ cam: Camera, _ x: Int, _ y: Int, _ tex: MTLTexture, _ near: Double, _ far: Double, cull: Camera? = nil) -> M4 {
        let p = Pass(gpu, cb, camera: cam, color: nil, depth: tex, storeDepth: true, label: "shadow tile")
        casters(p, cull ?? cam, near, far)
        p.end()
        let b = cb.makeBlitCommandEncoder()!
        b.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: tex.width, height: tex.height, depth: 1), to: atlas.mtl, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: x, y: y, z: 0))
        b.endEncoding()
        return cam.viewProjection
    }
    func drawShadows(_ cb: MTLCommandBuffer, _ st: Motion) {
        let N = Self.N, lamps = (0..<6).map { L["lamps"]!.d4($0) }, exact = sorted.prefix(6).map { $0 }
        for i in slots.indices { if let k = slots[i].key, side.poles.shadowDirty(-k) { slots[i].key = nil } }
        if let d = side.delineators.dirty {
            for i in slots.indices { if let k = slots[i].key, k >= d.lowerBound - 25, k <= d.upperBound + 25 { slots[i].key = nil } }
            side.delineators.dirty = nil
        }
        side.poles.presented()
        let keys = exact.map { $0.z }
        for i in 0..<6 {
            let l = exact[i]
            if lamps[i].w < 0 { L["lampClips"]!.set(M4.identity, at: i); L["lampTiles"]!.set(D4(0, 0, 0, 0), at: i); continue }
            if road.endless && abs(st.s + l.z) > 161 { continue }
            var k = slots.firstIndex { $0.key == l.z }
            if k == nil {
                k = slots.firstIndex { $0.key == nil || !keys.contains($0.key!) }
                var c = Camera(); c.projection = .perspective(fov: 136, aspect: 1, near: 0.29, far: 23)
                let e = D3(l.x, l.y, l.z), r = M4.lookAt(eye: e, target: e - D3(0, 1, 0), up: D3(0, 0, -1))
                c.world = M4(columns: (D4(r.columns.0, 0), D4(r.columns.1, 0), D4(r.columns.2, 0), D4(e, 1)))
                slots[k!].matrix = tile(cb, c, slots[k!].x, slots[k!].y, tileDepth, -l.z - 24, -l.z + 24)
                slots[k!].key = l.z
            }
            L["lampClips"]!.set(slots[k!].matrix, at: i); L["lampTiles"]!.set(slots[k!].rect, at: i)
        }
        var c = Camera(); c.projection = .perspective(fov: 55, aspect: 2, near: 0.34, far: 65)
        let e = D3(st.x, 0.85 + st.ht + st.roadY, -st.s) + aimD * 0.53
        let r = M4.lookAt(eye: e, target: e + aimD + D3(0, 0.045, 0), up: D3(0, 1, 0))
        c.world = M4(columns: (D4(r.columns.0, 0), D4(r.columns.1, 0), D4(r.columns.2, 0), D4(e, 1)))
        L["beamSpan"]!.x = Double(N) / Double(N * 2)
        // the shaders ignore this map beyond 60 m
        var reach = c; reach.projection = .perspective(fov: 55, aspect: 2, near: 0.34, far: 60.6)
        L["beamClip"]!.set(tile(cb, c, 0, 0, beamDepth, st.s - 73, st.s + 73, cull: reach))
    }
    var aimD = D3(0, 0, -1)
    /// force every cached lamp tile to be redrawn
    func resetShadows() { for i in slots.indices { slots[i].key = nil } }

    /// Relative lamp vectors and atmospheric transmission depend only on the camera.
    /// Round both positions as Metal does before subtracting them on long roads.
    private func cacheFog(_ camera: Camera) {
        let eye = SIMD3<Float>(camera.world.position)
        let rays = L["cachedRay"]!, lamps = L["lamps"]!, sky = L["skyGlow"]!.x, limit = L["fogLimit"]!.x
        for i in 0..<6 {
            let lamp = lamps.d4(i)
            let v = SIMD3<Float>(Float(lamp.x), Float(lamp.y), Float(lamp.z)) - eye
            let d = Double(simd_length(v))
            let distance = limit > 100 ? opticalDistance(d) : d
            let transmission = exp(-distance * (0.014 + 0.005 * sky + 0.000053 * distance))
                * (1 - smoothEdge(0.765 * limit, limit, distance))
            rays.set(D4(D3(v), lamp.w < 0 ? 0 : transmission), at: i)
        }
    }

    private lazy var strictDepth: MTLDepthStencilState = {
        let d = MTLDepthStencilDescriptor(); d.depthCompareFunction = .less; d.isDepthWriteEnabled = true
        return gpu.device.makeDepthStencilState(descriptor: d)!
    }()

    // MARK: colour pass
    func draw(_ p: Pass, st: Motion, rear: Bool, belowModel: M4? = nil) {
        let s = st.s, cam = p.camera, fr = Frustum(cam.viewProjection), curved = curve
        cacheFog(cam)
        if let b = belowModel { p.draw(below.mats[0], below.geo!, model: b); drawCabinOccluder(p, b) }
        // road rows inside the view
        var lo = s - 121, hi = s + 121
        let seen = Self.stations(cam)
        lo = max(lo, seen.lo - 0.6); hi = min(hi, seen.hi + 0.6)
        let from = Int(floor(lo * 7)), to = Int(ceil(hi * 7)), stride = (RoadMesh.cols - 1) * 6, rim = curved && L["fogLimit"]!.x > 65
        if !curved {
            for b in blocks where b.start < s + 121 && b.start + 36 > s - 120 {
                let distant = abs(b.start + 18 + cam.world.position.z) > 33
                for part in b.parts where !(rear && part.kind == 9) && fr.contains(D3(part.sphere.x, part.sphere.y, part.sphere.z), part.sphere.w) {
                    addTrees(part, fr, far: rear && distant && part.kind < 9)
                }
            }
            solidTrees(p, rear: rear)
            // Where road and trunk have the same depth the trunk still wins, as if it were drawn last.
            // Pass keeps this state for the road, whose material has the same depth flags.
            p.enc.setDepthStencilState(strictDepth)
        }
        for i in tiles.indices {
            guard let id = tiles[i].id else { continue }
            let first = id * RoadMesh.span, r0 = max(0, from - first), r1 = min(RoadMesh.span, to - first)
            if r0 >= r1 { continue }
            let g = tiles[i].geo
            func drawRows(_ a: Int, _ b: Int) {
                if b > a { p.draw(tiles[i].mat, g, model: .identity, prog: curved ? 52 : 6, first: a * stride, count: (b - a) * stride, writeColor1: !curved) }
            }
            if r1 - r0 >= 16 {
                let x = (r0 + 7) / 8 * 8, y = r1 / 8 * 8
                drawRows(r0, x)
                g.index = roadTiled
                drawRows(x, y)
                g.index = roadIndex
                drawRows(y, r1)
            } else { drawRows(r0, r1) }
            if rim {
                if tiles[i].rim == nil { tiles[i].rim = makeRim(i) }
                rimMat.uniforms["roadProfile"] = tiles[i].mat.uniforms["roadProfile"]; rimMat.blocks.removeAll()
                p.draw(rimMat, tiles[i].rim!, model: .identity, first: r0 * 120, count: (r1 - r0) * 120)
            }
        }
        if !curved { p.resetState() }
        for b in blocks where curved && b.start < s + 121 && b.start + 36 > s - 120 {
            let distant = abs(b.start + 18 + cam.world.position.z) > 33
            for part in b.parts where fr.contains(D3(part.sphere.x, part.sphere.y, part.sphere.z), part.sphere.w) {
                let k = part.kind
                if rear && k == 9 { continue }
                for (j, v) in variants[k].enumerated() {
                    var g = part.geo[j], m = v.1
                    if rear && k < 9 { if j == 0 { g = part.geo[2] } else if distant { g = part.geo[3]; m = far } }
                    p.draw(m, g, model: .identity, prog: m.prog == 7 ? 53 : 54)
                }
            }
        }
        var bulbs: [(Double, GMat, M4)] = []
        for l in side.poles.lamps where l.active {
            let m = M4(l.pose), k = l.side, x = -k * l.boom
            if !fr.contains(m.point(D3(0, 4, 0)), 9) { if !curved { continue } }
            let base = RoadSystem.lampOffset - RoadSystem.bulbOffset
            p.draw(poleMat, mast, model: m * .compose(D3(0, l.height * 0.5, 0), .one, D3(1, l.height / 7, 1)), prog: curved ? nil : 205, writeColor1: !curved)
            p.draw(poleMat, armBase, model: m * .compose(D3(0, l.height, 0), .one, D3(k * l.boom / base, 1, 1)), prog: curved ? nil : 205, writeColor1: !curved)
            p.draw(poleMat, housing, model: m * .compose(D3(x, l.height, 0), .one, D3(1, 1, 1)), prog: curved ? nil : 205, writeColor1: !curved)
            if l.lit { let q = m * .compose(D3(x, l.height - 0.065, 0), .one, D3(1.65, 0.53, 0.74)); bulbs.append((-cam.viewProjection.point(q.position).z, emitters[l.kind], q)) }
        }
        for u in side.poles.utilities where u.active {
            let m = M4(u.pose)
            if curved || fr.contains(m.point(D3(0, 4, 0)), 6) { p.draw(poleMat, wood, model: m * .compose(D3(0, u.height * 0.5, 0), .one, D3(1, 1, 1)), prog: curved ? nil : 205, writeColor1: !curved) }
        }
        for sp in side.poles.spans where sp.visible {
            for j in 0..<2 { let m = sp.lines[j]; p.draw(poleMat, cable, model: M4(columns: (D4(m.columns.0), D4(m.columns.1), D4(m.columns.2), D4(m.columns.3))), prog: curved ? nil : 205, writeColor1: !curved) }
        }
        if markers.instances > 0 { p.draw(markerMat, markers, model: .identity, prog: curved ? nil : 209, writeColor1: !curved) }
        if chevrons.instances > 0 { p.draw(chevronMat, chevrons, model: .identity, prog: curved ? nil : 250, writeColor1: !curved) }
        if !curved { leafTrees(p) }
        if let f = flags { p.draw(poleFlag, f, model: .identity, writeColor1: !curved) }
        p.draw(skyMat, sky.geo!, model: .identity, prog: curved ? nil : 210, writeColor1: !curved)
        if !curved { drawDeferredFog3D(p) }
        for b in bulbs.sorted(by: { $0.0 < $1.0 }) { p.draw(b.1, lens, model: b.2) }
        words.draw(p, rear: rear)
        flakes.draw(p)
    }
    /// Recessed static 3D cabin occluder (roof header, upper dash/hood, lower doors, A-pillar inner cores).
    /// Drawn depth-only right after `below` in cabin space so world fragments hidden behind the opaque cabin
    /// early-Z reject before shading. Guards the vertical nearRoad/slush sampling band [0.34, 0.56].
    private lazy var cabinOccluder: Geo = Self.makeCabinOccluder(gpu)
    private lazy var occluderPipe: MTLRenderPipelineState = {
        let src = """
        #include <metal_stdlib>
        using namespace metal;
        struct U { float4x4 mvp; float yLo, yHi; };
        struct VOut { float4 pos [[position]]; };
        vertex VOut occ_vs(const device packed_float3* p [[buffer(0)]], constant U& u [[buffer(1)]], uint vid [[vertex_id]]) {
            float4 c = u.mvp * float4(float3(p[vid]), 1.0f);
            c.z = (c.z + c.w) * 0.5f;
            c.y = -c.y;
            return { c };
        }
        fragment void occ_fs(VOut in [[stage_in]], constant U& u [[buffer(1)]]) {
            if (in.pos.y >= u.yLo && in.pos.y <= u.yHi) discard_fragment();
        }
        """
        let lib = try! gpu.device.makeLibrary(source: src, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "occ_vs")
        d.fragmentFunction = lib.makeFunction(name: "occ_fs")
        d.colorAttachments[0].pixelFormat = FrameRenderer.hdr
        d.colorAttachments[0].writeMask = []
        d.colorAttachments[1].pixelFormat = .r32Float
        d.colorAttachments[1].writeMask = []
        d.depthAttachmentPixelFormat = .depth32Float
        return try! gpu.device.makeRenderPipelineState(descriptor: d)
    }()
    private static func makeCabinOccluder(_ gpu: GPU) -> Geo {
        var pos: [Float] = []
        func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) {
            for v in [a, b, c, a, c, d] { pos += [v.x, v.y, v.z] }
        }
        quad(SIMD3(-0.42, 1.35, -0.66), SIMD3(1.07, 1.35, -0.66), SIMD3(1.07, 1.38, 0.80), SIMD3(-0.42, 1.38, 0.80))
        quad(SIMD3(-0.40, 0.87, -1.04), SIMD3(1.04, 0.87, -1.04), SIMD3(1.04, 0.87, -0.73), SIMD3(-0.40, 0.87, -0.73))
        quad(SIMD3(-0.25, 0.95, -0.92), SIMD3(0.14, 0.95, -0.92), SIMD3(0.14, 0.95, -0.68), SIMD3(-0.25, 0.95, -0.68))
        quad(SIMD3(-0.25, 0.87, -0.68), SIMD3(0.14, 0.87, -0.68), SIMD3(0.14, 0.95, -0.68), SIMD3(-0.25, 0.95, -0.68))
        quad(SIMD3(-0.44, 0.10, -0.90), SIMD3(-0.44, 0.10, 0.70), SIMD3(-0.44, 0.83, 0.70), SIMD3(-0.44, 0.83, -0.90))
        quad(SIMD3(1.07, 0.10, -0.90), SIMD3(1.07, 0.83, -0.90), SIMD3(1.07, 0.83, 0.70), SIMD3(1.07, 0.10, 0.70))
        quad(SIMD3(-0.44, 0.10, -0.90), SIMD3(1.07, 0.10, -0.90), SIMD3(1.07, 0.87, -0.90), SIMD3(-0.44, 0.87, -0.90))
        quad(SIMD3(-0.44, 0.10, 0.70), SIMD3(-0.44, 1.38, 0.70), SIMD3(1.07, 1.38, 0.70), SIMD3(1.07, 0.10, 0.70))
        quad(SIMD3(-0.49, 0.94, -1.03), SIMD3(-0.46, 0.94, -0.98), SIMD3(-0.43, 1.31, -0.62), SIMD3(-0.46, 1.31, -0.68))
        quad(SIMD3(1.11, 0.94, -0.98), SIMD3(1.14, 0.94, -1.03), SIMD3(1.11, 1.31, -0.68), SIMD3(1.08, 1.31, -0.62))
        let g = Geo()
        g.attrs = ["position": Attr(buffer: gpu.buffer(pos), offset: 0, n: 3, count: pos.count / 3)]
        g.count = pos.count / 3
        return g
    }
    private func drawCabinOccluder(_ p: Pass, _ model: M4) {
        struct U { var mvp: simd_float4x4; var yLo: Float; var yHi: Float; var p0: Float = 0; var p1: Float = 0 }
        let h = A.U["readRows"].map { $0.f[3] } ?? 887
        var u = U(mvp: simd_float4x4(p.camera.viewProjection * model), yLo: h * 0.34, yHi: h * 0.56)
        p.enc.setRenderPipelineState(occluderPipe)
        p.enc.setDepthStencilState(gpu.depthState(test: true, write: true))
        p.enc.setCullMode(.none)
        p.enc.setVertexBuffer(cabinOccluder.attrs["position"]!.buffer, offset: 0, index: 0)
        p.enc.setVertexBytes(&u, length: MemoryLayout<U>.size, index: 1)
        p.enc.setFragmentBytes(&u, length: MemoryLayout<U>.size, index: 1)
        p.enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: cabinOccluder.count)
        p.resetState()
        gpu.draws += 1
    }

    // MARK: 3D icosphere Early-Z deferred fog (Build 8)
    private lazy var fogSphere: Geo = Self.makeFogSphere(gpu)
    private static func makeFogSphere(_ gpu: GPU) -> Geo {
        let t = Float((1.0 + sqrt(5.0)) * 0.5)
        var verts: [SIMD3<Float>] = [
            SIMD3(-1, t, 0), SIMD3(1, t, 0), SIMD3(-1, -t, 0), SIMD3(1, -t, 0),
            SIMD3(0, -1, t), SIMD3(0, 1, t), SIMD3(0, -1, -t), SIMD3(0, 1, -t),
            SIMD3(t, 0, -1), SIMD3(t, 0, 1), SIMD3(-t, 0, -1), SIMD3(-t, 0, 1)
        ].map { simd_normalize($0) }
        let faces: [(Int, Int, Int)] = [
            (0,11,5),(0,5,1),(0,1,7),(0,7,10),(0,10,11),
            (1,5,9),(5,11,4),(11,10,2),(10,7,6),(7,1,8),
            (3,9,4),(3,4,2),(3,2,6),(3,6,8),(3,8,9),
            (4,9,5),(2,4,11),(6,2,10),(8,6,7),(9,8,1)
        ]
        var midCache: [UInt64: Int] = [:]
        func mid(_ a: Int, _ b: Int) -> Int {
            let k = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
            if let i = midCache[k] { return i }
            let i = verts.count
            verts.append(simd_normalize(verts[a] + verts[b]))
            midCache[k] = i
            return i
        }
        var sub: [(Int, Int, Int)] = []
        for (a, b, c) in faces {
            let ab = mid(a, b), bc = mid(b, c), ca = mid(c, a)
            sub += [(a, ab, ca), (b, bc, ab), (c, ca, bc), (ab, bc, ca)]
        }
        var minD: Float = 1.0
        for (a, b, c) in sub {
            let n = simd_normalize(simd_cross(verts[b] - verts[a], verts[c] - verts[a]))
            minD = min(minD, abs(simd_dot(n, verts[a])))
        }
        let scale: Float = (1.0 / minD) * 1.015
        var pos: [Float] = []
        for (a, b, c) in sub {
            for idx in [a, b, c] {
                let v = verts[idx] * scale
                pos += [v.x, v.y, v.z]
            }
        }
        let g = Geo()
        g.attrs = ["position": Attr(buffer: gpu.buffer(pos), offset: 0, n: 3, count: pos.count / 3)]
        g.count = pos.count / 3
        return g
    }

    private lazy var fogLib3D: MTLLibrary = {
        let src = """
        #include <metal_stdlib>
        #include <simd/simd.h>
        using namespace metal;

        struct BaseFogU {
            float4x4 invVP;
            float4 cameraPos;
            float4 aimSky;
            float4 clearAir;
            float4 wordCenter;
            float4 wordAxis;
        };

        struct LampFog3DU {
            float4x4 vp;
            float4x4 invVP;
            float4 clipDiag;
            float4 clipCol3;
            float4 lamp;
            float4 cachedRay;
            float4 lampTile;
            float4 misc;
        };

        struct FogVOut {
            float4 pos [[position]];
            float3 ray;
        };

        static inline float transmittance(float meters, float skyGlow, float fogLimit) {
            return exp2((-meters) * ((0.014f + (0.005f * skyGlow)) + (5.3e-5f * meters)) * 1.44269504f)
                 * (1.0f - smoothstep(0.765f * fogLimit, fogLimit, meters));
        }

        static inline half3 streetHue(float kind) {
            if (kind < 2.5f) return half3(1.0h, 0.56h, 0.63h);
            half t = clamp(half((kind - 3.0f) * (1.0f / 9.0f)), 0.0h, 1.0h);
            return mix(half3(2.2h, 0.445h, 0.255h), half3(8.5h, 0.008h, 0.004h), t) * 0.26h;
        }

        vertex FogVOut base_fog_vs3(uint vid [[vertex_id]], constant BaseFogU& U [[buffer(0)]]) {
            const float2 ndc[3] = { {-1.0f, -1.0f}, {3.0f, -1.0f}, {-1.0f, 3.0f} };
            float2 q = ndc[vid];
            float4 wp = U.invVP * float4(q, 1.0f, 1.0f);
            return { float4(q.x, -q.y, 0.0f, 1.0f), wp.xyz / wp.w - U.cameraPos.xyz };
        }

        constant bool nearLamp [[function_constant(0)]];
        static inline float3 lamp_air(float3 r, float len, constant LampFog3DU& U, depth2d<float> winterDepth, sampler winterDepthSmplr) {
            float3 rel = U.cachedRay.xyz;
            float along = dot(rel, r);
            float3 h = rel - r * along;
            float h2 = dot(h, h);
            if ((h2 >= 169.0f) | (along < -13.0f) | (along > len + 13.0f)) return float3(0.0f);
            float span = sqrt(169.0f - h2);
            float start = fast::max(-along, -span);
            float finish = fast::min(span, len - along);
            if (start >= finish) return float3(0.0f);
            float b = sqrt(h2 + 0.105f);
            // one arc tangent for the whole arc; its twelfth is small enough for a short tangent series
            float spanAng = atan2(b * (finish - start), b * b + start * finish);
            float e = spanAng * (1.0f / 12.0f), e2 = e * e;
            float hs = e * (1.0f + e2 * (0.33333333f + e2 * (0.13333333f + e2 * 0.05396825f)));
            float tlo = start / b;
            float t = (tlo + hs) / (1.0f - tlo * hs);
            float dt = 2.0f * hs / (1.0f - hs * hs);
            float3 p = U.lamp.xyz - h;
            float4 qp = U.clipCol3 + U.clipDiag * p.xzyy;
            float4 qv = U.clipDiag * r.xzyy;
            float4 rect = U.lampTile;
            float integral = 0.0f;
            for (int k = 0; k < 6; k++) {
                float z = b * t;
                t = (t + dt) / (1.0f - t * dt);
                float len2 = h2 + z * z;
                float inv = rsqrt(len2 + 0.01f);
                half cone = smoothstep(-0.12h, 0.73h, half((h.y - r.y * z) * inv));
                half phase = 1.0h / (1.13h + half((0.62f * z) * inv));
                half falloff = 1.0h - smoothstep(20.0h, 169.0h, half(len2));
                half lit = 1.0h;
                float4 q = qp + qv * z;
                if ((q.w > 0.3f) & (fast::max(abs(q.x), abs(q.y)) < q.w)) {
                    float invW = 1.0f / q.w;
                    float3 ndc = q.xyz * invW;
                    float2 uv = rect.xy + fast::clamp(float2(0.5f) + ndc.xy * 0.5f, float2(0.004f), float2(0.996f)) * rect.zw;
                    half vis = half(winterDepth.sample_compare(winterDepthSmplr, uv, ndc.z * 0.5f + 0.4998f));
                    lit = mix(vis, 1.0h, smoothstep(0.84h, 1.0h, half(fast::max(abs(ndc.x), abs(ndc.y)))));
                }
                integral += float(((lit * falloff) * phase) * (0.4h + 0.87h * cone));
            }
            float airTime = U.misc.x;
            float density = (1.0f + 0.115f * sin(dot(p, float3(0.71f, 0.91f, 0.31f)) - 0.55f * airTime))
                          + 0.07f * sin(dot(p, float3(-1.30f, 1.08f, 0.63f)) - 0.33f * airTime);
            half3 tint = (U.lamp.w > 1.5f)
                ? streetHue(U.lamp.w) * 1.34h
                : mix(half3(0.86h, 0.917h, 1.0h), half3(1.54h, 0.67h, 0.193h), half(U.lamp.w));
            return float3(tint) * (((((0.155f * density) * integral) * spanAng) / (b * 6.0f)) * U.cachedRay.w);
        }
        fragment float4 base_fog_fs3(FogVOut in [[stage_in]],
                                     float4 c [[color(0)]],
                                     float len [[color(1)]],
                                     constant BaseFogU& U [[buffer(0)]],
                                     constant LampFog3DU& N [[buffer(1), function_constant(nearLamp)]],
                                     depth2d<float> winterDepth [[texture(0), function_constant(nearLamp)]],
                                     sampler winterDepthSmplr [[sampler(0), function_constant(nearLamp)]]) {
            if (len <= 0.0f) discard_fragment();
            float3 r = fast::normalize(in.ray);
            float scatter = fast::max(0.0f, dot(U.aimSky.xyz, r));
            float3 haze = (float3(0.028f, 0.026f, 0.023f) * powr(scatter, 34.0f)) * (1.0f - exp2((-len) * (0.044f * 1.44269504f)));
            if (U.wordCenter.w > 0.0f) {
                float3 rel = U.wordCenter.xyz - U.cameraPos.xyz;
                float along = dot(rel, r);
                if (along >= -12.0f && along <= len + 14.0f) {
                    float3 h = rel - r * along;
                    float h2 = dot(h, h);
                    if (h2 <= 440.0f) {
                        float l = U.wordAxis.w;
                        float x = dot(h, U.wordAxis.xyz);
                        float off = fast::max(0.0f, h2 - x * x);
                        float peak = exp(-0.5f * ((off / 1.26f) + ((x * x) / (0.72f + (0.43f * l * l)))));
                        float halo = exp(-0.5f * ((off / 12.0f) + ((x * x) / (13.0f + (0.80f * l * l)))));
                        float nearAir = smoothstep(-1.0f, 1.0f, along * 0.46f);
                        float farAir = smoothstep(-1.0f, 1.0f, (len - along) * 0.46f);
                        float mist = smoothstep(-1.0f, 1.0f, along * 0.14f) * smoothstep(-1.0f, 1.0f, (len - along) * 0.14f);
                        float3 a = h + (r * along) * 0.027f;
                        float pattern = (1.0f + 0.117f * sin(dot(a, float3(0.69f, 0.77f, -0.32f)) - 0.34f * U.clearAir.y))
                                      + 0.059f * sin(dot(a, float3(0.27f, -1.34f, 0.90f)) + 0.46f * U.clearAir.y);
                        float depth = transmittance(fast::max(0.0f, length(rel) - 3.0f), U.aimSky.w, U.cameraPos.w);
                        float core = (peak * nearAir * farAir) * (0.28f + 0.28f * smoothstep(24.0f, 66.0f, along));
                        haze += ((float3(1.0f, 0.012f, 0.024f) * U.wordCenter.w) * depth * pattern) * (core + 0.123f * halo * mist);
                    }
                }
            }
            float through = transmittance(len, U.aimSky.w, U.cameraPos.w);
            float low = 1.0f - smoothstep(-0.035f, 0.225f, r.y);
            float3 air = float3(0.0002f, 0.00029f, 0.00044f) + float3(0.00155f, 0.00185f, 0.00215f) * (U.clearAir.x * low);
            // the lamp overhead fills the view: adding it here saves a second full-screen blend
            if (nearLamp) haze += lamp_air(r, len, N, winterDepth, winterDepthSmplr);
            return float4(((c.xyz * through) + haze) + (air * (1.0f - through)), 1.0f);
        }

        vertex FogVOut lamp_sphere_vs(const device packed_float3* p [[buffer(0)]], constant LampFog3DU& U [[buffer(1)]], uint vid [[vertex_id]]) {
            float3 wp = U.lamp.xyz + float3(p[vid]) * U.misc.y;
            float4 c = U.vp * float4(wp, 1.0f);
            c.z = (c.z + c.w) * 0.5f;
            c.y = -c.y;
            float3 cam = U.lamp.xyz - U.cachedRay.xyz;
            return { c, wp - cam };
        }

        vertex FogVOut lamp_full_vs(uint vid [[vertex_id]], constant LampFog3DU& U [[buffer(1)]]) {
            const float2 ndc[3] = { {-1.0f, -1.0f}, {3.0f, -1.0f}, {-1.0f, 3.0f} };
            float2 q = ndc[vid];
            float4 wp = U.invVP * float4(q, 1.0f, 1.0f);
            float3 cam = U.lamp.xyz - U.cachedRay.xyz;
            return { float4(q.x, -q.y, 0.0f, 1.0f), wp.xyz / wp.w - cam };
        }

        fragment float4 lamp_fog_fs3(FogVOut in [[stage_in]],
                                     float len [[color(1)]],
                                     constant LampFog3DU& U [[buffer(1)]],
                                     depth2d<float> winterDepth [[texture(0)]],
                                     sampler winterDepthSmplr [[sampler(0)]]) {
            if (len <= 0.0f) discard_fragment();
            return float4(lamp_air(fast::normalize(in.ray), len, U, winterDepth, winterDepthSmplr), 0.0f);
        }
        """
        return try! gpu.device.makeLibrary(source: src, options: nil)
    }()

    private lazy var baseFogPipe3D = makeBaseFog(nearLamp: false)
    private lazy var baseFogLampPipe3D = makeBaseFog(nearLamp: true)
    private func makeBaseFog(nearLamp: Bool) -> MTLRenderPipelineState {
        var on = nearLamp; let k = MTLFunctionConstantValues(); k.setConstantValue(&on, type: .bool, index: 0)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = fogLib3D.makeFunction(name: "base_fog_vs3")
        d.fragmentFunction = try! fogLib3D.makeFunction(name: "base_fog_fs3", constantValues: k)
        d.colorAttachments[0].pixelFormat = FrameRenderer.hdr
        d.colorAttachments[1].pixelFormat = .r32Float
        d.colorAttachments[1].writeMask = []
        d.depthAttachmentPixelFormat = .depth32Float
        return try! gpu.device.makeRenderPipelineState(descriptor: d)
    }
    private lazy var lampSpherePipe: MTLRenderPipelineState = {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = fogLib3D.makeFunction(name: "lamp_sphere_vs")
        d.fragmentFunction = fogLib3D.makeFunction(name: "lamp_fog_fs3")
        let c0 = d.colorAttachments[0]!
        c0.pixelFormat = FrameRenderer.hdr
        c0.isBlendingEnabled = true
        c0.sourceRGBBlendFactor = .one; c0.destinationRGBBlendFactor = .one
        c0.rgbBlendOperation = .add
        c0.writeMask = [.red, .green, .blue]
        d.colorAttachments[1].pixelFormat = .r32Float
        d.colorAttachments[1].writeMask = []
        d.depthAttachmentPixelFormat = .depth32Float
        return try! gpu.device.makeRenderPipelineState(descriptor: d)
    }()
    private lazy var lampFullPipe: MTLRenderPipelineState = {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = fogLib3D.makeFunction(name: "lamp_full_vs")
        d.fragmentFunction = fogLib3D.makeFunction(name: "lamp_fog_fs3")
        let c0 = d.colorAttachments[0]!
        c0.pixelFormat = FrameRenderer.hdr
        c0.isBlendingEnabled = true
        c0.sourceRGBBlendFactor = .one; c0.destinationRGBBlendFactor = .one
        c0.rgbBlendOperation = .add
        c0.writeMask = [.red, .green, .blue]
        d.colorAttachments[1].pixelFormat = .r32Float
        d.colorAttachments[1].writeMask = []
        d.depthAttachmentPixelFormat = .depth32Float
        return try! gpu.device.makeRenderPipelineState(descriptor: d)
    }()
    private func drawDeferredFog3D(_ p: Pass) {
        struct BaseFogU {
            var invVP: simd_float4x4
            var cameraPos: SIMD4<Float>
            var aimSky: SIMD4<Float>
            var clearAir: SIMD4<Float>
            var wordCenter: SIMD4<Float>
            var wordAxis: SIMD4<Float>
        }
        struct LampFog3DU {
            var vp: simd_float4x4
            var invVP: simd_float4x4
            var clipDiag: SIMD4<Float>
            var clipCol3: SIMD4<Float>
            var lamp: SIMD4<Float>
            var cachedRay: SIMD4<Float>
            var lampTile: SIMD4<Float>
            var misc: SIMD4<Float>
        }
        let vp = simd_float4x4(p.camera.viewProjection)
        let invVP = simd_float4x4(p.camera.viewProjection.inverse)
        let eye = p.camera.world.position
        let aim = L["aim"]!.d3
        let wc = L["wordCenter"]!.d4(), wa = L["wordAxis"]!.d4()
        var bu = BaseFogU(
            invVP: invVP,
            cameraPos: SIMD4<Float>(Float(eye.x), Float(eye.y), Float(eye.z), Float(L["fogLimit"]!.x)),
            aimSky: SIMD4<Float>(Float(aim.x), Float(aim.y), Float(aim.z), Float(L["skyGlow"]!.x)),
            clearAir: SIMD4<Float>(Float(L["clearing"]!.x), Float(L["airTime"]!.x), 0, 0),
            wordCenter: SIMD4<Float>(Float(wc.x), Float(wc.y), Float(wc.z), Float(wc.w)),
            wordAxis: SIMD4<Float>(Float(wa.x), Float(wa.y), Float(wa.z), Float(wa.w))
        )
        let lamps = L["lamps"]!, rays = L["cachedRay"]!, clips = L["lampClips"]!, tilesU = L["lampTiles"]!
        let airTime = Float(L["airTime"]!.x)
        let fr = Frustum(p.camera.viewProjection)
        var boundTex = false, baseDone = false
        func drawBase(_ pipe: MTLRenderPipelineState) {
            baseDone = true
            p.enc.setRenderPipelineState(pipe)
            p.enc.setDepthStencilState(gpu.depthState(test: false, write: false))
            p.enc.setCullMode(.none)
            p.enc.setVertexBytes(&bu, length: MemoryLayout<BaseFogU>.size, index: 0)
            p.enc.setFragmentBytes(&bu, length: MemoryLayout<BaseFogU>.size, index: 0)
            p.enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            gpu.draws += 1
        }
        for i in 0..<6 {
            let ray = rays.d4(i)
            if ray.w <= 0 { continue }
            let lp = lamps.d4(i)
            let center = D3(lp.x, lp.y, lp.z)
            if !fr.contains(center, 13.5) { continue }
            if !boundTex {
                p.enc.setFragmentTexture(atlas.mtl, index: 0)
                p.enc.setFragmentSamplerState(atlas.sampler, index: 0)
                boundTex = true
            }
            let off = i * 16, cf = clips.f
            let clipDiag = SIMD4<Float>(cf[off + 0], cf[off + 9], cf[off + 6], cf[off + 7])
            let clipCol3 = SIMD4<Float>(cf[off + 12], cf[off + 13], cf[off + 14], cf[off + 15])
            let tl = tilesU.d4(i)
            let dist = simd_length(center - eye)
            var lu = LampFog3DU(
                vp: vp, invVP: invVP, clipDiag: clipDiag, clipCol3: clipCol3,
                lamp: SIMD4<Float>(Float(lp.x), Float(lp.y), Float(lp.z), Float(lp.w)),
                cachedRay: SIMD4<Float>(Float(ray.x), Float(ray.y), Float(ray.z), Float(ray.w)),
                lampTile: SIMD4<Float>(Float(tl.x), Float(tl.y), Float(tl.z), Float(tl.w)),
                misc: SIMD4<Float>(airTime, 13.05, 0, 0)
            )
            p.enc.setVertexBytes(&lu, length: MemoryLayout<LampFog3DU>.size, index: 1)
            p.enc.setFragmentBytes(&lu, length: MemoryLayout<LampFog3DU>.size, index: 1)
            if !baseDone {
                drawBase(dist <= 13.9 ? baseFogLampPipe3D : baseFogPipe3D)
                if dist <= 13.9 { continue }
            }
            if dist <= 13.9 {
                p.enc.setRenderPipelineState(lampFullPipe)
                p.enc.setDepthStencilState(gpu.depthState(test: false, write: false))
                p.enc.setCullMode(.none)
                p.enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            } else {
                p.enc.setRenderPipelineState(lampSpherePipe)
                p.enc.setDepthStencilState(gpu.depthState(test: true, write: false))
                p.enc.setCullMode(.back)
                p.enc.setFrontFacing(.clockwise)
                p.enc.setVertexBuffer(fogSphere.attrs["position"]!.buffer, offset: 0, index: 0)
                p.enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: fogSphere.count)
            }
            gpu.draws += 1
        }
        if !baseDone { drawBase(baseFogPipe3D) }
        p.resetState()
    }

    private lazy var poleFlag: GMat = { let m = poleMat.clone(); m.prog = 60; return m }()
    private func makeRim(_ i: Int) -> Geo {
        let id = tiles[i].id!, t = road.surface.tile(id), cols = RoadMesh.cols, n = (RoadMesh.span + 1) * 22
        var pos = [Float](repeating: 0, count: n * 3), nor = [Int16](repeating: 0, count: n * 4), data = [Float](repeating: 0, count: n)
        for j in 0...RoadMesh.span { for sd in 0..<2 {
            let k = 3 * ((j + 1) * cols + (sd == 1 ? cols - 1 : 0))
            for c in 0...10 {
                let at = j * 22 + sd * 11 + c
                for d in 0..<3 { pos[at * 3 + d] = t.xyz[k + d]; nor[at * 4 + d] = t.normal[k + d] }
                data[at] = Float(RoadMesh.xs[sd == 1 ? cols - 1 : 0])
            }
        } }
        let g = Geo()
        g.attrs = ["position": Attr(buffer: gpu.buffer(pos), offset: 0, n: 3, count: n), "normal": Attr(buffer: gpu.buffer(nor), offset: 0, n: 3, count: n, short4: true), "roadData": Attr(buffer: gpu.buffer(data), offset: 0, n: 1, count: n)]
        g.index = rimIndex; g.count = RoadMesh.span * 120
        return g
    }
    private static func makeRimIndex(_ gpu: GPU) -> MTLBuffer {
        var o: [UInt16] = []
        for j in 0..<RoadMesh.span { for sd in 0..<2 { for i in 0..<10 {
            let p = j * 22 + sd * 11 + i, l = sd == 1 ? p : p + 1, r = sd == 1 ? p + 1 : p
            o += [l, r, r + 22, l, r + 22, l + 22].map { UInt16($0) }
        } } }
        return gpu.buffer(o)
    }
    private static func finishFlags(_ gpu: GPU, _ road: RoadSystem) -> Geo {
        var pos: [Float] = [], nor: [Float] = [], col: [Float] = []
        func slab(_ c: D3, _ s: D3, _ rgb: D3) {
            // BoxGeometry without shared vertices: computeVertexNormals leaves the face normals
            for ax in 0..<3 { for sg in [-1.0, 1.0] {
                var n = D3(0, 0, 0); n[ax] = sg
                let u = (ax + 1) % 3, v = (ax + 2) % 3
                func P(_ a: Double, _ b: Double) -> D3 { var q = D3(0, 0, 0); q[ax] = sg * s[ax] / 2; q[u] = a * s[u] / 2; q[v] = b * s[v] / 2; return c + q }
                let q = [P(-1, -1), P(1, -1), P(1, 1), P(-1, 1)]
                for i in sg > 0 ? [0, 1, 2, 0, 2, 3] : [0, 2, 1, 0, 3, 2] { pos += [Float(q[i].x), Float(q[i].y), Float(q[i].z)]; nor += [Float(n.x), Float(n.y), Float(n.z)]; col += [Float(rgb.x), Float(rgb.y), Float(rgb.z)] }
            } }
        }
        let s = road.finishStation
        for side in [-1.0, 1.0] {
            let off = side * (road.roadSurface(s, off: side).edge + 0.32), x = road.roadX(s) + off, y = road.roadLevel(s, off: off), z = -s
            slab(D3(x, y + 0.985, z), D3(0.048, 1.97, 0.048), D3(0.29, 0.26, 0.23))
            for i in 0..<5 { for j in 0..<10 {
                let c = (i + j) % 2 == 1 ? 0.91 : 0.028
                slab(D3(x + side * (Double(i) + 0.48) * 0.128, y + 0.75 + Double(j) * 0.128, z + 0.032 * sin(Double(i) * 1.7)), D3(0.129, 0.129, 0.048), D3(c, c, c))
            } }
        }
        let g = Geo()
        g.attrs = ["position": Attr(buffer: gpu.buffer(pos), offset: 0, n: 3, count: pos.count / 3), "normal": Attr(buffer: gpu.buffer(nor), offset: 0, n: 3, count: pos.count / 3), "albedo": Attr(buffer: gpu.buffer(col), offset: 0, n: 3, count: pos.count / 3)]
        g.count = pos.count / 3
        return g
    }
}
extension simd_double4x4 { init(_ p: Pose) { self = .compose(p.p, p.q, D3(1, 1, 1)) } }
