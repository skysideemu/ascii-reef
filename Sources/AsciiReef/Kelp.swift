import Foundation
#if canImport(simd)
import simd
#endif

/// Kelp held up from above: a long thin stem from the floor to the surface, taut between the two,
/// small plump leaves all round it, their tips up, and a float swelling it here and there. It cannot
/// lean; a slow bend runs up it, as along a string, and it gives a little where something pushes through.
final class Kelp {
    static let firstOid: UInt16 = 1000
    private static let oids: UInt16 = 16
    private static let link: Float = 0.3

    struct Leaf {
        /// how far up the stem it grows, in links
        let at: Float
        /// which way round the stem
        let around: Float
        let length: Float
        /// how far it stands off the stem, as an angle
        let off: Float
    }

    struct Stem {
        let root: V3
        let length: Float
        let radius: Float
        /// 0 is the darkest green of the stand, 1 the lightest
        let shade: Float
        let kind: Int
        /// how far the bend that runs up it takes it to either side, how long a swing lasts, and where in it this stem is
        let reach: Float
        let period: Float
        let phase: Float
        let rest: [V3]
        var pos: [V3]
        var prev: [V3]
        var bend: [V3]
        let leaves: [Leaf]
        /// where it swells into a float, in links
        let floats: [Float]
    }

    private(set) var stems: [Stem] = []
    private let seabed: Seabed

    init(on seabed: Seabed) {
        self.seabed = seabed
    }

    /// One stem from the floor up to `top`. Nothing grows on it below `from`.
    func plant(at x: Float, _ z: Float, top: Float, kind: Int, from: Float, rng: inout RNG) {
        guard stems.count < 60 else { return }
        let root = V3(x, seabed.height(x, z) - 0.01, z)
        let len = max(top - root.y, 1)
        let n = min(max(Int((len / Kelp.link).rounded()), 4), 62) + 1
        let step = len / Float(n - 1)
        // it does not stand quite straight: a slight bow or two, its own
        let bow = rng.range(0.012, 0.035), waves = rng.range(1, 1.5), turn = rng.range(0, TAU), start = rng.range(0, TAU)
        let side = V3(cos(turn), 0, 0.5 * sin(turn))
        var rest = [V3]()
        for k in 0..<n {
            let u = Float(k) / Float(n - 1)
            rest.append(root + V3(0, len * u, 0) + side * (bow * sin(.pi * u) * sin(.pi * waves * u + start)))
        }
        var leaves = [Leaf]()
        var s = max((from - root.y) / step, 0.5)
        var round = rng.range(0, TAU)
        while s < Float(n - 1) - 0.2 {
            leaves.append(Leaf(at: s, around: round + rng.range(-0.3, 0.3), length: rng.range(0.09, 0.125), off: rng.range(0.3, 0.55)))
            // the next a little further up and a good way round
            s += rng.range(0.075, 0.11) / step
            round += 2.39996
        }
        var floats = [Float]()
        var f = max((from - root.y) / step, 0.5) + rng.range(0, 0.4) / step
        while f < Float(n - 1) - 0.3 {
            floats.append(f)
            f += rng.range(0.3, 0.6) / step
        }
        stems.append(Stem(root: root, length: len, radius: rng.range(0.032, 0.036), shade: rng.uni(), kind: kind,
                          reach: rng.range(0.05, 0.07), period: rng.range(7.2, 8.8),
                          // one wave crosses the forest, and each stem is a little out of step with it
                          phase: TAU * (x / 2.6 + 0.13 * z + rng.range(-0.15, 0.15)),
                          rest: rest, pos: rest, prev: rest, bend: [V3](repeating: .zero, count: n), leaves: leaves, floats: floats))
    }

    func step(dt: Float, t: Float, movers: [Mover]) {
        for a in stems.indices {
            let n = stems[a].pos.count
            let reach = stems[a].reach, period = stems[a].period, phase = stems[a].phase
            for k in 1..<(n - 1) {
                let u = Float(k) / Float(n - 1)
                // held at both ends: the middle goes furthest, and the bend climbs
                let span = sin(.pi * u)
                let wave = TAU * (t / period - u) + phase
                let second = TAU * (t / (0.62 * period) - u) + 1.7 * phase
                let sway = V3(reach * span * sin(wave) + 0.3 * reach * sin(TAU * u) * sin(second), 0, 0.6 * reach * span * cos(wave))
                var bend = stems[a].bend[k] * exp(-dt / 1.6)
                var p = stems[a].rest[k] + sway + bend
                for m in movers {
                    let near = exp(-simd_length_squared(p - m.pos) / 0.08)
                    bend += m.vel * (near * span * 0.4 * dt)
                    if let q = m.pushOut(p, margin: stems[a].radius) {
                        bend += (q - p) * 0.6
                        p = q
                    }
                }
                let far = simd_length(bend)
                if far > 0.3 { bend *= 0.3 / far }
                stems[a].bend[k] = bend
                stems[a].prev[k] = stems[a].pos[k]
                stems[a].pos[k] = p
            }
        }
    }

    // MARK: drawing

    /// what a cell is part of, with its colour: the stem, a leaf or a float
    @inline(__always) private func code(_ s: Stem, part: Int, _ u: Float) -> Float {
        min(u, 0.98) + 2 * Float(s.kind) + 8 * Float(Int(s.shade * 7.99)) + 64 * Float(part)
    }

    /// The stem at a place between two of its points, which way it runs there, and how far it has just moved.
    @inline(__always) private func along(_ s: Stem, _ at: Float) -> (p: V3, dir: V3, drift: V3) {
        let n = s.pos.count
        let k = min(max(Int(at), 0), n - 2)
        let f = at - Float(k)
        let p = s.pos[k] + (s.pos[k + 1] - s.pos[k]) * f
        let was = s.prev[k] + (s.prev[k + 1] - s.prev[k]) * f
        return (p, norm(s.pos[k + 1] - s.pos[k]), p - was)
    }

    func draw(_ buf: CellBuffer, _ cam: Camera, lamp: Float, time: Float) {
        let K = 5
        let blank = Vtx(s: .zero, lum: 0, p: .zero)
        var ring = [Vtx](repeating: blank, count: 64 * K)
        var sc = [V3](repeating: .zero, count: 64)
        var mid = [Float](repeating: 0, count: 64)
        var body = [Vtx](repeating: blank, count: 4 * K)
        let cols = Float(buf.cols), rows = Float(buf.rows)
        // the same K angles round every stem, leaf and float
        let round = (0..<K).map { j -> (c: Float, s: Float) in let a = Float(j) / Float(K) * TAU; return (cos(a), sin(a)) }

        @inline(__always) func light(_ p: V3, _ nrm: V3, _ z: Float) -> Float {
            let facing = abs(simd_dot(nrm, norm(cam.pos - p)))
            return (0.5 + 0.5 * smooth(0, lamp, p.y)) * (0.62 + 0.38 * facing) * (0.6 + 0.4 * cam.fog(z))
        }

        /// A small round body from `a` to `b`, thickest `fat` of the way along.
        func pod(_ a: V3, _ b: V3, radius: Float, fat: Float, par: V3, oid: UInt16) {
            let axis = norm(b - a)
            let centre = (a + b) * 0.5
            let view = norm(cam.pos - centre)
            let e1 = norm(simd_cross(axis, view), V3(1, 0, 0))
            let e2 = simd_cross(e1, axis)
            let z = cam.project(centre).z
            for (i, v) in [Float(0.04), fat, 0.5 + 0.5 * fat, 0.97].enumerated() {
                let r = radius * (i == 0 || i == 3 ? 0.35 : (i == 1 ? 1 : 0.8))
                let c = a + (b - a) * v
                for q in 0..<K {
                    let nrm = e1 * round[q].c + e2 * round[q].s
                    let p = c + nrm * r
                    body[i * K + q] = Vtx(s: cam.project(p), lum: light(p, nrm, z) * (0.7 + 0.3 * max(0, simd_dot(nrm, lightDir))), p: par)
                }
            }
            for i in 0..<3 {
                for q in 0..<K {
                    let qb = (q + 1) % K
                    buf.tri(body[i * K + q], body[(i + 1) * K + q], body[i * K + qb], mat: Mat.kelp, oid: oid, facing: -1)
                    buf.tri(body[i * K + qb], body[(i + 1) * K + q], body[(i + 1) * K + qb], mat: Mat.kelp, oid: oid, facing: -1)
                }
            }
        }

        for (a, s) in stems.enumerated() {
            let n = min(s.pos.count, 64)
            let id = Kelp.firstOid + UInt16(a) * Kelp.oids
            var left = Float.infinity, right = -Float.infinity
            for k in 0..<n {
                sc[k] = cam.project(s.pos[k])
                left = min(left, sc[k].x)
                right = max(right, sc[k].x)
            }
            if right < -30 || left > cols + 30 { continue }

            // the stem: round, and as thick at the top as at the bottom
            for k in 0..<n {
                let u = Float(k) / Float(n - 1)
                let T = norm(s.pos[min(k + 1, n - 1)] - s.pos[max(k - 1, 0)])
                let view = norm(cam.pos - s.pos[k])
                let e1 = norm(simd_cross(T, view), V3(1, 0, 0))
                let e2 = simd_cross(e1, T)
                let ka = max(k - 1, 0), kb = min(k + 1, n - 1)
                let ax = sc[kb].x - sc[ka].x, ay = sc[kb].y - sc[ka].y
                let al = max((ax * ax + ay * ay).squareRoot(), 1e-4)
                let par = V3(code(s, part: 0, u), ax / al, ay / al)
                mid[k] = light(s.pos[k], view, sc[k].z)
                for j in 0..<K {
                    let nrm = e1 * round[j].c + e2 * round[j].s
                    ring[k * K + j] = Vtx(s: cam.project(s.pos[k] + nrm * s.radius),
                                          lum: mid[k] * (0.55 + 0.45 * max(0, simd_dot(nrm, view))), p: par)
                }
            }
            for k in 0..<(n - 1) {
                if max(sc[k].y, sc[k + 1].y) < -2 || min(sc[k].y, sc[k + 1].y) > rows + 2 { continue }
                for j in 0..<K {
                    let jb = (j + 1) % K
                    buf.tri(ring[k * K + j], ring[(k + 1) * K + j], ring[k * K + jb], mat: Mat.kelp, oid: id, facing: -1)
                    buf.tri(ring[k * K + jb], ring[(k + 1) * K + j], ring[(k + 1) * K + jb], mat: Mat.kelp, oid: id, facing: -1)
                }
                var p0 = sc[k], p1 = sc[k + 1]
                p0.z += 0.004
                p1.z += 0.004
                buf.thread(p0, p1, mat: Mat.kelp, oid: id, lumA: mid[k] * 0.8, lumB: mid[k + 1] * 0.8, par: ring[k * K].p)
            }

            // a float is a swelling of the stem
            let beadPar = V3(code(s, part: 2, 0.5), 0, 1)
            for (j, at) in s.floats.enumerated() {
                let (p, dir, _) = along(s, at)
                let ps = cam.project(p)
                if ps.y < -4 || ps.y > rows + 4 || ps.x < -8 || ps.x > cols + 8 { continue }
                pod(p - dir * 0.05, p + dir * 0.05, radius: 1.45 * s.radius, fat: 0.3, par: beadPar, oid: id + 1 + UInt16(j % 2))
            }

            // the leaves: small, close on one another, all round, their tips up; they come after the stem a little late
            for (j, leaf) in s.leaves.enumerated() {
                let (p, dir, drift) = along(s, leaf.at)
                let ps = cam.project(p)
                if ps.y < -4 || ps.y > rows + 4 || ps.x < -8 || ps.x > cols + 8 { continue }
                let e = norm(simd_cross(dir, V3(0, 0, 1)), V3(1, 0, 0))
                let f = simd_cross(dir, e)
                let out = e * cos(leaf.around) + f * sin(leaf.around)
                let lag = drift * (-14 / max(leaf.length, 0.05))
                let rise = norm(dir * cos(leaf.off) + out * sin(leaf.off) + V3(lag.x, 0, lag.z))
                let base = p + out * (0.7 * s.radius)
                let u = leaf.at / Float(s.pos.count - 1)
                let tip = cam.project(base + rise * leaf.length)
                let from = cam.project(base)
                let dx = tip.x - from.x, dy = tip.y - from.y, dl = max((dx * dx + dy * dy).squareRoot(), 1e-4)
                pod(base, base + rise * leaf.length, radius: 0.03, fat: 0.4, par: V3(code(s, part: 1, u), dx / dl, dy / dl),
                    oid: id + 3 + UInt16(j % 13))
            }
        }
    }

    /// The character and colour of a cell of the kelp.
    static func cell(_ buf: CellBuffer, _ c: Int, _ r: Int) -> (UInt8, V3) {
        let i = r * buf.cols + c
        let p = buf.par[i], l = buf.lum[i]
        let part = min(Int(p.x / 64), 2)
        let rest = p.x - 64 * Float(part)
        let band = min(Int(rest / 8), 7)
        let inBand = rest - 8 * Float(band)
        let kind = min(Int(inBand / 2), 3)
        let shade = Float(band) / 7
        let e = buf.rim(c, r)
        let grain = 0.85 + 0.3 * hash01(c * 7 + 3, r * 13 + 1)
        switch part {
        case 0:
            // the stem: darker and browner than what grows on it, strokes running along it
            let base = lerp(Weed.tint(0.2, shade: shade, kind: kind), rgb(128, 122, 60), 0.6)
            if e.edge { return (rimGlyph(e.gx, e.gy, round: true), base * ((0.4 + 0.45 * l) * grain)) }
            return (strokeGlyph(p.y, p.z), base * ((0.6 + 0.6 * l) * grain))
        case 2:
            // a float: amber, round and bright
            let base = lerp(Weed.tint(0.9, shade: shade, kind: kind), rgb(240, 196, 84), 0.75)
            if e.edge { return (rimGlyph(e.gx, e.gy, round: true), base * (0.6 + 0.5 * l)) }
            return (l > 0.55 ? ch("@") : ch("0"), base * min(0.7 + 0.6 * l, 1.15))
        default:
            // a leaf: drawn no heavier than the stem it is on
            let base = lerp(Weed.tint(0.35 + 0.3 * shade, shade: shade, kind: kind), rgb(150, 160, 70), 0.25)
            if e.edge { return (rimGlyph(e.gx, e.gy, round: true), base * ((0.5 + 0.55 * l) * grain)) }
            return (l > 0.6 ? ch("x") : (l > 0.4 ? ch("+") : ch("=")), base * ((0.6 + 0.8 * l) * grain))
        }
    }
}
