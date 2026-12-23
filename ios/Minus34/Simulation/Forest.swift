import Foundation
import simd

/// Tree/brush placement. Literal port of upstream buildForest.fillBlock (rand streams, setbacks, glades, long-route thinning).
final class Forest {
    struct Profile { var offsetX, offsetZ, radius, height: Double
        func center(_ y: Double) -> SIMD3<Double> { .init(offsetX * y / height + 0.03 * sin(y * 0.94), y, offsetZ * y / height + 0.04 * cos(y * 0.74)) } }
    /// Random per-model values of the nine tree meshes (the meshes themselves are assets).
    static var profiles: [Profile] = []
    static var seedAfterModels: UInt32 = 0

    final class Block {
        var start: Double?
        var revision = 0
        /// per model kind (0-8 trees, 9 brush, 10-13 far cards): column-major matrices + shade
        var matrices: [[simd_float4x4]] = .init(repeating: [], count: 14)
        var shades: [[Float]] = .init(repeating: [], count: 14)
        var bins: [Int: [TreeTrunk]] = [:]
    }
    static let blockLength = 36.0
    unowned let road: RoadSystem
    private(set) var blocks: [Block] = []
    private var active: Int?
    private var seed: UInt32 = 0
    private var treeCounts = [0, 0]

    init(road: RoadSystem) {
        self.road = road
        if road.endless { blocks = (0..<13).map { _ in Block() } }
        else {
            seed = Self.seedAfterModels
            var s0 = -144.0
            while s0 < Double(road.worldEnd) { let b = Block(); fill(b, s0); blocks.append(b); s0 += Self.blockLength }
            road.trunkBins.removeAll()
            for b in blocks { merge(b) }
        }
    }
    private func merge(_ b: Block) { for (k, v) in b.bins { road.trunkBins[k, default: []] += v } }

    func ensure(_ s: Double) {
        guard road.endless, s.isFinite else { return }
        let center = Int(floor(s / Self.blockLength))
        if center == active { return }
        road.trunkBins.removeAll(keepingCapacity: true)
        for j in 0..<13 {
            let index = center - 6 + j, b = blocks[((index % 13) + 13) % 13], start = Double(index) * Self.blockLength
            if b.start != start { fill(b, start) }
            merge(b)
        }
        active = center
    }

    static func treeSample(_ v: Int32) -> Double {
        var n = UInt32(bitPattern: v)
        n = (n ^ (n >> 16)) &* 2146121005
        n = (n ^ (n >> 15)) &* 2221713035
        return Double(n ^ (n >> 16)) / 4294967296
    }
    private func rand() -> Double { seed = seed &* 1664525 &+ 1013904223; return Double(seed) / 4294967296 }
    private func between(_ a: Double, _ b: Double) -> Double { a + (b - a) * rand() }
    private func int(_ n: Double) -> Int { Int(rand() * n) }
    private func setback(_ side: Double) -> Double {
        let lane = side > 0 ? 1 : 0, n = treeCounts[lane]
        treeCounts[lane] += 1
        let f = Int(floor(Double(n) / 5))
        let keep = Int(floor(5 * Self.treeSample(Int32(truncatingIfNeeded: 1831 + f + lane * 45271))))
        return n % 5 == keep ? 0 : 0.82 + 0.36 * Self.treeSample(Int32(truncatingIfNeeded: 91787 + n + lane * 33739))
    }
    private static func imul(_ a: Int, _ b: Int) -> Int32 { Int32(truncatingIfNeeded: a) &* Int32(truncatingIfNeeded: b) }

    private func fill(_ slot: Block, _ s0: Double) {
        let L = Self.blockLength, R = road, rs = Int32(bitPattern: road.seed), tau = Double.pi * 2
        slot.start = s0; slot.revision += 1
        slot.bins.removeAll(keepingCapacity: true)
        for k in 0..<14 { slot.matrices[k].removeAll(keepingCapacity: true); slot.shades[k].removeAll(keepingCapacity: true) }
        let story = R.endless && R.trackDistance(s0 + L) > 20300 && R.trackDistance(s0) < 62000
        let waveBlock = story && R.trackDistance(s0 + L) > RoadSystem.lanternWaveStart
        var treeIndex = 0, brushIndex = 0
        let block = Int((s0 / L).rounded())

        func waveStand(_ m: Double, _ side: Double, _ depth: Double) -> Bool {
            let d = m - RoadSystem.waveForestStart
            if d < 0 { return false }
            if m >= RoadSystem.waveForestFull { return true }
            let progress = smoothEdge(0, 300, d), phase = Double(R.seed % 107) * 0.041
            let sweep = d * (side < 0 ? 0.153 : 0.126) + 0.55 * sin(0.073 * d + phase + side) + (side < 0 ? -0.75 : -2.61)
            let stand = cos(sweep) + 0.22 * cos(0.211 * d + phase - side)
            if stand < 0.31 - 1.54 * smoothEdge(0, 198, d) { return false }
            return depth < 12.5 + 37.5 * progress + 1.3 * stand
        }
        func keepPlant(_ kind: Int, _ s: Double) -> Bool {
            let brush = kind == 9, index = brush ? brushIndex : treeIndex
            if brush { brushIndex += 1 } else { treeIndex += 1 }
            let density = R.lanternDensity(R.trackDistance(s), brush: brush)
            if density <= 0 || density >= 1 { return density >= 1 }
            let key = Self.imul(block, 2654435761) ^ Self.imul(index / 5, 1779033703) ^ rs ^ (brush ? 97196423 : 1013904242)
            let phase = Int(floor(5 * Self.treeSample(key))), rank = (index + phase) % 5
            return Double(rank) + Self.treeSample(key ^ Self.imul(rank + 1, 1759714724)) < 5 * density
        }
        if R.endless {
            seed = UInt32(truncatingIfNeeded: Int(Self.treeSample(Self.imul(block, 2654435761) ^ rs ^ 1220483493) * 4294967296))
            treeCounts = [block * 95 + (block > 0 ? 2 : 0), block * 95 + (block > 0 ? 1 : 0)]
        }
        func place(_ kind: Int, _ s: Double, _ side: Double, _ x: Double, _ r: Double, _ h: Double, _ shade: Double, _ y: Double = 0.34) {
            let angle = rand() * tau
            var distance = x + (kind == 9 ? 0 : setback(side))
            if waveBlock {
                let m = R.trackDistance(s)
                if !waveStand(m, side, distance) { return }
                if m < 62000 && distance < 19 && kind < 9 {
                    let inset = R.waveWoodland(m) * (1 - smoothEdge(11, 19, distance))
                    let edge = 6.57 + 0.56 * (distance - 7.08)
                    distance += (edge - distance) * inset
                    if distance < 8.05 {
                        let i = R.lampSlot(s), lamp = R.lampFixture(i)
                        let wire = side > 0 ? R.wireSite(Int(jsRound((s + 14) / 36))) : nil
                        if lamp.active && (i % 2 == 0 ? -1.0 : 1.0) == side && abs(lamp.s - s) < 1.35 || wire.map({ abs($0 - s) < 1.35 }) ?? false { distance = 8.05 }
                    }
                }
            }
            let shift = distance < 12.5 ? R.outerWidening(s, side) * min(1, (12.5 - distance) / 4) : 0
            let clearance = kind == 9 ? 0 : R.bendTreeSetback(s)
            var off = side * (distance + shift + clearance)
            var ground: RoadSurfaceSample?
            let gap = R.gladeWidth(s, side: side, planting: true)
            if gap > 0 {
                let seed2 = Int32(truncatingIfNeeded: Int(s * 15431 + x * 971 + side * 3313))
                let pick = Self.treeSample(seed2), spread = Self.treeSample(seed2 &+ 78927), open = min(1, gap / 18)
                if kind == 9 {
                    if pick < open * 0.89 { return }
                    off += side * gap * (0.57 + 0.48 * spread)
                } else {
                    if kind >= 10 { off += side * open * (3 + spread * 8) }
                    if kind < 9 && h > 0.73 && pick < 0.069 * open { off += side * gap * (0.93 + 0.26 * spread) }
                    ground = R.roadSurface(s, off: off)
                    if abs(off) - ground!.edge < gap + open * pick * 3.2 { return }
                }
            }
            if story && !waveBlock && !keepPlant(kind, s) { return }
            let level = R.roadLevel(s, off: off)
            let root = min(level + y, (ground ?? R.roadSurface(s, off: off)).worldHeight - 0.025)
            let rx = R.roadX(s) + off, worldX = R.endless ? Double(Float(rx)) : rx, wz = R.endless ? Double(Float(-s)) : -s, c = cos(angle), sn = sin(angle)
            slot.matrices[kind].append(simd_float4x4(columns: (
                SIMD4(Float(c * r), 0, Float(-sn * r), 0), SIMD4(0, Float(h), 0, 0),
                SIMD4(Float(sn * r), 0, Float(c * r), 0), SIMD4(Float(worldX), Float(root), Float(wz), 1))))
            slot.shades[kind].append(Float(shade))
            if kind != 9 {
                let l2 = 0.55 / h
                var b = SIMD3<Double>(0, 0, 0), trunk = 0.14
                if kind < 9 {
                    let p = Self.profiles[kind]
                    b = p.center(l2)
                    let flare = 1 + 0.22 * max(0, min(1, (0.65 - l2) / 0.45))
                    trunk = p.radius * (1 - l2 / p.height) * flare + 0.018
                }
                let bx = c * r * b.x + sn * r * b.z + worldX, bz = -sn * r * b.x + c * r * b.z + wz
                R.indexTrunk(TreeTrunk(x: bx, s: -bz, radius: r * trunk), into: &slot.bins)
            }
        }
        let empty = story && R.trackDistance(s0) >= 30300 && R.trackDistance(s0 + L) <= RoadSystem.waveForestStart
        if !empty { for side in [-1.0, 1.0] {
            // argument order matters: every value below consumes the shared random stream
            for j in 0..<10 {
                let s = s0 + (Double(j) + rand()) * 3.6, pine = rand() < 0.53, k = pine ? 5 + int(4) : int(5)
                let x = between(7.43, 10.63), r = between(0.72, 1.2), h = between(0.75, 1.39), t = between(0.86, 1.16)
                place(k, s, side, x, r, h, t)
            }
            for _ in 0..<7 {
                let s = s0 + between(0, 36), k = int(5), x = between(7.08, 12.21), r = between(0.3, 0.67), h = between(0.18, 0.58), t = between(0.81, 1.14)
                place(k, s, side, x, r, h, t)
            }
            for j in 0..<14 {
                let s = s0 + (Double(j) + rand()) * (36.0 / 14), k = rand() < 0.45 ? 5 + int(4) : int(5)
                let x = between(10.3, 16), r = between(0.87, 1.35), h = between(0.8, 1.57), t = between(0.49, 0.82)
                place(k, s, side, x, r, h, t)
            }
            for _ in 0..<64 {
                let s = s0 + between(0, 36), x = between(15.2, 46), k = 10 + int(4)
                let r = between(0.64, 1.54), h = between(0.6, 1.45), t = between(0.35, 0.67)
                place(k, s, side, x, r, h, t, 0.15)
            }
            for _ in 0..<22 {
                let s = s0 + between(0, 36), x = between(6.42, 12.11), r = between(0.32, 1), h = between(0.32, 1.03), t = between(0.51, 0.91)
                place(9, s, side, x, r, h, t, 0.42)
            }
        } }
        if s0 == 0 {
            place(2, 5.6, -1, 7.15, 0.58, 0.3, 1)
            place(7, 8.35, -1, 7.36, 1.15, 0.96, 1)
            place(2, 9.8, 1, 7.22, 0.67, 0.47, 0.94)
        }
    }
}
