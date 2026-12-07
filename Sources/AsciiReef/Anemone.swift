import Foundation
#if canImport(simd)
import simd
#endif

/// A sea anemone: arms are chains of points that sway in the surge, make
/// room for the fish and then ease back to where they grew.
final class Anemone {
    static let nodes = 12
    static let ramp: [UInt8] = Array(".:;io08".utf8)
    static let tipTint = rgb(218, 236, 255)
    static let dimTint = rgb(112, 100, 150)

    struct Arm {
        var root: V3
        var link: Float
        var rad: Float
        var bright: Float
        var ph1: Float, ph2: Float, f1: Float, f2: Float
        var rest: [V3]
        var pos: [V3]
        var prev: [V3]
        /// how far the fish has bent each point away from where it rests: it
        /// eases off over a few seconds, it does not spring back
        var bend: [V3]
    }

    var arms: [Arm] = []
    let rx: Float
    let rz: Float
    private let seabed: Seabed

    init(on seabed: Seabed, count: Int, rng: inout RNG) {
        self.seabed = seabed
        rx = seabed.rx
        rz = seabed.rz
        let n = Anemone.nodes
        for i in 0..<count {
            let lon = Float(i) * 2.39996 + rng.range(-0.25, 0.25)
            let lat = 0.06 + 1.12 * ((Float(i) + 0.5) / Float(count)).squareRoot() + rng.range(-0.05, 0.05)
            let rootX = rx * sin(lat) * cos(lon), rootZ = rz * sin(lat) * sin(lon)
            let root = V3(rootX, seabed.height(rootX, rootZ), rootZ)
            let tilt = lat * 0.5
            let dir = norm(V3(sin(tilt) * cos(lon) * 1.15, cos(tilt), sin(tilt) * sin(lon)))
            let outward = norm(V3(cos(lon), 0, sin(lon)), V3(1, 0, 0))
            let len = rng.range(0.72, 1.18)
            let curl = rng.range(-0.1, 0.3)
            var rest = [V3]()
            for k in 0..<n {
                let u = Float(k) / Float(n - 1)
                rest.append(root + dir * (len * u) + outward * (curl * len * u * u) - V3(0, 0.2 * abs(curl) * len * u * u, 0))
            }
            arms.append(Arm(
                root: root,
                link: len / Float(n - 1),
                rad: rng.range(0.06, 0.085),
                bright: rng.range(0.78, 1.0),
                ph1: rng.range(0, TAU), ph2: rng.range(0, TAU),
                f1: rng.range(0.5, 1.1), f2: rng.range(0.4, 0.9),
                rest: rest, pos: rest, prev: rest,
                bend: [V3](repeating: .zero, count: n)))
        }
    }

    func step(dt: Float, t: Float, movers: [Mover]) {
        let n = Anemone.nodes
        for a in 0..<arms.count {
            let root = arms[a].root
            let link = arms[a].link
            let rad = arms[a].rad
            let ph1 = arms[a].ph1, ph2 = arms[a].ph2
            let f1 = arms[a].f1, f2 = arms[a].f2
            for k in 1..<n {
                let u = Float(k) / Float(n - 1)
                // the surge: a slow wave that crosses the whole animal
                let s1 = sin(0.55 * t + root.x * 1.3 + root.z * 0.7 - 1.6 * u)
                let s2 = cos(0.43 * t + root.x * 0.9 - 1.3 * u + 1.0)
                let surge = V3(s1, 0.15 * s2, 0.6 * s2) * (0.17 * pow(u, 1.3))
                // and each arm feels about on its own
                let w1 = sin(t * f1 + ph1 - 2.2 * u)
                let w2 = cos(t * f2 + ph2 - 2.0 * u)
                let own = V3(w1, 0.3 * w1 * w2, w2) * (0.055 * u)
                // Soft arms in water: once bent they drift back slowly and
                // do not swing past where they rest. The bend fades on its
                // own; the arm only follows it.
                var bend = arms[a].bend[k] * exp(-dt / lerp(1.8, 2.8, u))
                var p = arms[a].pos[k]
                // water dragged along by whoever is passing
                for m in movers {
                    let near = exp(-simd_length_squared(p - m.pos) / 0.2)
                    bend += m.vel * (near * u * 0.8 * dt)
                }
                let target = arms[a].rest[k] + surge + own + bend

                let v = (p - arms[a].prev[k]) * 0.9
                arms[a].prev[k] = p
                p += v + (target - p) * lerp(0.11, 0.03, u)
                for m in movers {
                    if let q = m.pushOut(p, margin: rad) {
                        // pushed aside, and it stays aside for a while
                        let moved = (q - p) * 0.6
                        p += moved
                        bend += moved
                    }
                }
                // pressed down, it lies on the sand, not in it
                let floor = seabed.height(p.x, p.z) + rad
                if p.y < floor {
                    bend.y += floor - p.y
                    p.y = floor
                }
                let bl = simd_length(bend)
                if bl > 0.9 { bend *= 0.9 / bl }
                arms[a].bend[k] = bend
                arms[a].pos[k] = p
            }
            // links keep their length
            for k in 1..<n {
                let d = arms[a].pos[k] - arms[a].pos[k - 1]
                arms[a].pos[k] = arms[a].pos[k - 1] + norm(d) * link
            }
        }
    }

    func draw(_ buf: CellBuffer, _ cam: Camera) {
        let n = Anemone.nodes
        let K = 8
        var ring = [Vtx](repeating: Vtx(s: .zero, lum: 0, p: .zero), count: (n + 1) * K)
        var sc = [V3](repeating: .zero, count: n)
        var cl = [Float](repeating: 0, count: n)

        for a in 0..<arms.count {
            let arm = arms[a]
            let id = UInt16(100 + a)
            for k in 0..<n { sc[k] = cam.project(arm.pos[k]) }

            var tipDir = V3(0, 1, 0)
            var tipAxis = V3(0, 0, 0)
            for k in 0..<n {
                let u = Float(k) / Float(n - 1)
                let ka = max(k - 1, 0), kb = min(k + 1, n - 1)
                let T = norm(arm.pos[kb] - arm.pos[ka])
                let view = norm(cam.pos - arm.pos[k])
                let e1 = norm(simd_cross(T, view), V3(1, 0, 0))
                let e2 = simd_cross(e1, T)
                // which way the arm runs on the grid, for its outline
                let ax = sc[kb].x - sc[ka].x, ay = sc[kb].y - sc[ka].y
                let al = max((ax * ax + ay * ay).squareRoot(), 1e-4)
                let axis = V3(u, ax / al, ay / al)

                let bulb = 0.2 * exp(-pow((u - 0.9) / 0.09, 2))
                let r = arm.rad * (1 - 0.28 * u + bulb)
                let along = 0.08 + 0.92 * smooth(0.02, 0.72, u)
                let f = armFog(sc[k].z)
                cl[k] = along * arm.bright * f * 0.9
                for j in 0..<K {
                    let ang = Float(j) / Float(K) * TAU
                    let nrm = e1 * cos(ang) + e2 * sin(ang)
                    let shade = 0.5 + 0.62 * max(0, simd_dot(nrm, sideLight))
                    ring[k * K + j] = Vtx(
                        s: cam.project(arm.pos[k] + nrm * r),
                        lum: min(along * shade * arm.bright * f, 1),
                        p: axis)
                }
                if k == n - 1 {
                    tipDir = T
                    tipAxis = axis
                    // one more, smaller ring to round the tip off
                    for j in 0..<K {
                        let ang = Float(j) / Float(K) * TAU
                        let nrm = e1 * cos(ang) + e2 * sin(ang)
                        ring[n * K + j] = Vtx(
                            s: cam.project(arm.pos[k] + T * (r * 0.7) + nrm * (r * 0.72)),
                            lum: arm.bright * f * 0.9,
                            p: axis)
                    }
                }
            }

            for k in 0..<n {
                for j in 0..<K {
                    let jb = (j + 1) % K
                    let v0 = ring[k * K + j], v1 = ring[(k + 1) * K + j]
                    let v2 = ring[k * K + jb], v3 = ring[(k + 1) * K + jb]
                    buf.tri(v0, v1, v2, mat: Mat.arm, oid: id)
                    buf.tri(v2, v1, v3, mat: Mat.arm, oid: id)
                }
            }
            let last = n - 1
            let rTip = arm.rad * 0.92
            let apexS = cam.project(arm.pos[last] + tipDir * (rTip * 1.15))
            let apex = Vtx(s: apexS, lum: arm.bright * armFog(apexS.z), p: tipAxis)
            for j in 0..<K {
                buf.tri(ring[n * K + j], apex, ring[n * K + (j + 1) % K], mat: Mat.arm, oid: id)
            }

            // the centre line, a hair behind the surface
            for k in 0..<(n - 1) {
                let ax = sc[k + 1].x - sc[k].x, ay = sc[k + 1].y - sc[k].y
                let al = max((ax * ax + ay * ay).squareRoot(), 1e-4)
                var p0 = sc[k], p1 = sc[k + 1]
                p0.z += 0.01
                p1.z += 0.01
                buf.thread(p0, p1, mat: Mat.arm, oid: id, lumA: cl[k], lumB: cl[k + 1],
                           par: V3(Float(k) / Float(n - 1), ax / al, ay / al))
            }
        }
    }
}
