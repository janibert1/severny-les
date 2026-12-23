import Foundation
import Metal
import simd

struct DriverCamera: Equatable { var lean = 1.0, shake = 1.0, focal = 18.0, x = 0.0, y = 0.0, forward = 0.0, pitch = 4.0 }

/// Cockpit scene: posing of every moving part, the two lamp shadow maps and all cabin passes.
final class CabinRenderer {
    let A: Assets, gpu: GPU, room: Node, cabin: Node
    static let massCentre = D3(0.326, 0.5, -0.31), axisX = -0.05
    static let mirrorArm = D3(0.35, 1.186, -0.663) - massCentre
    var seat = DriverCamera()
    var fir: FirPendulum
    let mirrorTarget: Tex
    let lights: [String: Uni]
    private let hub: Node, rim: Node, shift: Node, parkLever: Node, parkButton: Node, parkMount: Node, driverSeat: Node
    private struct Arm { let hand: Node, jacket: Node, side: Double }
    private let arms: [Arm], raisedWrist: D3
    private let needles: [Node], ecoY: Double
    private let wipers: [Node], tree: Node, firMount: Node, cords: [Node], mirror: Node
    private let doors: [(pivot: Node, k: Double, home: D3)]
    private let casters: [Node], batches: [(node: Node, parts: [Node])]
    private var staticShadowGeo: Geo?
    private var dynShadowBatches: [(geo: Geo, parts: [Node])] = []
    private var dynCasters: [(node: Node, shadowGeo: Geo, side: Int)] = []
    private let depthPlain: GMat, depthMorph: GMat, depthInst: GMat, depthBatch: GMat
    private let maps: [Tex]
    private var lampLive: [Bool]
    let lampCount: Int
    // blade blur
    private let bladeParts: [[Node]], bladeBox: [[(D3, D3)]], bladeLayer: Set<Int>
    private var sweepTargets: [Tex]
    // hand shutter
    private let shutterRoots: [(root: Node, mat: GMat, items: [(Node, Geo)])]
    private var before: [M4] = []
    private let flow: Tex
    // bonnet
    private let bonnet: Geo, bonnetMat: GMat, anchors: [D3]
    private var bonnetTex: Tex
    let U: [String: Uni]

    init(assets: Assets, sprint: Bool) {
        lampCount = sprint ? 3 : 2; lampLive = .init(repeating: false, count: 3)
        A = assets; gpu = assets.gpu; U = assets.U
        let A = assets, gpu = assets.gpu
        let nm = A.doc["named"], I = nm["interior"][0], ids = A.doc["ids"]
        room = A.node[ids["room"].i]!; cabin = A.node[ids["cabin"].i]!
        hub = A.n(I["hub"]); rim = A.n(I["rim"]); shift = A.n(I["shift"]); parkLever = A.n(I["parkLever"]); parkButton = A.n(I["parkButton"]); parkMount = A.n(I["parkMount"]); driverSeat = A.n(I["driverSeat"])
        arms = nm["arms"][0]["arms"].arr.map { Arm(hand: A.n($0["hand"]), jacket: A.n($0["jacket"]), side: $0["side"].d) }
        raisedWrist = nm["arms"][0]["raisedWrist"].d3
        func find(_ s: String) -> Node { A.node.values.first { $0.name == s }! }
        needles = ["Road speed", "Engine speed", "Fuel", "Coolant", "Econometer"].map(find); ecoY = needles[4].p.y
        wipers = I["wipers"].arr.map { A.n($0) }
        mirror = A.n(I["mirror"]); tree = find("Cedar paper \u{2022} die-cut pendant"); firMount = tree.parent!
        cords = Array(firMount.children.suffix(2))
        doors = I["doorPivots"].arr.map { (A.n($0["pivot"]), $0["k"].d, $0["home"].d3) }
        room.update(.identity)
        fir = FirPendulum(mount: firMount.world.position - Self.massCentre)
        // render targets
        mirrorTarget = A.tex[3]!; mirrorTarget.mtl = gpu.target(640, 208, .rgba16Float).mtl
        // depth
        maps = (0..<(sprint ? 3 : 2)).map { let n = $0 < 2 ? 1024 : 768; return gpu.target(n, n, .depth32Float, compare: true) }
        depthPlain = GMat(id: -10, prog: 15, uniforms: [:]); depthMorph = GMat(id: -11, prog: 16, uniforms: [:]); depthInst = GMat(id: -12, prog: 18, uniforms: [:]); depthBatch = GMat(id: -13, prog: 19, uniforms: [:])
        let bs = A.doc["batches"].arr
        batches = bs.map { (A.node[$0["node"].i]!, $0["parts"].arr.map { A.node[$0.i]! }) }
        let batchIDs = Set(batches.map { $0.node.id }), parts = Set(batches.flatMap { $0.parts.map { $0.id } })
        var cs: [Node] = []
        cabin.each { n in if n.geo != nil, n.cast || parts.contains(n.id), !parts.contains(n.id), !batchIDs.contains(n.id) { cs.append(n) } }
        casters = cs
        var l: [String: Uni] = [:]
        for i in 0..<(sprint ? 3 : 2) {
            l["directionalLights[\(i)].direction"] = Uni([0, 0, 0]); l["directionalLights[\(i)].color"] = Uni([0, 0, 0])
            let s = "directionalLightShadows[\(i)]."
            l[s + "shadowIntensity"] = Uni(1); l[s + "shadowBias"] = Uni(-15e-5); l[s + "shadowNormalBias"] = Uni(15e-4); l[s + "shadowRadius"] = Uni(2); l[s + "shadowMapSize"] = Uni(i < 2 ? [1024, 1024] : [768, 768])
        }
        l["directionalShadowMatrix"] = Uni([Float](repeating: 0, count: 48))
        let sm = Uni(); sm.texs = maps; l["directionalShadowMap"] = sm
        l["ambientLightColor"] = Uni([0, 0, 0])
        lights = l
        // wiper blur
        let bp = wipers.map { w -> [Node] in var o: [Node] = []; w.each { if $0.geo != nil { o.append($0) } }; return o }
        bladeParts = bp; bladeLayer = Set(bp.flatMap { $0.map { $0.id } })
        func box(_ g: Geo) -> (D3, D3) {
            let a = g.attrs["position"]!, q = (a.buffer.contents() + a.offset).assumingMemoryBound(to: Float.self)
            var lo = D3(repeating: .infinity), hi = -lo
            for v in 0..<a.count { let p = D3(Double(q[v * a.n]), Double(q[v * a.n + 1]), Double(q[v * a.n + 2])); lo = simd_min(lo, p); hi = simd_max(hi, p) }
            return (lo, hi)
        }
        bladeBox = bp.map { $0.map { box($0.geo!) } }
        sweepTargets = [A.tex[9]!, A.tex[10]!]
        // driver shutter: the simplified rim torus is generated here, everything else reuses the visible meshes
        flow = A.tex[11]!; flow.mtl = gpu.target(640, 360, .rgba16Float, mips: true).mtl
        let torus = Self.torus(gpu, 0.178, 0.018, 10, 84)
        let trim = ["Trim", "seams", "stitches", "bezel", "reveal", "recess"]
        let roots = [rim] + arms.flatMap { [$0.hand, $0.jacket] } + [parkLever, shift]
        shutterRoots = roots.enumerated().map { i, r in
            var items: [(Node, Geo)] = []
            r.each { n in
                guard let g = n.geo else { return }
                if i == 0 && trim.contains(where: { n.name.range(of: $0, options: .caseInsensitive) != nil }) { return }
                items.append((n, n.name == "Hand-finished rim" ? torus : g))
            }
            return (r, GMat(id: -20 - i, prog: 47, uniforms: ["past": Uni([Float](repeating: 0, count: 16))]), items)
        }
        // bonnet
        let bn = A.n(nm["bonnet"][0]["mesh"]); bonnet = bn.geo!; bonnetMat = bn.mats[0]; bonnetTex = A.tex[6]!
        let pa = bonnet.attrs["position"]!, q = (pa.buffer.contents() + pa.offset).assumingMemoryBound(to: Float.self)
        var an: [D3] = []
        for i in stride(from: 0, through: 256, by: 8) { for j in [0, 4, 12, 24, 32, 44, 50, 56] { let k = (i * 57 + j) * pa.n; an.append(D3(Double(q[k]), Double(q[k + 1]), Double(q[k + 2]))) } }
        anchors = an
        fir.reset(); swingPose()
        buildShadowMeshes()
        prepareDynamicPipelines()
    }

    /// Pre-warm 1x MSAA wiper-blur and driver-shutter pipelines on the loading queue to avoid first-wipe/first-steer hitches.
    private func prepareDynamicPipelines() {
        for parts in bladeParts {
            for n in parts {
                let m = n.mats[0], g = n.geo!
                let p = (lampCount == 3 ? gpu.programs[m.prog + 100] : nil) ?? gpu.programs[m.prog]
                if let p {
                    _ = gpu.pipeline(p, g, blend: m.blendKey, colorWrite: m.colorWrite,
                                     color: FrameRenderer.hdr, depth: .depth32Float, depthOnly: false, samples: 1)
                }
            }
        }
        for r in shutterRoots {
            for (_, g) in r.items {
                if let p = gpu.programs[g.morph != nil ? 48 : 47] {
                    _ = gpu.pipeline(p, g, blend: r.mat.blendKey, colorWrite: r.mat.colorWrite,
                                     color: FrameRenderer.hdr, depth: .depth32Float, depthOnly: false, samples: 1)
                }
            }
        }
    }

    /// Consolidate static shadow geometry into one position-deduplicated, vertex-cache-optimized mesh
    /// and position-deduplicate dynamic non-morph shadow casters (e.g. exterior mirror snow).
    private func buildShadowMeshes() {
        var dynIDs: Set<Int> = []
        func mark(_ n: Node) { dynIDs.insert(n.id); for c in n.children { mark(c) } }
        for n in [hub, rim, shift, parkLever, parkButton, parkMount, driverSeat, mirror, firMount] { mark(n) }
        for a in arms { mark(a.hand); mark(a.jacket) }
        for w in wipers { mark(w) }
        for d in doors { mark(d.pivot) }
        for n in needles { mark(n) }
        for id in bladeLayer { dynIDs.insert(id) }

        func readIndices(_ g: Geo) -> [UInt32] {
            if let ib = g.index {
                let ptr = ib.contents() + g.indexOffset
                if g.index32 {
                    let p = ptr.assumingMemoryBound(to: UInt32.self)
                    return (g.start..<(g.start + g.count)).map { p[$0] }
                } else {
                    let p = ptr.assumingMemoryBound(to: UInt16.self)
                    return (g.start..<(g.start + g.count)).map { UInt32(p[$0]) }
                }
            }
            return (g.start..<(g.start + g.count)).map { UInt32($0) }
        }

        struct PosKey: Hashable { let x, y, z: UInt32 }
        var sPosMap: [PosKey: UInt32] = [:], sPos: [Float] = [], sIdx: [UInt32] = []
        func addPos(_ pt: SIMD3<Float>) -> UInt32 {
            let pk = PosKey(x: pt.x.bitPattern, y: pt.y.bitPattern, z: pt.z.bitPattern)
            if let e = sPosMap[pk] { return e }
            let id = UInt32(sPos.count / 3)
            sPosMap[pk] = id; sPos.append(pt.x); sPos.append(pt.y); sPos.append(pt.z)
            return id
        }
        func addTri(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, flip: Bool) {
            let i0 = addPos(a), i1 = addPos(b), i2 = addPos(c)
            if flip { sIdx.append(i0); sIdx.append(i2); sIdx.append(i1) }
            else { sIdx.append(i0); sIdx.append(i1); sIdx.append(i2) }
        }

        for b in batches {
            let g = b.node.geo!
            let pa = g.attrs["position"]!, ca = g.attrs["cabinPart"]!
            let pp = (pa.buffer.contents() + pa.offset).assumingMemoryBound(to: Float.self)
            let cp = (ca.buffer.contents() + ca.offset).assumingMemoryBound(to: Float.self)
            let ix = readIndices(g)
            let partIsDyn = b.parts.map { dynIDs.contains($0.id) }
            if !partIsDyn.contains(true) {
                for t in stride(from: 0, to: ix.count, by: 3) {
                    let i0 = Int(ix[t]), i1 = Int(ix[t + 1]), i2 = Int(ix[t + 2])
                    let M = b.parts[Int(cp[i0].rounded())].world, flip = simd_determinant(M.upper) < 0
                    let v0 = SIMD3<Float>(M.point(D3(Double(pp[i0 * 3]), Double(pp[i0 * 3 + 1]), Double(pp[i0 * 3 + 2]))))
                    let v1 = SIMD3<Float>(M.point(D3(Double(pp[i1 * 3]), Double(pp[i1 * 3 + 1]), Double(pp[i1 * 3 + 2]))))
                    let v2 = SIMD3<Float>(M.point(D3(Double(pp[i2 * 3]), Double(pp[i2 * 3 + 1]), Double(pp[i2 * 3 + 2]))))
                    addTri(v0, v1, v2, flip: flip)
                }
            } else {
                var dIdx: [UInt32] = []
                for t in stride(from: 0, to: ix.count, by: 3) {
                    let i0 = Int(ix[t]), i1 = Int(ix[t + 1]), i2 = Int(ix[t + 2])
                    let pi = Int(cp[i0].rounded())
                    if partIsDyn[pi] {
                        dIdx.append(ix[t]); dIdx.append(ix[t + 1]); dIdx.append(ix[t + 2])
                    } else {
                        let M = b.parts[pi].world, flip = simd_determinant(M.upper) < 0
                        let v0 = SIMD3<Float>(M.point(D3(Double(pp[i0 * 3]), Double(pp[i0 * 3 + 1]), Double(pp[i0 * 3 + 2]))))
                        let v1 = SIMD3<Float>(M.point(D3(Double(pp[i1 * 3]), Double(pp[i1 * 3 + 1]), Double(pp[i1 * 3 + 2]))))
                        let v2 = SIMD3<Float>(M.point(D3(Double(pp[i2 * 3]), Double(pp[i2 * 3 + 1]), Double(pp[i2 * 3 + 2]))))
                        addTri(v0, v1, v2, flip: flip)
                    }
                }
                if !dIdx.isEmpty {
                    let optD = optimizeIndexBuffer(dIdx, vertexCount: pa.count)
                    let ng = Geo(sharing: g)
                    ng.index = gpu.buffer(optD.map { UInt16($0) }); ng.indexOffset = 0; ng.index32 = false; ng.start = 0; ng.count = optD.count
                    dynShadowBatches.append((geo: ng, parts: b.parts))
                }
            }
        }

        for n in casters {
            let m = n.mats[0], sd = m.side == 0 ? 1 : m.side == 1 ? 0 : 2, g = n.geo!
            let isStatic = !dynIDs.contains(n.id) && g.morph == nil && g.attrs["instanceMatrix_0"] == nil && sd == 1
            if isStatic {
                let pa = g.attrs["position"]!
                let pp = (pa.buffer.contents() + pa.offset).assumingMemoryBound(to: Float.self)
                let ix = readIndices(g), M = n.world, flip = simd_determinant(M.upper) < 0
                for t in stride(from: 0, to: ix.count, by: 3) {
                    let i0 = Int(ix[t]), i1 = Int(ix[t + 1]), i2 = Int(ix[t + 2])
                    let v0 = SIMD3<Float>(M.point(D3(Double(pp[i0 * 3]), Double(pp[i0 * 3 + 1]), Double(pp[i0 * 3 + 2]))))
                    let v1 = SIMD3<Float>(M.point(D3(Double(pp[i1 * 3]), Double(pp[i1 * 3 + 1]), Double(pp[i1 * 3 + 2]))))
                    let v2 = SIMD3<Float>(M.point(D3(Double(pp[i2 * 3]), Double(pp[i2 * 3 + 1]), Double(pp[i2 * 3 + 2]))))
                    addTri(v0, v1, v2, flip: flip)
                }
            } else if g.morph == nil && g.attrs["instanceMatrix_0"] == nil {
                let pa = g.attrs["position"]!
                let pp = (pa.buffer.contents() + pa.offset).assumingMemoryBound(to: Float.self)
                let ix = readIndices(g)
                var lm: [PosKey: UInt32] = [:], lp: [Float] = [], li: [UInt32] = []
                for idx in ix {
                    let k = Int(idx), x = pp[k * 3], y = pp[k * 3 + 1], z = pp[k * 3 + 2]
                    let pk = PosKey(x: x.bitPattern, y: y.bitPattern, z: z.bitPattern)
                    if let e = lm[pk] { li.append(e) }
                    else { let id = UInt32(lp.count / 3); lm[pk] = id; lp.append(x); lp.append(y); lp.append(z); li.append(id) }
                }
                let optI = optimizeIndexBuffer(li, vertexCount: lp.count / 3)
                let ng = Geo()
                ng.attrs = ["position": Attr(buffer: gpu.buffer(lp), offset: 0, n: 3, count: lp.count / 3)]
                if lp.count / 3 <= 65535 { ng.index = gpu.buffer(optI.map { UInt16($0) }); ng.index32 = false }
                else { ng.index = gpu.buffer(optI); ng.index32 = true }
                ng.count = optI.count
                dynCasters.append((node: n, shadowGeo: ng, side: sd))
            } else {
                dynCasters.append((node: n, shadowGeo: g, side: sd))
            }
        }

        if !sIdx.isEmpty {
            let vc = sPos.count / 3
            let optS = optimizeIndexBuffer(sIdx, vertexCount: vc)
            let sg = Geo()
            sg.attrs = ["position": Attr(buffer: gpu.buffer(sPos), offset: 0, n: 3, count: vc)]
            if vc <= 65535 { sg.index = gpu.buffer(optS.map { UInt16($0) }); sg.index32 = false }
            else { sg.index = gpu.buffer(optS); sg.index32 = true }
            sg.count = optS.count
            staticShadowGeo = sg
        }
    }

    private static func torus(_ gpu: GPU, _ R: Double, _ r: Double, _ rs: Int, _ ts: Int) -> Geo {
        var p: [Float] = [], ix: [UInt16] = []
        for j in 0...rs { for i in 0...ts { let u = Double(i) / Double(ts) * 2 * .pi, v = Double(j) / Double(rs) * 2 * .pi; p += [Float((R + r * cos(v)) * cos(u)), Float((R + r * cos(v)) * sin(u)), Float(r * sin(v))] } }
        for j in 1...rs { for i in 1...ts { let a = (ts + 1) * j + i - 1, b = (ts + 1) * (j - 1) + i - 1, c = b + 1, d = a + 1; ix += [a, b, d, b, c, d].map { UInt16($0) } } }
        let g = Geo(); g.attrs = ["position": Attr(buffer: gpu.buffer(p), offset: 0, n: 3, count: p.count / 3)]; g.index = gpu.buffer(ix); g.count = ix.count
        return g
    }

    // MARK: posing
    func setMirrors(cm: Double, percent: Double) {
        let rise = cm * 0.01
        for d in doors { d.pivot.p = D3(d.home.x - d.k * (0.039 / 0.241) * rise, d.home.y + rise, d.home.z + 0.268 / 0.241 * rise); d.pivot.s = D3(repeating: percent * 0.01) }
    }
    private func gateX(_ g: Int) -> Double { g == 1 || g == 2 ? -0.028 : g == 5 || g == -1 ? 0.028 : 0 }
    private func gateZ(_ g: Int) -> Double { g == 0 ? 0 : g == 1 || g == 3 || g == 5 ? -0.023 : 0.023 }
    func pose(_ st: Motion) {
        driverSeat.p = D3(Self.axisX, 0.01 * seat.y, -0.01 * seat.forward)
        let pr = st.shift, from = pr >= 0 ? st.fromGear : st.gear, to = pr >= 0 ? st.nextGear : st.gear
        func ss(_ x: Double, _ a: Double, _ b: Double) -> Double { smoothEdge(a, b, x) }
        let dx = gateX(from) + (gateX(to) - gateX(from)) * ss(pr, 0.446, 0.554)
        let dz = gateZ(from) * (1 - ss(pr, 0.33, 0.447)) + gateZ(to) * ss(pr, 0.553, 0.67)
        shift.p = D3(0.32 + dx, 0.662 - (dx * dx + dz * dz) / 0.3, -0.385 + dz)
        shift.q = DQ(euler: D3(atan2(dz, 0.15), 0, -atan2(dx, 0.15)))
        let lever = 0.229 + 0.623 * st.hbLift
        parkLever.q = DQ(axis: D3(1, 0, 0), lever)
        parkButton.p.z = -0.319 + 6e-3 * st.hbReach
        let target = parkLever.q.act(D3(0, 1e-3, -0.251)) + parkMount.p
        rim.q = DQ(axis: D3(0, 0, 1), CarState.rimFromGrip(st.angle))
        moveHands(pr, st.angle, shift.p, st, target, lever)
    }
    private func moveHands(_ progress: Double, _ angle: Double, _ knob: D3, _ st: Motion, _ handle: D3, _ leverAngle: Double) {
        let motion = st.gripMotion, reach = st.hbReach, axis = D3(0, 0, 1)
        let gearQ = DQ(euler: D3(-1.22, 0.04, 0.18), .yxz), leverQ = DQ(euler: D3(leverAngle - .pi * 0.5, -0.33, 0.06))
        let change = smoothEdge(0, 0.33, progress) * (1 - smoothEdge(0.67, 1, progress))
        func slerp(_ a: DQ, _ b: DQ, _ t: Double) -> DQ { t <= 0 ? a : t >= 1 ? b : simd_slerp(a, b, t) }
        for arm in arms {
            let side = arm.side, hand = arm.hand, jacket = arm.jacket
            let g = CarState.gripPose(angle, side: side, motion: motion)
            let oneHand = side < 0 ? smoothEdge(0, 1, st.leftHold) : 0
            let turn = g.pitch + (st.leftGrip - g.pitch) * oneHand, release = g.release * (1 - oneHand), theta = turn * side
            let sh = side > 0 ? change : 0, flight = 4 * sh * (1 - sh), reachR = side > 0 ? reach : 0, pass = 4 * reachR * (1 - reachR)
            let grip = 0.178 + 0.022 * release
            var p = hub.q.act(D3(side * grip * cos(theta), side * grip * sin(theta), 0.044 * release)) + hub.p
            var q = hub.q * DQ(axis: axis, theta)
            if sh > 0 { p += (knob + D3(0, 0.021, 0) - p) * sh; p += D3(0.014, 0.032, 0.058) * flight; q = slerp(q, gearQ, sh) }
            if reachR > 0 { p += (handle - p) * reachR; p += D3(0.048, 0.045, 0.049) * pass; q = slerp(q, leverQ, reachR) }
            let sa = -side * angle
            let feed = angle * side < 0 ? 0.17 * motion * smoothEdge(0.6, 1.2, sa) * (1 - smoothEdge(2.24, 2.8, sa)) * (1 - oneHand) : 0
            let open = min(1, ((0.89 * release + feed) * (1 - sh) + 0.94 * flight + 0.13 * sh) * (1 - reachR) + 0.91 * pass)
            let flex = smoothEdge(0.13, 1.71, turn) * (1 - sh) * (1 - reachR)
            hand.influences = [Float(open), Float(flex)]
            hand.p = p; hand.q = q
            var w = D3(1e-3, -0.06, 0.095); w += (raisedWrist - w) * flex; w.x *= side
            w = q.act(w) + p
            let shoulder = D3(hub.p.x + side * 0.215, 0.868 + 0.01 * seat.y, 0.035 - 0.01 * seat.forward)
            var delta = shoulder - w
            let d = max(0.012, simd_length(delta)), lower = 0.296, upper = 0.309, along = (d * d + lower * lower - upper * upper) / (2 * d), bend = max(2e-4, lower * lower - along * along).squareRoot()
            delta /= d
            let tucked = smoothEdge(0, 9, seat.forward) * (0.46 + 0.54 * smoothEdge(-3, 7, seat.y))
            var hinge = D3(side < 0 ? -0.165 + 0.065 * tucked : 0.28, -1, 0.19)
            hinge = simd_normalize(hinge - delta * simd_dot(hinge, delta))
            let dir = simd_normalize(delta * along + hinge * bend)
            jacket.p = w - dir * 9e-3; jacket.q = DQ(unit: axis, to: dir)
        }
    }
    func swingPose() {
        let inv = mirror.q.conjugate
        tree.p = inv.act(fir.link) * FirPendulum.L; tree.q = inv * fir.bodyQ
        for j in 0..<2 {
            let side = j == 1 ? 1.0 : -1.0, front = D3(side * 325e-5, -68e-5, 0), rear = tree.q.act(D3(side * 48e-5, 54e-5, side * 144e-5)) + tree.p, wire = rear - front, len = simd_length(wire)
            cords[j].s.y = len; cords[j].p = (front + rear) * 0.5; cords[j].q = DQ(unit: D3(0, 1, 0), to: wire / len)
        }
    }
    private func gauges(_ t: Double, _ kmh: Double, _ rpm: Double) {
        let deg = Double.pi / 180, z = D3(0, 0, 1)
        let a = [131 - 262 * min(1, max(0, kmh / 240)), 111 - 221 * min(1, max(0, rpm / 7e3)), 43 + 0.46 * sin(t * 1.7), 3.25 + 0.4 * cos(t * 0.42), 180 + 52 * max(-1, min(1, (rpm - 4450) / 2510)) + 4 * sin(2.7 * t)]
        for i in 0..<5 { needles[i].q = DQ(axis: z, a[i] * deg) }
    }
    private(set) var shell = DQ.one
    func update(_ st: Motion, lamps: [D4], phase: Double, colour: (Double) -> D3) {
        pose(st); swingPose(); gauges(st.t, st.speed * 3.6, st.rpm)
        for i in 0..<2 { wipers[i].q = DQ(axis: D3(0, 0, 1), Wiper.rest + Wiper.blades[i].sweep * phase) }
        shell = DQ(euler: D3(st.roadPitch + st.bodyPitch, -st.body, st.roadRoll + st.bodyRoll), .yxz)
        room.update(.identity)
        for i in 0..<lampCount {
            let lp = lamps[i]; lampLive[i] = false; lightColour[i] = D3(0, 0, 0)
            if lp.w < 0 { continue }
            let local = shell.conjugate.act(D3(lp.x - st.x, lp.y - 1 - st.roadY, lp.z + st.s)), d = simd_length(local)
            lightDir[i] = local / d
            let k = 312 / (d * d + 6) * (1 - smoothEdge(23, 37, d))
            lightColour[i] = colour(lp.w) * k; lampLive[i] = k > 0
        }
    }
    private var lightDir = [D3](repeating: D3(0, 1, 0), count: 3), lightColour = [D3](repeating: D3(0, 0, 0), count: 3)

    // MARK: passes
    func drawShadows(_ cb: MTLCommandBuffer) {
        let target = D3(0.13, 0.852, -0.52)
        for i in 0..<lampCount where lampLive[i] {
            var c = Camera(); c.orthographic = true; c.projection = .ortho(-1.32, 1.32, 1.25, -1.25, 0.1, 16)
            let e = target + lightDir[i] * 5, r = M4.lookAt(eye: e, target: target, up: D3(0, 1, 0))
            c.world = M4(columns: (D4(r.columns.0, 0), D4(r.columns.1, 0), D4(r.columns.2, 0), D4(e, 1)))
            let p = Pass(gpu, cb, camera: c, color: nil, depth: maps[i].mtl, storeDepth: true, label: "cabin shadow")
            if let sg = staticShadowGeo { p.draw(depthPlain, sg, model: .identity, side: 1, depthOnly: true) }
            for b in dynShadowBatches { p.draw(depthBatch, b.geo, model: .identity, parts: b.parts.map { simd_float4x4(c.view * $0.world) }, side: 1, depthOnly: true) }
            for dc in dynCasters {
                let n = dc.node, g = dc.shadowGeo
                p.draw(g.morph != nil ? depthMorph : g.attrs["instanceMatrix_0"] != nil ? depthInst : depthPlain, g, model: n.world, influences: n.influences, side: dc.side, depthOnly: true)
            }
            p.end()
            let bias = M4(columns: (D4(0.5, 0, 0, 0), D4(0, 0.5, 0, 0), D4(0, 0, 0.5, 0), D4(0.5, 0.5, 0.5, 1)))
            lights["directionalShadowMatrix"]!.set(bias * c.viewProjection, at: i)
        }
    }
    private func setLights(_ c: Camera) {
        for i in 0..<lampCount {
            let d = c.view * D4(lightDir[i], 0)
            lights["directionalLights[\(i)].direction"]!.set(simd_normalize(D3(d.x, d.y, d.z)))
            lights["directionalLights[\(i)].color"]!.set(lightColour[i])
        }
    }
    /// cabin anti-aliasing: 0, 2 or 4 samples
    var samples = 0
    private var msColor: MTLTexture?, msDepth: MTLTexture?
    static let clearZero = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    func drawCockpit(_ cb: MTLCommandBuffer, _ cam: Camera, color: MTLTexture, depth: MTLTexture, phase: (Double) -> Double, t: Double, blur: Bool) {
        setLights(cam)
        U["sweepExposure"]!.set(0, 0)
        var step = 0.0
        if blur && phase(t) >= 1e-5 { step = phase(t + 48e-4) - phase(t - 48e-4) }
        let blurred = abs(step * Wiper.blades[0].sweep) >= 135e-5
        var ms: MTLTexture?
        if samples > 1 {
            if msColor?.width != color.width || msColor?.height != color.height || msColor?.sampleCount != samples {
                msColor = gpu.multisample(color.width, color.height, color.pixelFormat, samples); msDepth = gpu.multisample(color.width, color.height, .depth32Float, samples)
            }
            ms = msColor
        }
        let p = Pass(gpu, cb, camera: cam, color: color, depth: ms != nil ? msDepth! : depth, clear: Self.clearZero, label: "cockpit", msaa: ms)
        p.lights = lights; p.variant = lampCount == 3
        p.draw(scene: [room], skip: blurred ? { self.bladeLayer.contains($0.id) } : nil)
        p.end()
        guard blurred else { return }
        U["sweepExposure"]!.set(step * Wiper.blades[0].sweep, step * Wiper.blades[1].sweep)
        let pv = cam.viewProjection
        U["sweepProjection"]!.set(pv * wipers[0].parent!.world)
        let W = Double(color.width), H = Double(color.height)
        for i in 0..<2 {
            var x0 = Double.infinity, y0 = x0, x1 = -x0, y1 = -x0
            for (n, b) in zip(bladeParts[i], bladeBox[i]) {
                let m = pv * n.world
                for j in 0..<8 {
                    let c = m.point(D3(j & 1 != 0 ? b.1.x : b.0.x, j & 2 != 0 ? b.1.y : b.0.y, j & 4 != 0 ? b.1.z : b.0.z)), x = c.x * 0.5 + 0.5, y = c.y * 0.5 + 0.5
                    x0 = min(x, x0); x1 = max(x, x1); y0 = min(y, y0); y1 = max(y, y1)
                }
            }
            let name = i == 0 ? "sweepBoxL" : "sweepBoxR"
            if x1 < -0.035 || x0 > 1.035 || y1 < -0.06 || y0 > 1.06 { U[name]!.set(D4(0, 0, 0, 0)); continue }
            x0 = (floor(max(x0, -0.045) * W) - 4) / W; y0 = (floor(max(y0, -0.075) * H) - 4) / H
            x1 = (ceil(min(x1, 1.045) * W) + 4) / W; y1 = (ceil(min(y1, 1.075) * H) + 4) / H
            let sx = x1 - x0, sy = y1 - y0
            U[name]!.set(D4(x0, y0, sx, sy))
            let size = max(256, Int(ceil(H * 0.563 / 16)) * 16)
            if sweepDepth?.width != size || sweepTargets[i].mtl.width != size || sweepTargets[i].mtl.pixelFormat != .rgba16Float { sweepTargets[i].mtl = gpu.target(size, size, .rgba16Float).mtl; sweepDepth = gpu.transientDepth(size, size) }
            let crop = M4(columns: (D4(1 / sx, 0, 0, 0), D4(0, 1 / sy, 0, 0), D4(0, 0, 1, 0), D4((1 - 2 * x0 - sx) / sx, (1 - 2 * y0 - sy) / sy, 0, 1)))
            var c = cam; c.projection = crop * cam.projection
            let q = Pass(gpu, cb, camera: c, color: sweepTargets[i].mtl, depth: sweepDepth!, clear: Self.clearZero, label: "wiper blur")
            q.lights = lights; q.variant = lampCount == 3
            for n in bladeParts[i] { q.draw(n.mats[0], n.geo!, model: n.world, receive: n.recv) }
            q.end()
        }
    }
    private var sweepDepth: MTLTexture?
    func prepareSweepTargets(height: Int) {
        let size = max(256, Int(ceil(Double(height) * 0.563 / 16)) * 16)
        if sweepDepth?.width != size || sweepTargets[0].mtl.width != size || sweepTargets[0].mtl.pixelFormat != .rgba16Float {
            for i in 0..<2 { sweepTargets[i].mtl = gpu.target(size, size, .rgba16Float).mtl }
            sweepDepth = gpu.transientDepth(size, size)
        }
    }

    func beginShutter(_ st: Motion, _ pr: Motion) {
        U["driverExposure"]!.x = 0
        if abs(st.angle - pr.angle) < 45e-4 && (abs(st.angle) < 0.55 || abs(st.gripMotion - pr.gripMotion) < 0.09) && abs(st.hbReach - pr.hbReach) < 8e-4 && abs(st.hbLift - pr.hbLift) < 1e-3
            && abs(st.shift - pr.shift) < 1e-4 && abs(st.leftHold - pr.leftHold) < 1e-3 && abs(st.leftGrip - pr.leftGrip) < 45e-4 { return }
        pose(pr)
        before = shutterRoots.map { $0.root.updateChain() }
        U["driverExposure"]!.x = 0.7
    }
    private lazy var flowDepth = gpu.transientDepth(640, 360)
    func drawShutter(_ cb: MTLCommandBuffer, _ cam: Camera) {
        guard U["driverExposure"]!.x != 0 else { return }
        for (i, r) in shutterRoots.enumerated() { r.mat.uniforms["past"]!.set(before[i] * r.root.world.inverse) }
        let p = Pass(gpu, cb, camera: cam, color: flow.mtl, depth: flowDepth, clear: Self.clearZero, label: "driver motion")
        for r in shutterRoots { for (n, g) in r.items { p.draw(r.mat, g, model: n.world, prog: g.morph != nil ? 48 : 47, influences: n.influences) } }
        p.end()
        let b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: flow.mtl); b.endEncoding()
    }

    private var bonnetDepth: MTLTexture?
    func drawBonnet(_ cb: MTLCommandBuffer, _ cam: Camera, _ wc: Camera, width: Int, height: Int, peek: Bool) {
        let region = U["bonnetRect"]!
        region.set(0, 0)
        if peek { return }
        bonnetMat.uniforms["intoWorld"]!.set(wc.world * cam.view)
        let clip = cam.viewProjection
        var lo = 1.0, hi = 0.0
        for v in anchors {
            let p = clip.point(v)
            if abs(p.x) > 1.24 || p.z > 1 || p.z < -1 { continue }
            let y = 0.5 + 0.5 * p.y; lo = min(lo, y); hi = max(hi, y)
        }
        if lo > hi || hi < -0.04 || lo > 1.04 { return }
        let H = Double(height), rows = Int(ceil(H * 0.25))
        if bonnetDepth == nil || bonnetTex.mtl.width != width || bonnetTex.mtl.height != rows || bonnetTex.mtl.pixelFormat != .rgba16Float { bonnetTex.mtl = gpu.target(width, rows, .rgba16Float).mtl; bonnetDepth = gpu.transientDepth(width, rows) }
        let start = max(0, Int(floor(lo * H)) - 12), end = min(height, Int(ceil(hi * H)) + 12), size = max(rows, end - start)
        if start >= height || end <= 0 { return }
        let origin = Double(min(height - size, start)) / H, span = Double(size) / H
        region.set(origin, span)
        var c = cam
        c.projection = M4(columns: (D4(1, 0, 0, 0), D4(0, 1 / span, 0, 0), D4(0, 0, 1, 0), D4(0, (1 - 2 * origin - span) / span, 0, 1))) * cam.projection
        let p = Pass(gpu, cb, camera: c, color: bonnetTex.mtl, depth: bonnetDepth!, clear: Self.clearZero, label: "bonnet")
        p.draw(bonnetMat, bonnet, model: .identity)
        p.end()
    }
}
