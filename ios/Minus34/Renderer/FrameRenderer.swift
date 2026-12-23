import Foundation
import Metal
import simd

/// One complete picture: world, bonnet, cabin, windscreen water and the final lens pass.
final class FrameRenderer {
    let gpu: GPU, A: Assets, cabin: CabinRenderer, glass: GlassSim
    private(set) var world: WorldRenderer
    let U: [String: Uni], L: [String: Uni]
    // view state
    var userYaw = 0.0, lookUp = 0.0, userRoll = 0.0, peek = false, inspectMirror = 0.0, radioFocus = false, reducedMotion = false, previewKmh: Double?
    var speedLens = (enabled: true, start: 75.0, end: 120.0, wide: 16.0)
    private(set) var width = 0, height = 0
    private var aspect = 16.0 / 9, crop = (1.0, 1.0), focal = 18.0, fov = 60.0
    private(set) var cam = Camera(), wc = Camera(), bodyQ = DQ.one
    private var camP = D3(0, 0, 0), camE = D3(0, 0, 0)
    private var landscape: Tex, landDepth: Tex, cockpit: Tex, cockDepth: MTLTexture?, landDist: MTLTexture?
    private let glare: Tex
    private let meter: Tex, film: Tex, slush: Tex, bladeTex: Tex
    private let meterMat: GMat, fxMat: GMat, filmMat: GMat, slushMat: GMat
    private let quad: Geo, flipped: Geo, unit: Geo
    private var lastGlass = (t: -1.0, rev: -1)
    static let hdr = MTLPixelFormat.rgba16Float

    init(assets: Assets, world: WorldRenderer) {
        A = assets; gpu = assets.gpu; self.world = world; U = assets.U; L = assets.L
        cabin = CabinRenderer(assets: assets, sprint: !world.road.endless); glass = GlassSim()
        landscape = U["tex"]!.tex!; landDepth = U["depth"]!.tex!; cockpit = U["inside"]!.tex!
        // every renderer on these assets draws with the one lens material, so they share its textures
        glare = A.mat[110]!.uniforms["glare"]?.tex ?? assets.gpu.target(1, 1, Self.hdr)
        meter = U["lightMeter"]!.tex!; meter.mtl = gpu.target(6, 1, Self.hdr).mtl
        film = U["film"]!.tex!; film.mtl = gpu.target(2304, 864, .rgba8Unorm).mtl
        slush = U["slushMap"]!.tex!; slush.mtl = gpu.target(2304, 1376, .rgba8Unorm).mtl
        bladeTex = U["bladeWater"]!.tex!; bladeTex.mtl = gpu.target(256, 256, .rgba8Unorm).mtl
        meterMat = A.mat[109]!; fxMat = A.mat[110]!; slushMat = A.mat[118]!; filmMat = A.mat[119]!
        func plane(_ s: Float, _ flip: Bool) -> Geo {
            let y: Float = flip ? -1 : 1, g = Geo()
            let p: [Float] = [-s, y * s, 0, s, y * s, 0, -s, -y * s, 0, s, -y * s, 0], uv: [Float] = [0, 1, 1, 1, 0, 0, 1, 0]
            g.attrs = ["position": Attr(buffer: assets.gpu.buffer(p), offset: 0, n: 3, count: 4), "uv": Attr(buffer: assets.gpu.buffer(uv), offset: 0, n: 2, count: 4)]
            g.index = assets.gpu.buffer([0, 2, 1, 2, 3, 1] as [UInt16]); g.count = 6
            return g
        }
        quad = plane(1, false); flipped = plane(1, true); unit = plane(0.5, false)
        if fxMat.uniforms["lattice"] == nil {
            let table = Uni(), soft = Uni()
            table.tex = Self.makeLattice(gpu); soft.tex = glare
            fxMat.uniforms["lattice"] = table; fxMat.uniforms["glare"] = soft
        }
        L["fogLimit"]!.x = L["fogLimit"]!.x
    }
    func replaceWorld(_ w: WorldRenderer) { world = w }

    func resize(_ w: Int, _ h: Int) {
        guard w != width || h != height else { return }
        width = w; height = h; aspect = Double(w) / Double(h)
        let rel = aspect / (16 / 9)
        crop = (min(1, rel), min(1, 1 / rel))
        U["sensorCrop"]!.set(crop.0, crop.1); U["readRows"]!.set(D4(1, 0, 0, Double(h))); U["noiseOrigin"]!.x = 0; U["directFinish"]!.x = 1
        landscape.mtl = gpu.target(w, h, Self.hdr).mtl; landDepth.mtl = gpu.target(w, h, .depth32Float).mtl
        cockpit.mtl = gpu.target(w, h, Self.hdr).mtl; cockDepth = gpu.transientDepth(w, h); landDist = gpu.transientR32(w, h)
        glare.mtl = gpu.target((w + 7) / 8, (h + 7) / 8, Self.hdr).mtl
        cabin.prepareSweepTargets(height: h)
        project()
    }
    // MARK: camera
    private func focalAt(_ kmh: Double) -> Double {
        let base = cabin.seat.focal
        guard speedLens.enabled else { return base }
        return base + (min(base, speedLens.wide) - base) * smoothEdge(speedLens.start, speedLens.end, kmh)
    }
    private func setFocal(_ kmh: Double) {
        let f = radioFocus ? 79 : inspectMirror < 0 ? 45 : inspectMirror > 0 ? 62 : focalAt(previewKmh ?? kmh)
        if f != focal { focal = f; project() }
    }
    private func project() {
        let shape = U["actionLens"]!.x, c = 0.998 * 1.06 / tan(1.06), centre = 0.98 + (c - 0.98) * shape
        fov = 360 / .pi * atan(tan(.pi / 6) * (17.5 / focal) * 0.98 * (1 - 0.134 * shape) / centre * crop.1)
        cam.projection = .perspective(fov: fov, aspect: aspect, near: 0.025, far: 12)
        wc.projection = .perspective(fov: fov, aspect: aspect, near: 0.06, far: 121 + 25)
    }
    private func impactPose(_ st: Motion) {
        let shake = cabin.seat.shake
        if shake == 0 { return }
        func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a * (1 - t) + b * t }
        let amount = min(1, shake) * (reducedMotion ? 0.13 : 1), narrow = smoothEdge(17.5, 35, focal), age = st.crashAge
        if !(age > 0) {
            if st.polePower > 0 {
                let t = st.poleAge, w = st.polePower * amount
                let rebound = smoothEdge(0.35, 0.52, t) * (1 - smoothEdge(0.52, 0.72, t))
                let reach = w * (0.48 * smoothEdge(0, 0.14, t) * (1 - smoothEdge(0.14, 0.49, t)) - 0.045 * rebound)
                let dip = w * (0.46 * smoothEdge(0.015, 0.17, t) * (1 - smoothEdge(0.17, 0.53, t)) - 0.035 * rebound)
                camP.z = mix(camP.z, -0.341, reach); camP.y = mix(camP.y, 0.978, dip); camP.x += 0.035 * reach * st.poleSide
                camE = D3(mix(camE.x, -0.44 + 0.16 * narrow, dip), camE.y + 0.035 * reach * st.poleSide, camE.z - 0.08 * dip * st.poleSide)
            }
            return
        }
        let severity = smoothEdge(70, 115, st.crashSpeed), side = st.crashSide, contact = 0.248 - 0.055 * severity
        let forward = smoothEdge(0, contact, age), dip = smoothEdge(0.032, contact + 0.045, age)
        let hit = max(0, age - contact), rest = smoothEdge(0.24, 1.22, hit)
        let recoil = st.recoverableHit ? 0 : (1 - exp(-hit * 18)) * exp(-hit * 3.1) * (1 + 0.25 * sin(20 * hit)), wobble = st.recoverableHit ? 0 : sin(hit * 27) * exp(-9 * hit)
        let reach = amount * forward, down = amount * dip, offset = 0.021 * side + 9e-3 * sin(2.2 * side + 0.7)
        camP.x = mix(camP.x, CabinRenderer.axisX + offset + 0.015 * side * rest, reach)
        camP.y = mix(camP.y, 1.003 - 0.025 * severity - 0.027 * rest + 0.03 * recoil - 8e-3 * wobble, down)
        camP.z = mix(camP.z, -0.326 - 0.015 * severity + 0.093 * recoil + (st.recoverableHit ? -5e-3 : 0.013) * rest, reach)
        let nod = -0.416 - 0.044 * severity - 0.047 * rest + 0.168 * recoil - 0.058 * wobble + 0.175 * narrow
        camE = D3(mix(camE.x, nod, down), mix(camE.y, 0.036 * side + 0.027 * rest, reach), mix(camE.z, -0.105 * side - 0.065 * rest + 0.053 * side * wobble, down))
    }
    private func poseCamera(_ st: Motion) {
        let seat = cabin.seat, motion = smoothEdge(0.2, 14, st.speed), s = st.s, lean = seat.lean * st.headLean, hit = seat.shake, ax = CabinRenderer.axisX
        let rough = motion * (85e-5 * sin(1.74 * s) + 145e-5 * sin(s * 0.81) + 32e-4 * sin(s * 0.46) + 0.085 * st.rough)
        camP = D3(ax + seat.x * 0.01 + st.headX + 2e-3 * motion * sin(s * 0.243) + 0.205 * lean + hit * st.strikeSide,
                  1.083 + seat.y * 0.01 + rough - 0.102 * lean * lean + hit * st.strikeUp,
                  0.14 - seat.forward * 0.01 + st.headZ + st.seatBack - 0.016 * abs(st.look) + hit * 0.26 * st.strikePitch)
        camE = D3(-0.139 + seat.pitch * .pi / 180 + lookUp + rough * 0.94 + 0.22 * st.bodyPitch - 0.24 * st.roadPitch + hit * st.strikePitch,
                  st.look + userYaw + hit * st.hitHeading,
                  -0.24 * st.bodyRoll - 0.32 * st.roadRoll + rough * 0.61 + userRoll - lean + hit * st.strikeRoll)
        if let f = st.shot {
            camP = D3(f.x, f.y + rough * 0.25, f.z); camE = D3(f.pitch + rough * 0.28, f.yaw, f.roll + rough * 0.12)
        } else if inspectMirror != 0 {
            camP = D3(ax + seat.x * 0.01, 1.083 + seat.y * 0.01, 0.14 - seat.forward * 0.01)
            let dx = (inspectMirror < 0 ? -0.632 : 1.283) - camP.x, dz = 0.878 + camP.z
            camE = D3(atan2(1.04 - camP.y, hypot(dx, dz)), atan2(-dx, dz) - (inspectMirror < 0 ? 0.145 : 0.108), 0)
        } else if radioFocus { camP = D3(0.191, 0.925, -0.108); camE = D3(-0.356, -0.174, 0) } else { impactPose(st) }
        let cq = DQ(euler: camE, .yxz)
        cam.world = .compose(camP, cq, D3(1, 1, 1))
        bodyQ = DQ(euler: D3(st.roadPitch + st.bodyPitch, -st.body, st.roadRoll + st.bodyRoll), .yxz)
        let origin = D3(st.x, CabinRenderer.massCentre.y + 0.217 + st.ht + st.roadY, -st.s)
        wc.world = .compose(bodyQ.act(camP - CabinRenderer.massCentre) + origin, bodyQ * cq, D3(1, 1, 1))
    }

    // MARK: frame
    /// `st` is the moment shown, `prior` the start of the shutter interval.
    func draw(_ cb: MTLCommandBuffer, st: Motion, prior: Motion, out: MTLTexture, mirror: Bool = true, menuGlass: Bool = false) {
        let t = st.t
        setFocal(prior.lensKmh); poseCamera(prior)
        var previous = wc.viewProjection
        setFocal(st.lensKmh); poseCamera(st)
        previous = previous * wc.world * wc.projection.inverse
        U["previous"]!.set(previous)
        let r = cam.world.rotation
        U["localBeam"]!.set(M4(columns: (D4(r.columns.0, 0), D4(r.columns.1, 0), D4(r.columns.2, 0), D4(0, 0, 0, 1))) * cam.projection.inverse)
        U["eyePos"]!.set(camP)
        world.update(st, orientation: bodyQ, eye: wc.world)
        world.drawPowder(cb, s: st.s, t: t)
        world.aimD = bodyQ.act(D3(0, 0, -1))
        world.drawShadows(cb, st)
        cabin.beginShutter(st, prior)
        let phase = glass.phase(t)
        cabin.update(st, lamps: world.sorted, phase: phase, colour: { w in w >= 3 ? WorldRenderer.lanternColor(Int(w) - 3) : w == 2 ? WorldRenderer.rose : w != 0 ? D3(1, 0.4286904966038916, 0.13013647668074665) : D3(0.9215818562755338, 0.9386857284565036, 1) })
        if mirror { drawMirror(cb, st) }
        U["tick"]!.x = t; U["view"]!.x = st.look + userYaw; U["peek"]!.x = peek ? 1 : 0
        U["rallyFlash"]!.x = st.recoverableHit ? smoothEdge(0, 0.15, st.crashAge) * (1 - smoothEdge(0.23, 0.94, st.crashAge)) * (reducedMotion ? 0.4 : 1) : 0
        U["eyelids"]!.x = st.recoverableHit ? smoothEdge(2, 3.9, st.crashAge) : st.wakeAge < 1.32 ? 1 - smoothEdge(0.14, 1.32, st.wakeAge) : 0
        U["spray"]!.set(st.sprayL, st.sprayR)
        // world through the windscreen; the invisible dashboard plane fills depth first
        let bg = world.background, bq = simd_quatd(wc.world.rotation) * simd_quatd(cam.world.rotation).conjugate
        let below = M4.compose(wc.world.position - bq.act(camP), bq, D3(1, 1, 1))
        let p = Pass(gpu, cb, camera: wc, color: landscape.mtl, depth: landDepth.mtl, clear: MTLClearColor(red: bg.x, green: bg.y, blue: bg.z, alpha: 1), storeDepth: true, label: "world", color1: landDist)
        world.draw(p, st: st, rear: false, belowModel: peek ? nil : below)
        p.end()
        cabin.drawBonnet(cb, cam, wc, width: width, height: height, peek: peek)
        cabin.drawShadows(cb)
        cabin.drawCockpit(cb, cam, color: cockpit.mtl, depth: cockDepth!, phase: glass.phase, t: t, blur: !peek)
        cabin.drawShutter(cb, cam)
        drawMeter(cb, st)
        drawGlare(cb)
        if !peek { flushFilm(cb, t) }
        if menuGlass { drawMenuGlass(cb, out) } else { final(cb, out) }
    }
    // MARK: title glass
    private var shot: Tex?, near: Tex?, far: Tex?
    /// the title scene is photographed once, blurred through a small lens and put back behind the wet windscreen
    private func drawMenuGlass(_ cb: MTLCommandBuffer, _ out: MTLTexture) {
        let down = A.mat[127]!, lens = A.mat[128]!, screen = A.mat[129]!, u = screen.uniforms
        if shot == nil { shot = u["shot"]!.tex; near = u["small"]!.tex; far = u["blurred"]!.tex }
        if shot!.mtl.width != width || shot!.mtl.height != height || shot!.mtl.pixelFormat != .bgra8Unorm {
            shot!.mtl = gpu.target(width, height, .bgra8Unorm).mtl
            let w = (width + 3) / 4, h = (height + 3) / 4
            near!.mtl = gpu.target(w, h, Self.hdr).mtl; far!.mtl = gpu.target(w, h, Self.hdr).mtl
        }
        for m in [down, lens, screen] { m.uniforms["pixel"]?.set(1 / Double(width), 1 / Double(height)); m.uniforms["amount"]?.x = 1 }
        let black = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        for (m, g, t, f) in [(fxMat, quad, shot!.mtl, "title shot"), (down, quad, near!.mtl, "title near"), (lens, quad, far!.mtl, "title far"), (screen, flipped, out, "title glass")] {
            let p = Pass(gpu, cb, camera: Self.one, color: t, depth: nil, clear: black, label: f)
            p.draw(m, g, model: .identity, side: 2)
            p.end()
        }
    }
    private static let one = Camera()
    private func drawMirror(_ cb: MTLCommandBuffer, _ st: Motion) {
        var c = Camera()
        c.projection = .perspective(fov: 43, aspect: 640.0 / 208, near: 0.15, far: 75)
        let q = cabin.shell * DQ(euler: D3(-0.112, .pi, 0), .yxz)
        var p = cabin.shell.act(CabinRenderer.mirrorArm)
        p += D3(st.x, CabinRenderer.massCentre.y + 0.217 + st.ht + st.roadY, -st.s)
        c.world = .compose(p, q, D3(1, 1, 1))
        let fog = L["fogLimit"]!.x, bg = world.background
        L["fogLimit"]!.x = 70
        let pass = Pass(gpu, cb, camera: c, color: cabin.mirrorTarget.mtl, depth: mirrorDepth, clear: MTLClearColor(red: bg.x, green: bg.y, blue: bg.z, alpha: 1), label: "mirror", color1: mirrorDist)
        world.draw(pass, st: st, rear: true)
        pass.end()
        L["fogLimit"]!.x = fog
    }
    private lazy var mirrorDepth = gpu.transientDepth(640, 208)
    private lazy var mirrorDist = gpu.transientR32(640, 208)

    private func drawMeter(_ cb: MTLCommandBuffer, _ st: Motion) {
        let toCabin = cam.world * wc.view, sky = L["skyGlow"]!.x, lamps = world.sorted
        for j in 0..<3 {
            U["wetSource"]!.set(D4(0, 0, 0, 0), at: j); U["wetSpectrum"]!.set(D4(0, 0, 0, 0), at: j)
            let l = lamps[j]
            if l.w < 0 || abs(l.z + st.s) > 44 { continue }
            let p = toCabin.point(world.opticalCentre(D3(l.x, l.y + 0.055, l.z)))
            let d2 = pow(p.x - 0.33, 2) + pow(p.y - 1.12, 2) + pow(p.z + 0.91, 2)
            if d2 >= 1600 { continue }
            let c = world.radiance(l.w), peak = max(1e-3, c.x, c.y, c.z), d = d2.squareRoot(), air = exp(-d * (0.014 + 5e-3 * sky + 53e-6 * d)), near = 1 - smoothEdge(24, 40, d)
            U["wetSpectrum"]!.set(D4(pow(c.x / peak, 1.26), pow(c.y / peak, 1.26), pow(c.z / peak, 1.26), near), at: j)
            U["wetSource"]!.set(D4(p, min(1.95, (peak / 9).squareRoot()) * air * near * 285 / (d2 + 95)), at: j)
        }
        let diffuser = meterMat.uniforms["diffuser"]!, m = wc.projection.columns.1.y * 0.5
        for j in 0..<6 {
            U["glows"]!.set(D4(0, 0, 0, 0), at: j)
            let l = lamps[j]
            if l.w < 0 { diffuser.set(D4(0, 0, 0, 0), at: j); continue }
            let v = wc.view.point(world.opticalCentre(D3(l.x, l.y + 0.055, l.z))), z = -v.z
            if z <= 0.2 || z >= 134 { continue }
            let a = m / z, x = 0.5 + v.x * a / aspect, y = 0.5 + v.y * a
            if x < -0.06 || x > 1.06 || y < -0.06 || y > 1.06 { continue }
            U["glows"]!.set(D4(x, y, a * 0.344 / aspect, a * (0.113 + 0.15 * min(0.5, abs(v.y / z)))), at: j)
            let dist = world.opticalDistance(simd_length(v)), air = exp(-dist * (0.014 + 5e-3 * sky + 53e-6 * dist)), c = world.radiance(l.w)
            diffuser.set(D4(c * air, smoothEdge(39, 61, z)), at: j)
        }
        let p = Pass(gpu, cb, camera: Self.one, color: meter.mtl, depth: nil, clear: CabinRenderer.clearZero, label: "light meter")
        p.draw(meterMat, quad, model: .identity, side: 2)
        p.end()
    }

    // MARK: lens helpers
    /// The glass grain hashes integer cells, so one table of exact values replaces four hashes per lookup.
    private static func makeLattice(_ gpu: GPU) -> Tex {
        let t = gpu.target(1024, 512, .r32Float).mtl
        let o = MTLCompileOptions(); o.languageVersion = .version2_3
        let lib = try! gpu.device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 lattice_vs(uint i [[vertex_id]]) { return float4(i == 1 ? 3.0f : -1.0f, i == 2 ? 3.0f : -1.0f, 0.0f, 1.0f); }
        fragment float4 lattice_fs(float4 at [[position]]) {
            int2 c = int2(at.xy);
            float2 a = float2(int2(c.x < 512 ? c.x : c.x - 1024, c.y < 256 ? c.y : c.y - 512));
            float3 p = fract(a.xyx * float3(0.103100001811981201171875f, 0.10300000011920928955078125f, 0.097300000488758087158203125f));
            p += float3(dot(p, p.yzx + float3(33.3300018310546875f)));
            return float4(fract((p.x + p.y) * p.z));
        }
        """, options: o)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "lattice_vs"); d.fragmentFunction = lib.makeFunction(name: "lattice_fs")
        d.colorAttachments[0].pixelFormat = .r32Float
        let q = MTLRenderPassDescriptor(), a = q.colorAttachments[0]!
        a.texture = t; a.loadAction = .dontCare; a.storeAction = .store
        let cb = gpu.queue.makeCommandBuffer()!, e = cb.makeRenderCommandEncoder(descriptor: q)!
        e.setRenderPipelineState(try! gpu.device.makeRenderPipelineState(descriptor: d))
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding(); cb.commit()
        return Tex(t, gpu.sampler(wrapS: 1000, wrapT: 1000, mag: 1003, min: 1003))
    }
    /// Broad lamp glow and lens ghosts vary slowly over the screen; a small target holds them for the lens pass.
    private lazy var glarePipe: MTLRenderPipelineState = {
        let lib = try! gpu.device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        struct GlareU { float4 glows[6]; float4 crop; };
        struct GlareV { float4 at [[position]]; float2 uv; };
        vertex GlareV glare_vs(uint i [[vertex_id]]) {
            float2 q = float2(i == 1 ? 3.0f : -1.0f, i == 2 ? 3.0f : -1.0f);
            return { float4(q, 0.0f, 1.0f), float2(0.5f + 0.5f * q.x, 0.5f - 0.5f * q.y) };
        }
        fragment half4 glare_fs(GlareV in [[stage_in]], constant GlareU& U [[buffer(0)]], texture2d<float> lightMeter [[texture(0)]]) {
            const float LOG2E = 1.442695f;
            float2 aspect = float2(1.777778f, 1.0f) * U.crop.xy;
            float2 q = (in.uv - 0.5f) * aspect;
            float3 result = float3(0.0f);
            for (int i = 0; i < 6; i++) {
                float4 lamp = U.glows[i];
                if (lamp.w == 0.0f) continue;
                float3 meter = lightMeter.read(uint2(uint(i), 0u), 0).xyz;
                float energy = dot(meter, float3(0.22f, 0.69f, 0.09f));
                if (energy < 5e-5f) continue;
                float2 axis = (lamp.xy - 0.5f) * aspect;
                float2 p = (in.uv - lamp.xy) * aspect;
                float vis = clamp(125.0f * lamp.z * U.crop.x, 0.28f, 1.35f) / (0.75f + 0.42f * energy);
                float3 ghost = float3(length(q + axis * 0.46f), length(q + axis * 0.48f), length(q + axis * 0.50f));
                float3 ring = (ghost - 0.052f) * 69.0f;
                float3 echo = float3(length(q - axis * 0.34f), length(q - axis * 0.36f), length(q - axis * 0.38f));
                float2 gFar = q + axis * 0.91f;
                result += (meter * vis) * (0.056f * exp2(length(p) * (-13.0f * LOG2E))
                    + float3(0.018f, 0.035f, 0.038f) * exp2((-echo * echo) * (1180.0f * LOG2E))
                    + float3(0.007f, 0.021f, 0.018f) * exp2((-ring * ring) * LOG2E)
                    + float3(0.006f, 0.009f, 0.012f) * exp2(dot(gFar, gFar) * (-105.0f * LOG2E)));
            }
            return half4(half3(result), 1.0h);
        }
        """, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "glare_vs"); d.fragmentFunction = lib.makeFunction(name: "glare_fs")
        d.colorAttachments[0].pixelFormat = Self.hdr
        return try! gpu.device.makeRenderPipelineState(descriptor: d)
    }()
    private func drawGlare(_ cb: MTLCommandBuffer) {
        let p = Pass(gpu, cb, camera: Self.one, color: glare.mtl, depth: nil, label: "glare")
        var u: [Float] = Array(U["glows"]!.f.prefix(24)) + [Float(crop.0), Float(crop.1), 0, 0]
        p.enc.setRenderPipelineState(glarePipe)
        p.enc.setFragmentBytes(&u, length: 112, index: 0)
        p.enc.setFragmentTexture(meter.mtl, index: 0)
        p.enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        gpu.draws += 1
        p.end()
    }

    // MARK: water
    private func instances(_ g: Geo, _ names: [String], _ data: [[Float]], _ n: Int) {
        for (k, a) in zip(names, data) {
            let bytes = n * 16, (b, at, p) = gpu.alloc(max(bytes, 16))
            _ = a.withUnsafeBytes { memcpy(p, $0.baseAddress!, bytes) }
            g.attrs[k] = Attr(buffer: b, offset: at, n: 4, count: n, instanced: true)
        }
        g.instances = n
    }
    private var bufA = [Float](repeating: 0, count: 4 * 8192), bufB = [Float](repeating: 0, count: 4 * 8192), bufC = [Float](repeating: 0, count: 4 * 8192)
    private lazy var filmGeo = Geo(sharing: unit)
    private lazy var slushGeo = Geo(sharing: unit)
    func flushFilm(_ cb: MTLCommandBuffer, _ t: Double) {
        if t == lastGlass.t && glass.revision == lastGlass.rev { return }
        lastGlass = (t, glass.revision)
        let cycle = glass.start.isFinite ? min(60, t - glass.start) : -1, age = glass.previous.isFinite ? t - glass.previous - Wiper.stroke : t + 2.41
        U["wipeState"]!.set(D3(cycle, min(60, age), Double(glass.rubber.pair)))
        U["sideWet"]!.set(glass.left, glass.right)
        if glass.rubber.dirty {
            glass.rubber.dirty = false
            let (b, at, p) = gpu.alloc(256 * 256 * 4)
            _ = glass.rubber.pixels.withUnsafeBytes { memcpy(p, $0.baseAddress!, $0.count) }
            let e = cb.makeBlitCommandEncoder()!
            e.copy(from: b, sourceOffset: at, sourceBytesPerRow: 1024, sourceBytesPerImage: 262144, sourceSize: MTLSize(width: 256, height: 256, depth: 1), to: bladeTex.mtl, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
            e.endEncoding()
        }
        paintSlush(cb, t)
        var m = 0
        for i in 0..<glass.count {
            let p = glass.drops[i], a = t - p.start, vy = abs(p.vy), hit = exp(-a * 24.4), r = p.r * (1 + 0.395 * p.ice + 0.36 * hit)
            let squash = 1 + min(0.51, 1.56 * vy) + 0.07 * sin(8 * t + p.phase) * min(1, vy * 12)
            bufA[m] = Float(p.x); bufA[m + 1] = Float(p.y); bufA[m + 2] = Float(r / squash.squareRoot()); bufA[m + 3] = Float(r * squash * (0.87 + 0.28 * p.seed))
            bufB[m] = Float(atan2(p.vx, 0.035 + vy) + 0.12 * sin(p.phase)); bufB[m + 1] = Float(clamp01(a * 70.4) * clamp01((4.8 - a) * 3.3)); bufB[m + 2] = Float(p.ice); bufB[m + 3] = Float(p.phase)
            m += 4
        }
        for i in 0..<glass.threads {
            let p = glass.trails[i], a = t - p.start
            bufA[m] = Float(p.x); bufA[m + 1] = Float(p.y); bufA[m + 2] = Float(p.r); bufA[m + 3] = Float(p.length)
            bufB[m] = Float(p.a); bufB[m + 1] = Float((0.7 + 0.27 * p.s) * exp(-a * (2.5 + 2.6 * (1 - p.flow))) * (0.69 + 0.37 * p.flow) * clamp01((p.end - t) * 42)); bufB[m + 2] = -1; bufB[m + 3] = Float(p.s)
            m += 4
        }
        let p = Pass(gpu, cb, camera: Self.one, color: film.mtl, depth: nil, clear: CabinRenderer.clearZero, label: "windscreen film")
        if m > 0 { instances(filmGeo, ["dropPatch", "shape"], [bufA, bufB], m / 4); p.draw(filmMat, filmGeo, model: .identity, side: 2) }
        p.end()
    }
    private func paintSlush(_ cb: MTLCommandBuffer, _ t: Double) {
        var n = 0
        for p in glass.snow.patches {
            let age = t - p.start
            if age <= 0 { continue }
            let v = hypot(p.vx, p.vy), stretch = 1 + min(2.9, 10.5 * v), r = 0.33 * p.r * (1 + 0.22 * exp(-age * 18) * sin(46 * age)), hit = 1 + (0.41 + 0.19 * p.mobility) * exp(-age * 18)
            let rx = max(95e-5, p.bead / stretch.squareRoot()) * hit, ry = p.bead * stretch * hit, span = max(rx * 1.35, ry * 1.18, r * (p.ice > 1e-3 ? 2.45 : 0.01))
            bufA[n] = Float(p.x); bufA[n + 1] = Float(p.y); bufA[n + 2] = Float(span); bufA[n + 3] = Float(span)
            bufB[n] = Float(p.pane); bufB[n + 1] = Float(p.ice); bufB[n + 2] = Float(p.phase); bufB[n + 3] = Float(clamp01(120 * age) * clamp01((p.dryAt - age) * 1.3))
            bufC[n] = Float(rx); bufC[n + 1] = Float(ry); bufC[n + 2] = Float(atan2(-p.vx, -p.vy)); bufC[n + 3] = Float(r)
            n += 4
        }
        for l in glass.snow.lines {
            let age = t - l.start
            if age < 0 { continue }
            let span = Float(l.len + l.r), k = 1 - age / l.life
            bufA[n] = Float(l.x); bufA[n + 1] = Float(l.y); bufA[n + 2] = span; bufA[n + 3] = span
            bufB[n] = Float(l.pane); bufB[n + 1] = -1; bufB[n + 2] = Float(l.phase); bufB[n + 3] = Float(0.92 * k * k)
            bufC[n] = Float(l.r); bufC[n + 1] = Float(l.len); bufC[n + 2] = Float(l.ang); bufC[n + 3] = 0
            n += 4
        }
        U["slushOn"]!.x = n > 0 ? 1 : 0
        if n == 0 { return }
        var c = D3(7e-3, 9e-3, 0.012)
        for i in 0..<6 {
            let l = L["lamps"]!.d4(i), d = simd_length(wc.world.position - D3(l.x, l.y, l.z)), f = 5.6 * (1 - smoothEdge(21, 40, d)) / (d * d + 7)
            if l.w >= 3 { c += WorldRenderer.lanternColor(Int(l.w) - 3) * f; continue }
            c += D3(1, l.w == 2 ? WorldRenderer.rose.y : l.w != 0 ? 0.57 : 1.04, l.w == 2 ? WorldRenderer.rose.z : l.w != 0 ? 0.28 : 1.12) * f
        }
        U["slushTint"]!.set(c)
        let p = Pass(gpu, cb, camera: Self.one, color: slush.mtl, depth: nil, clear: CabinRenderer.clearZero, label: "slush")
        instances(slushGeo, ["slushPatch", "pose", "liquid"], [bufA, bufB, bufC], n / 4)
        p.draw(slushMat, slushGeo, model: .identity, side: 2)
        p.end()
    }
    private func clamp01(_ x: Double) -> Double { max(0, min(1, x)) }

    /// The FX shader writes display-encoded colour; the quad is mirrored because the drawable's first row is the top.
    private func final(_ cb: MTLCommandBuffer, _ out: MTLTexture) {
        let p = Pass(gpu, cb, camera: Self.one, color: out, depth: nil, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1), label: "lens")
        p.draw(fxMat, flipped, model: .identity, side: 2)
        p.end()
    }
}
extension WorldRenderer {
    func opticalDistance(_ d: Double) -> Double { d - 25 * smoothEdge(48, 108, d) }
}
