import Foundation
#if canImport(simd)
import simd
#endif

/// A giant clam: two fluted valves hinged at the bottom, open at the top, and the bright mantle that
/// fills the gap between them. It shuts when something comes close, and opens again slowly.
final class Clam {
    static let oid: UInt16 = 60
    private static let fans = 41
    private static let rays = 12
    private static let across = 6
    /// how many flutes a valve has, as waves per radian of its fan
    private static let flutes: Float = TAU / 0.45
    /// half the angle its fan opens to
    private static let fan: Float = 0.8

    let at: V3
    let reach: Float
    private let size: Float
    private let hinge: V3
    private let lean: V3
    private let face: V3
    /// half the angle between the valves
    private(set) var gape: Float = 0.46
    private var shutLeft: Float = 0
    private var nextShut: Float
    private var valves: [[V3]] = [[], []]
    private var mantle: [V3] = []
    /// the time of the last step, whose shape is worked out only when it is drawn: several steps come between two frames
    private var shapeAt: Float?

    /// `heading` turns its hinge about the vertical; `size` is how high it stands.
    init(at foot: V3, heading: Float, size: Float, rng: inout RNG) {
        self.size = size
        at = V3(foot.x, foot.y - 0.1 * size, foot.z)
        reach = 0.72 * size
        hinge = V3(cos(heading), 0, -sin(heading))
        // it sits tipped towards the glass, so its open side shows
        let front = V3(sin(heading), 0, cos(heading)), tip: Float = 0.2
        lean = V3(0, 1, 0) * cos(tip) + front * sin(tip)
        face = front * cos(tip) - V3(0, 1, 0) * sin(tip)
        nextShut = rng.range(20, 50)
        shape(0)
    }

    /// True in the moment it shuts: the water it squeezes out takes some air with it.
    func step(dt: Float, t: Float, near: [V3], rng: inout RNG) -> Bool {
        var snapped = false
        nextShut -= dt
        let close = near.contains { simd_length($0 - mouth) < 0.5 * size + 0.3 }
        if shutLeft <= 0 && gape > 0.38 && (close || nextShut <= 0) {
            shutLeft = rng.range(2.5, 4.5)
            nextShut = rng.range(50, 110)
            snapped = true
        }
        shutLeft -= dt
        if close { shutLeft = max(shutLeft, 0.6) }
        let want: Float = shutLeft > 0 ? 0.05 : 0.46 + 0.025 * sin(t * 0.5)
        gape += (want - gape) * min(1, dt * (want < gape ? 14 : 0.45))
        shapeAt = t
        return snapped
    }

    /// Where the mantle is, for letting air out of.
    var mouth: V3 { at + lean * (0.8 * size) }

    /// how far a valve bulges out along a ray, the part of it that is the same on every ray
    private static let swell = (0..<rays).map { j -> Float in
        let u = Float(j) / Float(rays - 1)
        return pow(sin(.pi * pow(u, 0.8)), 0.8)
    }

    private func shape(_ t: Float) {
        let A = Clam.fans, T = Clam.rays, M = Clam.across
        for (v, side) in [Float(1), -1].enumerated() {
            let up = lean * cos(gape) + face * (side * sin(gape))
            let out = face * (side * cos(gape)) - lean * sin(gape)
            var pts = [V3](repeating: .zero, count: A * T)
            for i in 0..<A {
                let a = (Float(i) / Float(A - 1) * 2 - 1) * Clam.fan
                let dir = up * cos(a) + hinge * sin(a)
                let flute = cos(Clam.flutes * a)
                let len = size * (0.8 + 0.2 * cos(a)) * (1 + 0.1 * flute)
                for j in 0..<T {
                    let u = Float(j) / Float(T - 1)
                    let bulge = 0.24 * Clam.swell[j] * (0.6 + 0.4 * cos(a)) + 0.09 * u * flute
                    pts[i * T + j] = at + dir * (u * len) + out * (bulge * size)
                }
            }
            valves[v] = pts
        }
        // the mantle spans the gap from lip to lip, a little way down inside, and its edge ripples
        mantle = [V3](repeating: .zero, count: A * M)
        for i in 0..<A {
            let a = (Float(i) / Float(A - 1) * 2 - 1) * Clam.fan
            // it reaches up to the lips where a flute comes down, and stays below where one stands up
            let down = Int(lerp(1, 2.4, 0.5 + 0.5 * cos(Clam.flutes * a)))
            let edgeA = valves[0][i * T + T - down], edgeB = valves[1][i * T + T - down]
            for k in 0..<M {
                let w = Float(k) / Float(M - 1)
                let rim = lerp(edgeA, edgeB, w)
                let sag = sin(.pi * w) * (0.02 + 0.012 * sin(a * 9 + t * 1.3 + w * 4)) * size
                mantle[i * M + k] = rim - lean * sag
            }
        }
    }

    func draw(_ buf: CellBuffer, _ cam: Camera, light: (V3) -> Float) {
        if let t = shapeAt {
            shape(t)
            shapeAt = nil
        }
        let A = Clam.fans, T = Clam.rays, M = Clam.across
        let foot = cam.project(at)
        for v in 0..<2 {
            let pts = valves[v]
            var V = [Vtx](repeating: Vtx(s: .zero, lum: 0, p: .zero), count: A * T)
            let centre = at + lean * (0.5 * size)
            for i in 0..<A {
                let a = (Float(i) / Float(A - 1) * 2 - 1) * Clam.fan
                let crest = 0.5 + 0.5 * cos(Clam.flutes * a)
                // the flutes run from the hinge to the lip: that is the way its strokes go
                let lip = cam.project(pts[i * T + T - 1])
                let rx = lip.x - foot.x, ry = lip.y - foot.y
                let rl = max((rx * rx + ry * ry).squareRoot(), 1e-4)
                for j in 0..<T {
                    let k = i * T + j
                    let ia = max(i - 1, 0), ib = min(i + 1, A - 1), ja = max(j - 1, 0), jb = min(j + 1, T - 1)
                    var n = norm(simd_cross(pts[ib * T + j] - pts[ia * T + j], pts[i * T + jb] - pts[i * T + ja]))
                    if simd_dot(n, pts[k] - centre) < 0 { n = -n }
                    let inside = simd_dot(n, cam.pos - pts[k]) < 0
                    var l = 0.42 + 0.45 * max(0, simd_dot(n, sideLight)) + 0.2 * max(0, n.y)
                    l *= 0.7 + 0.3 * crest
                    l *= 0.9 + 0.5 * light(pts[k]) * max(n.y, 0)
                    if inside { l = 0.3 + 0.25 * crest }
                    let s = cam.project(pts[k])
                    V[k] = Vtx(s: s, lum: min(l, 1) * (0.6 + 0.4 * cam.fog(s.z)), p: V3(inside ? 1.5 : crest, rx / rl, ry / rl))
                }
            }
            for i in 0..<(A - 1) {
                for j in 0..<(T - 1) {
                    let a = V[i * T + j], b = V[(i + 1) * T + j], c = V[i * T + j + 1], d = V[(i + 1) * T + j + 1]
                    buf.tri(a, b, c, mat: Mat.clam, oid: Clam.oid + UInt16(v))
                    buf.tri(c, b, d, mat: Mat.clam, oid: Clam.oid + UInt16(v))
                }
            }
        }
        var W = [Vtx](repeating: Vtx(s: .zero, lum: 0, p: .zero), count: A * M)
        for i in 0..<A {
            for k in 0..<M {
                let p = mantle[i * M + k]
                let s = cam.project(p)
                let w = Float(k) / Float(M - 1)
                // brightest along its two edges
                let l = (0.55 + 0.45 * abs(2 * w - 1)) * (0.75 + 0.35 * light(p))
                W[i * M + k] = Vtx(s: s, lum: min(l, 1) * (0.6 + 0.4 * cam.fog(s.z)), p: V3(2 + w, Float(i) / Float(A - 1), 0))
            }
        }
        for i in 0..<(A - 1) {
            for k in 0..<(M - 1) {
                let a = W[i * M + k], b = W[(i + 1) * M + k], c = W[i * M + k + 1], d = W[(i + 1) * M + k + 1]
                buf.tri(a, b, c, mat: Mat.clam, oid: Clam.oid + 2)
                buf.tri(c, b, d, mat: Mat.clam, oid: Clam.oid + 2)
            }
        }
    }

    /// The character and colour of a cell of the clam, drawn like the crab's shell: a filling that is heavier
    /// where it is lit, an outline at its sides, every cell a shade of its own.
    static func cell(_ buf: CellBuffer, _ c: Int, _ r: Int, t: Float) -> (UInt8, V3) {
        let i = r * buf.cols + c
        let p = buf.par[i], l = buf.lum[i]
        let grain = 0.8 + 0.4 * hash01(c * 7 + 3, r * 13 + 1)
        let ramp = Crab.ramp
        func fill(_ v: Float) -> UInt8 { ramp[min(max(Int(pow(v, 0.85) * Float(ramp.count)), 0), ramp.count - 1)] }
        if p.x >= 2 {
            // the mantle: sea-green with blue spots along it and a pale edge
            let w = p.x - 2, along = p.y * 40
            let spots = vnoise(along * 1.7 + t * 0.15, w * 5 + 3)
            var tint = lerp(rgb(24, 214, 190), rgb(70, 120, 255), smooth(0.4, 0.7, spots))
            let lip = smooth(0.3, 0.48, abs(w - 0.5))
            tint = lerp(tint, rgb(200, 255, 180), lip)
            return (fill(0.35 + 0.5 * spots + 0.3 * lip), tint * ((0.6 + 0.5 * l) * grain))
        }
        if p.x > 1.2 {
            // the inside of a valve, behind the mantle
            return (fill(0.5 * l), rgb(226, 214, 236) * ((0.3 + 0.6 * l) * grain))
        }
        // pale on the crests of the flutes, brown and dark down between them
        let crest = smooth(0.1, 0.85, p.x)
        let base = lerp(rgb(150, 96, 70), rgb(255, 238, 206), crest)
        let v = l * (0.35 + 0.65 * crest)
        let e = buf.rim(c, r)
        if e.edge && abs(e.gx) > abs(e.gy) { return (e.gx > 0 ? ch("(") : ch(")"), base * ((0.45 + 0.6 * v) * grain)) }
        return (fill(v), base * ((0.4 + 0.75 * v) * grain))
    }
}
