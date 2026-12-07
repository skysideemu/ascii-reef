import Foundation
#if canImport(simd)
import simd
#endif

/// Sea grass: flat blades that are chains of points. They sway with the water, give way to
/// whoever pushes through them and ease back.
final class Weed {
    /// points along a blade
    let nodes: Int

    struct Blade {
        var root: V3
        var link: Float
        var width: Float
        /// 0 is the darkest green of the clump, 1 the lightest
        var shade: Float
        /// which grass it is: 0 green, 1 red, 2 blue-green, 3 olive
        var kind: Int
        var ph1: Float, ph2: Float, f1: Float, f2: Float
        /// which way its flat side faces at the root, and how far it turns on the way up
        var face: Float
        var twist: Float
        var rest: [V3]
        var pos: [V3]
        var prev: [V3]
        var bend: [V3]
    }

    private(set) var blades: [Blade] = []
    private let seabed: Seabed
    /// which way the gusts of the pump go
    var gustWay: Float = 1
    /// how far the water takes the blades with it, next to the grass of a tank
    var sway: Float = 1

    init(on seabed: Seabed, nodes: Int = 10) {
        self.seabed = seabed
        self.nodes = nodes
    }

    /// A clump of blades growing from about one place, fanning out a little.
    func plant(at x: Float, _ z: Float, count: Int, height: ClosedRange<Float>, spread: Float, drift: Float,
               kind: Int = 0, wide: Float = 1, limp: Float = 1, rng: inout RNG) {
        let n = nodes
        for i in 0..<count {
            let around = Float(i) * 2.39996 + rng.range(-0.3, 0.3)
            let out = spread * (0.2 + 0.8 * ((Float(i) + 0.5) / Float(count)).squareRoot())
            let rx = x + out * cos(around), rz = z + 0.6 * out * sin(around)
            let root = V3(rx, seabed.height(rx, rz) - 0.01, rz)
            let len = rng.range(height.lowerBound, height.upperBound)
            let lean = rng.range(0.02, 0.16) * limp
            let dir = norm(V3(lean * cos(around), 1, 0.5 * lean * sin(around)))
            // the tips all hang over the way the water mostly goes
            let outward = norm(V3(drift, 0, 0.25 * sin(around)))
            let curl = rng.range(0.1, 0.3) * limp
            var rest = [V3]()
            for k in 0..<n {
                let u = Float(k) / Float(n - 1)
                // limp: it goes up in a slow S and its tip hangs over
                rest.append(root + dir * (len * u) + outward * (curl * len * pow(u, 2.4) - 0.05 * len * sin(.pi * u))
                    - V3(0, 0.12 * curl * len * u * u * u, 0))
            }
            blades.append(Blade(
                root: root, link: len / Float(n - 1), width: wide * rng.range(0.032, 0.044) * (0.75 + 0.35 * min(len, 1)),
                shade: rng.uni(), kind: kind,
                ph1: rng.range(0, TAU), ph2: rng.range(0, TAU), f1: rng.range(0.14, 0.32), f2: rng.range(0.1, 0.26),
                face: rng.range(0, TAU), twist: rng.range(-2.4, 2.4),
                rest: rest, pos: rest, prev: rest, bend: [V3](repeating: .zero, count: n)))
        }
    }

    func step(dt: Float, t: Float, movers: [Mover]) {
        let n = nodes
        for a in blades.indices {
            let root = blades[a].root, link = blades[a].link
            let reach = link * Float(n - 1)
            for k in 1..<n {
                let u = Float(k) / Float(n - 1)
                // the water goes to and fro across the whole tank, and the long blades show it most
                let s1 = sin(0.21 * t + root.x * 0.9 + root.z * 0.5 - 2.2 * u)
                let s2 = cos(0.15 * t + root.x * 0.7 - 1.8 * u + 1)
                let surge = V3(s1, 0, 0.4 * s2) * (0.15 * sway * reach * pow(u, 1.6))
                let w1 = sin(t * blades[a].f1 + blades[a].ph1 - 3.2 * u)
                let w2 = cos(t * blades[a].f2 + blades[a].ph2 - 2.8 * u)
                var own = V3(w1, 0, 0.6 * w2) * (0.07 * sway * reach * u)
                // now and then the pump sends a gust through, from one end of the tank to the other
                let front = (t.truncatingRemainder(dividingBy: 40)) * 0.3 - 2.5 - root.x * gustWay
                own.x += gustWay * 0.22 * sway * reach * u * u * exp(-front * front * 0.7)
                var bend = blades[a].bend[k] * exp(-dt / lerp(2.5, 5, u))
                var p = blades[a].pos[k]
                for m in movers {
                    let near = exp(-simd_length_squared(p - m.pos) / 0.08)
                    bend += m.vel * (near * u * 0.7 * dt)
                }
                let target = blades[a].rest[k] + surge + own + bend
                let v = (p - blades[a].prev[k]) * 0.8
                blades[a].prev[k] = p
                p += v + (target - p) * lerp(0.05, 0.012, u)
                for m in movers {
                    if let q = m.pushOut(p, margin: 0.02) {
                        let moved = (q - p) * 0.6
                        p += moved
                        bend += moved
                    }
                }
                let floor = seabed.height(p.x, p.z) + 0.01
                if p.y < floor {
                    bend.y += floor - p.y
                    p.y = floor
                }
                let bl = simd_length(bend)
                if bl > 0.5 { bend *= 0.5 / bl }
                blades[a].bend[k] = bend
                blades[a].pos[k] = p
            }
            for k in 1..<n {
                let d = blades[a].pos[k] - blades[a].pos[k - 1]
                blades[a].pos[k] = blades[a].pos[k - 1] + norm(d) * link
            }
        }
    }

    /// The colour of a blade at `u` of the way up it: dark at the foot, light and yellowish at the tip.
    static func tint(_ u: Float, shade: Float, kind: Int) -> V3 {
        let tip = u * u
        switch kind {
        case 1: return lerp(lerp(rgb(190, 50, 76), rgb(232, 76, 92), shade), rgb(255, 170, 140), tip)
        case 2: return lerp(lerp(rgb(20, 150, 150), rgb(50, 196, 170), shade), rgb(160, 244, 214), tip)
        case 3: return lerp(lerp(rgb(120, 160, 56), rgb(170, 196, 70), shade), rgb(240, 246, 140), tip)
        default: return lerp(lerp(rgb(26, 160, 104), rgb(84, 206, 104), shade), rgb(210, 252, 140), tip)
        }
    }

    func draw(_ buf: CellBuffer, _ cam: Camera, lamp: Float) {
        let n = nodes
        var edge = [Vtx](repeating: Vtx(s: .zero, lum: 0, p: .zero), count: n * 3)
        var sc = [V3](repeating: .zero, count: n)
        var cl = [Float](repeating: 0, count: n)
        for (a, b) in blades.enumerated() {
            let id = UInt16(400 + a)
            for k in 0..<n { sc[k] = cam.project(b.pos[k]) }
            for k in 0..<n {
                let u = Float(k) / Float(n - 1)
                let ka = max(k - 1, 0), kb = min(k + 1, n - 1)
                let T = norm(b.pos[kb] - b.pos[ka])
                let turn = b.face + b.twist * u
                let flat = V3(cos(turn), 0, sin(turn))
                let across = norm(simd_cross(T, flat), V3(1, 0, 0))
                let nrm = simd_cross(across, T)
                let ax = sc[kb].x - sc[ka].x, ay = sc[kb].y - sc[ka].y
                let al = max((ax * ax + ay * ay).squareRoot(), 1e-4)
                // widest a third of the way up, a point at the tip
                let w = b.width * (0.55 + 0.9 * u) * (1 - pow(u, 3)) + 0.004
                // more light the nearer the lamp, and on the side that is turned to the eye
                let facing = abs(simd_dot(nrm, norm(cam.pos - b.pos[k])))
                let l = (0.5 + 0.5 * smooth(0, lamp, b.pos[k].y)) * (0.7 + 0.3 * facing) * (0.6 + 0.4 * cam.fog(sc[k].z))
                cl[k] = l
                // the half of the code a blade's colour is in: its shade, and red or green
                let code = u + 2 * Float(b.kind) + 8 * Float(Int(b.shade * 7.99))
                // a rib down its middle catches the light, and one half is turned a little away from it
                for (j, side) in [Float(-1), 0, 1].enumerated() {
                    edge[k * 3 + j] = Vtx(s: cam.project(b.pos[k] + across * (w * side) + nrm * (0.3 * w * (1 - abs(side)))),
                                          lum: l * (side == 0 ? 1 : (side < 0 ? 0.72 : 0.5)), p: V3(code, ax / al, ay / al))
                }
            }
            for k in 0..<(n - 1) {
                for j in 0..<2 {
                    let a = edge[k * 3 + j], b = edge[k * 3 + j + 1], c = edge[k * 3 + 3 + j], d = edge[k * 3 + 4 + j]
                    buf.tri(a, c, b, mat: Mat.weed, oid: id)
                    buf.tri(b, c, d, mat: Mat.weed, oid: id)
                }
                // edge on, a blade is still there
                var p0 = sc[k], p1 = sc[k + 1]
                p0.z += 0.004
                p1.z += 0.004
                buf.thread(p0, p1, mat: Mat.weed, oid: id, lumA: cl[k] * 0.7, lumB: cl[k + 1] * 0.7,
                           par: (edge[k * 3].p + edge[k * 3 + 3].p) / 2)
            }
        }
    }

    /// The character and colour of a cell of a blade.
    static func cell(_ buf: CellBuffer, _ c: Int, _ r: Int) -> (UInt8, V3) {
        let i = r * buf.cols + c
        let p = buf.par[i], l = buf.lum[i]
        let band = Int(p.x / 8)
        let rest = p.x - 8 * Float(band)
        let kind = min(Int(rest / 2), 3)
        let u = clamp01(rest - 2 * Float(kind))
        let base = tint(u, shade: Float(band) / 7, kind: kind)
        // drawn like the crab: an outline that follows its edges and a filling that is heavier where it is lit,
        // every cell a shade of its own
        let e = buf.rim(c, r)
        let grain = 0.8 + 0.4 * hash01(c * 7 + 3, r * 13 + 1)
        if e.edge {
            let g = abs(e.gx) + abs(e.gy) < 0.5 ? strokeGlyph(p.y, p.z) : rimGlyph(e.gx, e.gy, round: true)
            return (g, base * ((0.55 + 0.6 * l) * grain))
        }
        let ramp = Crab.ramp
        return (ramp[min(Int(pow(l, 0.85) * Float(ramp.count)), ramp.count - 1)], base * ((0.6 + 0.9 * l) * grain))
    }
}
