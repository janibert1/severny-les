import Foundation

/// Snow surface of the road: ruts, banks, forest floor. Literal port of upstream buildRoad (writeRow / normals / sample).
final class RoadMesh {
    static let halfWidth = 4.86, steps = 7, span = 336, start = -136
    static let xs: [Double] = {
        var r: [Double] = [0]
        for i in 1...35 { r.append(Double(i) * 0.125) }
        for i in 1...26 { r.append(4.375 + Double(i) * 0.08) }
        r += [6.53, 6.61, 6.72, 6.83, 6.91, 6.99, 7.07, 7.15, 7.25, 7.35, 7.45, 7.55, 7.65, 7.78, 7.92, 8.06, 8.2, 8.35, 8.5, 8.65, 8.8, 9.5, 10.3, 11.3, 12.5, 14, 16, 19, 23, 28, 34, 41, 49, 57, 65]
        return r.dropFirst().reversed().map { -$0 } + r
    }()
    static let cols = xs.count
    unowned let road: RoadSystem
    private(set) var lattice = [Double](repeating: 0, count: 65536)
    private var state: Int32
    private let reach: [Double]

    /// One 48 m strip: span+3 rows, the first and last only feed the normals.
    final class Tile {
        var id: Int?
        var row = 0
        var revision = 0
        var xyz: [Float], normal: [Int16], relief: [Float], profile: [Float], axis: [Double]
        init(lines: Int) {
            let v = lines * RoadMesh.cols
            xyz = .init(repeating: 0, count: v * 3); normal = .init(repeating: 0, count: v * 3)
            relief = .init(repeating: 0, count: v); axis = .init(repeating: 0, count: lines)
            profile = .init(repeating: 0, count: RoadMesh.texRows * 512 * 4)
        }
    }
    static let lines = span + 3, texRows = (lines + 255) / 256
    static let radius = 6, capacity = 2 * (radius + 1) + 1
    private(set) var tiles: [Tile] = []
    private var centre: Int?
    private var probeKey: Int?
    private let probe = Tile(lines: 2)

    init(road: RoadSystem) {
        self.road = road
        reach = Self.xs.map { road.bankReach($0) }
        state = 2135587861
        if road.endless { state ^= Int32(bitPattern: road.seed); if state == 0 { state = 1487657745 } }
        for i in 0..<65536 { lattice[i] = Double(Float(random() * 2 - 1)) }
        tiles = (0..<Self.capacity).map { _ in Tile(lines: Self.lines) }
    }
    private func random() -> Double {
        state ^= state << 13
        state ^= Int32(bitPattern: UInt32(bitPattern: state) >> 17)
        state ^= state << 5
        return Double(UInt32(bitPattern: state)) / 4294967296
    }
    @inline(__always) private func noise(_ x: Double, _ z: Double, _ mask: Int = 255) -> Double {
        let fx = floor(x), fz = floor(z), ix = Int(fx), iz = Int(fz)
        var u = x - fx, v = z - fz
        u = u * u * (3 - 2 * u); v = v * v * (3 - 2 * v)
        let a = ix & mask, b = (ix + 1) & mask, c = (iz & mask) << 8, d = ((iz + 1) & mask) << 8
        return lattice.withUnsafeBufferPointer { L in
            (L[a + c] * (1 - u) + L[b + c] * u) * (1 - v) + (L[a + d] * (1 - u) + L[b + d] * u) * v
        }
    }
    @inline(__always) private func ramp(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t)
    }
    @inline(__always) private func bell2(_ x: Double) -> Double { exp(-x * x) }

    /// 512² granular slope / crystal density map; must be called once, straight after init (shares the random stream).
    func snowTexture() -> [UInt8] {
        if !road.endless { state = 3061046 }
        let n = 512, m2 = n - 1
        var h = [Double](repeating: 0, count: n * n), bytes = [UInt8](repeating: 0, count: n * n * 4)
        func c2(_ x: Double) -> Double { max(0, min(1, x)) }
        for j in 0..<n { for i in 0..<n {
            let k = j * n + i, x = Double(i), y = Double(j)
            let lo = noise(x / 32 + 7, y / 32 + 4, 15), m = noise(x / 8 + 20, y / 8 + 12, 63)
            let hi = noise(x / 4, y / 4, 127), dust = noise(x / 2 + 77, y / 2 + 55, 255)
            h[k] = Double(Float(lo * 0.34 + m * 0.26 + hi * 0.14 + dust * 0.1 + (random() - 0.5) * 0.12))
            bytes[k * 4 + 2] = UInt8(jsRound(255 * c2(0.5 + h[k] * 0.83)))
            bytes[k * 4 + 3] = UInt8(floor(random() * 256))
        } }
        for j in 0..<n { for i in 0..<n {
            let k = (j * n + i) * 4
            bytes[k] = UInt8(jsRound(255 * c2(0.5 + (h[j * n + ((i - 1) & m2)] - h[j * n + ((i + 1) & m2)]) * 1.15)))
            bytes[k + 1] = UInt8(jsRound(255 * c2(0.5 + (h[((j - 1) & m2) * n + i] - h[((j + 1) & m2) * n + i]) * 1.15)))
        } }
        return bytes
    }

    private func writeRow(_ j: Int, _ s: Double, _ t: Tile) {
        let cols = Self.cols, xs = Self.xs, half = Self.halfWidth
        let x0 = road.roadX(s), h0 = 0.011 * noise(s * 0.52, 6) + 0.012 * noise(s * 0.18, 12)
        let level = road.roadElevation(s), tilt = road.roadTilt(s)
        let a0 = 0.21 * sin(0.126 * s + 0.7), a = a0 + 0.34 * noise(s * 0.042, 13) + 0.061 * noise(s * 0.17, 55)
        let b = -1.7 + 0.48 * noise(s * 0.047, 2) + 0.23 * cos(0.184 * s)
        let c = 1.59 + 0.47 * noise(s * 0.038, 18) - 0.22 * sin(0.107 * s)
        let line = 0.68 + 0.23 * noise(45, s * 0.32) + 0.09 * noise(46, s * 1.7)
        let spread = 0.085 * noise(s * 0.34, 23)
        let P = j * 8
        t.profile[P] = Float(a); t.profile[P + 1] = Float(b); t.profile[P + 2] = Float(c); t.profile[P + 3] = Float(line)
        t.xyz.withUnsafeMutableBufferPointer { xyz in t.relief.withUnsafeMutableBufferPointer { relief in
        for side in [-1.0, 1.0] {
            let offset: Double = side < 0 ? 33 : 77, z = s + offset
            let e0 = half + 0.17 * noise(s * 0.126, offset) + 0.1 * noise(s * 0.61, offset)
            let edge = e0 + 0.053 * noise(s * 2.7, offset) + road.outerWidening(s, side)
            t.profile[P + (side > 0 ? 5 : 4)] = Float(edge)
            t.profile[P + (side > 0 ? 7 : 6)] = Float(road.gladeWidth(s, side: side))
            let high = 0.44 + 0.1 * noise(s * 0.22, offset - 6) + 0.062 * noise(s * 1.6, offset + 4)
            let crest = 0.975 + 0.125 * noise(s * 0.51, offset + 11)
            let low = side < 0 ? 0 : (cols - 1) >> 1, end = side < 0 ? (cols - 1) >> 1 : cols
            for i in low..<end {
                let id = j * cols + i, x = xs[i], r = abs(x), wx = x0 + x, d = r - edge
                let t0 = abs(x - a) - 0.783, t1 = abs(x - b) - 0.803, t2 = abs(x - c) - 0.764
                var y: Double
                let foot = ramp(-0.43, 0.22, d)
                if d <= 0.25 {
                    let field = noise(x * 1.5, s * 0.66), powder = noise(x * 5, s * 2.93)
                    let base = h0 + 0.012 * field + 6e-3 * powder + 0.011 * noise(x * 5.4, s * 0.39)
                    let ruts = bell2(t0 / (0.181 + spread * 0.42)) * line + 0.57 * bell2(t1 / 0.215) + 0.5 * bell2(t2 / 0.221)
                    let edgeFill = 0.05 * foot * (0.72 + 0.35 * field + 0.35 * powder)
                    y = base - 0.054 * ruts + 9e-3 * bell2((abs(t0) - 0.245) / 0.065) + edgeFill
                    y += (h0 + 0.033 - y) * ramp(-0.04, 0.25, d)
                } else { y = h0 + 0.033 }
                let contact = ramp(0.015, 0.72, d) * (1 - ramp(0.94, 1.55, d))
                if d > -0.18 {
                    let uw0 = 0.56 + (0.08 + 0.27 * ramp(6.6, 26, r)) * noise(wx * 0.16, s * 0.154)
                    let underwood = uw0 + 0.106 * noise(wx * 0.47, s * 0.54) + 0.047 * noise(wx * 1.25, s * 1.35)
                    let n1 = noise(r * 3.1, z * 1.72), n2 = noise(r * 7.7, z * 4.68)
                    let rib = noise(s * 3.43 + side * r * 1.13, offset + 9)
                    let wall = ramp(-0.04, crest, d + contact * (0.056 * n1 + 0.026 * n2 + 0.04 * rib))
                    let lip0 = high * wall + contact * (0.061 * n1 + 0.032 * n2 + 0.047 * rib)
                    let lip = lip0 + 0.037 * noise(r * 3.1, s * 2.4) * ramp(0.42, 1.2, d)
                    y = y * (1 - wall) + lip
                    y += (underwood - y) * ramp(crest, 2.13, d)
                    if r > 10 { y += ramp(10, 65, r) * (0.56 + 1.3 * noise(wx * 0.042, s * 0.039)) }
                }
                relief[id] = Float(y)
                xyz[id * 3] = Float(wx); xyz[id * 3 + 1] = Float(level + tilt * reach[i] + y); xyz[id * 3 + 2] = Float(-s)
            }
        } } }
        t.axis[j] = x0
    }
    private func normals(_ t: Tile, _ j: Int) {
        let cols = Self.cols, xs = Self.xs, dxCentre = t.axis[j + 1] - t.axis[j - 1], delta = cols * 3
        t.xyz.withUnsafeBufferPointer { p in t.normal.withUnsafeMutableBufferPointer { n in
            var k = j * delta
            for i in 0..<cols {
                let l = i > 0 ? i - 1 : i, r = i + 1 < cols ? i + 1 : i
                let dx = (Double(p[k + 3 * (r - i) + 1]) - Double(p[k + 3 * (l - i) + 1])) / (xs[r] - xs[l])
                let ds = (Double(p[k + delta + 1]) - Double(p[k - delta + 1]) - dx * dxCentre) * (0.5 * Double(Self.steps))
                let scale = 32767 / sqrt(1 + dx * dx + ds * ds)
                n[k] = Int16(jsRound(-dx * scale)); n[k + 1] = Int16(jsRound(scale)); n[k + 2] = Int16(jsRound(ds * scale))
                k += 3
            }
        } }
    }
    func tile(_ id: Int) -> Tile { tiles[((id % Self.capacity) + Self.capacity) % Self.capacity] }
    private func prepare(_ id: Int, _ budget: Int) {
        let t = tile(id)
        if t.id != id { t.id = id; t.row = 0 }
        if t.row == Self.lines { return }
        let stop = min(Self.lines, t.row + budget)
        while t.row < stop {
            let j = t.row
            writeRow(j, Double(id * Self.span + j - 1) / Double(Self.steps), t)
            if j >= 2 { normals(t, j - 1) }
            t.row += 1
        }
        if t.row == Self.lines { t.revision += 1 }
    }
    /// Keep 13 tiles ready around the car, plus one each way built a few rows per frame.
    func ensure(_ s: Double) {
        guard s.isFinite else { return }
        let id = Int(floor(s / 48)), jump = centre == nil || abs(id - centre!) > 1
        if id != centre {
            for i in (id - Self.radius)...(id + Self.radius) { prepare(i, Self.lines) }
            centre = id
        }
        let budget = jump ? Self.lines : 6
        prepare(id - Self.radius - 1, budget); prepare(id + Self.radius + 1, budget)
    }
    func sample(_ s: Double, _ x: Double) -> RoadSurfaceSample {
        let f = s * Double(Self.steps), kf = floor(f), key = Int(kf), id = Int(floor(kf / Double(Self.span))), t = tile(id)
        if t.id == id && t.row == Self.lines { return Self.sample(key - id * Self.span + 1, f - kf, x, t) }
        if key != probeKey {
            for j in 0..<2 { writeRow(j, Double(key + j) / Double(Self.steps), probe) }
            probeKey = key
        }
        return Self.sample(0, f - kf, x, probe)
    }
    private static func sample(_ j: Int, _ v: Double, _ x: Double, _ t: Tile) -> RoadSurfaceSample {
        var lo = 0, hi = cols - 1
        while hi - lo > 1 { let m = (lo + hi) >> 1; if xs[m] <= x { lo = m } else { hi = m } }
        let p = max(0, min(1, (x - xs[lo]) / (xs[hi] - xs[lo])))
        let i = j * cols + lo, k = i + cols
        func R(_ i: Int) -> Double { Double(t.relief[i]) }
        func Y(_ i: Int) -> Double { Double(t.xyz[i * 3 + 1]) }
        let h0 = R(i) + p * (R(i + 1) - R(i)), h1 = R(k) + p * (R(k + 1) - R(k))
        let y0 = Y(i) + p * (Y(i + 1) - Y(i)), y1 = Y(k) + p * (Y(k + 1) - Y(k))
        let n = 8 * j
        func Q(_ o: Int) -> Double { let a = Double(t.profile[n + o]); return a + v * (Double(t.profile[n + 8 + o]) - a) }
        let edge = Q(x >= 0 ? 5 : 4), a = Q(0), b = Q(1), d = Q(2)
        func bell(_ x: Double) -> Double { exp(-x * x) }
        let rut = bell((abs(x - a) - 0.783) / 0.18) + 0.57 * bell((abs(x - b) - 0.803) / 0.215) + 0.5 * bell((abs(x - d) - 0.764) / 0.221)
        return RoadSurfaceSample(edge: edge, rut: min(1, rut), height: h0 + v * (h1 - h0), worldHeight: y0 + v * (y1 - y0))
    }
}
