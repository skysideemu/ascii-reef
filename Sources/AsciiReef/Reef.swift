import Foundation
#if canImport(simd)
import simd
#endif

/// The open reef: an anemone on a rise in the sand, sea fans beside it, shafts of light in dark water.
final class Reef: Habitat {
    let seabed: Seabed
    let anemone: Anemone
    private(set) var ground: CrabGround
    var bounds: SwimBounds
    private(set) var cam = Camera()
    var school: [Fish] = []
    var crabs: [Crab] = []
    var drifters: [Jellyfish] = []
    let crabStart: V3
    let fishStart: V3

    private struct Snow { var p: V3; var ph: Float; var sp: Float; var drift: Float }
    private struct Bubble { var p: V3; var v: Float; var ph: Float; var size: Float; var delay: Float }
    private struct Coral { var segs: [(a: V3, b: V3)]; var tips: [V3]; var ph: Float; var tint: V3; var foot: Float }

    private let grid: Grid
    private var snow: [Snow] = []
    private var bubbles: [Bubble] = []
    private var corals: [Coral] = []
    private var nextBurst: Float = 5
    private let visW: Float
    private let visH: Float
    private let topY: Float
    /// the eye kept still, close to the sand or up in the water
    private let still: Bool

    /// `bare`: no anemone and no sea fans, the eye close to the sand; `open`: or up in the water over it.
    init(grid: Grid, seed: UInt64, rng: inout RNG, bare: Bool, open: Bool = false, hidden: Set<Scenery> = []) {
        self.grid = grid
        still = bare
        // Fit the view: a landscape screen shows more water to the sides,
        // a portrait one more water above.
        let gridAspect = grid.aspect
        let landscape = gridAspect >= 2.5 / 2.35
        let zoom: Float = open ? 1.25 : (bare ? 2.0 : 1)
        if landscape {
            visH = 2.35 / zoom
            visW = visH * gridAspect
        } else {
            visW = 2.5 / zoom
            visH = visW / gridAspect
        }
        let horizon: Float = open ? 0.9 : bare ? (landscape ? 0.3 : 0.42) : (landscape ? 0.69 : 0.74)
        cam.aspect = grid.cellAspect
        cam.focal = Float(grid.rows) * cam.pos.z / visH
        cam.cx = Float(grid.cols) / 2
        cam.cy = Float(grid.rows) * horizon
        topY = cam.pos.y + horizon * visH

        let rx = clampf(visW * 0.24, 0.7, 1.1)
        let alone = bare || hidden.contains(.anemone)
        seabed = Seabed(rx: rx, rz: 0.7, seed: seed, bare: alone, level: bare)
        anemone = Anemone(on: seabed, count: alone ? 0 : Int(36 * rx / 0.9), rng: &rng)
        bounds = SwimBounds(
            seabed: seabed,
            halfW: min(visW * 0.5, 3.8), top: min(topY, 3.6), eye: cam.pos,
            yLo: 0.30, zLo: -0.7, zHi: 1.1, home: rx, homeZ: anemone.rz)

        // as near as it comes, its feet are on the bottom row of the grid
        let rowsBelow = max(Float(grid.rows) - cam.cy - 0.5, 1)
        let zFront = clampf(cam.pos.z - 0.48 * cam.focal / rowsBelow - 0.05, 1.1, 2.0)
        ground = CrabGround(
            seabed: seabed, halfW: min(visW * 0.5, 3.8), eye: cam.pos, zBack: -1.7, zFront: zFront, home: rx, homeZ: anemone.rz)
        if bare { ground.stage = V3(0, 0, 1.3) }
        crabStart = bare ? V3(0, 0, 1.3) : V3(-0.8 * ground.reach(-1.1), 0, -1.1)
        fishStart = V3(rx * 0.9, 1.5, 0.6)

        for _ in 0..<Int(70 * max(visW, visH) / 2.7) {
            snow.append(Snow(
                p: V3(rng.range(-visW, visW), rng.range(0.05, topY + 0.3), rng.range(-3, 3.2)),
                ph: rng.range(0, TAU), sp: rng.range(0.4, 1.6), drift: rng.range(0.6, 1.4)))
        }

        // a few sea fans beside the anemone
        let spots: [Float] = bare || hidden.contains(.fans) ? [] : (landscape ? [-1.0, 1.0, -1.75] : [-1.0, 1.0])
        for side in spots {
            let x = side * (rx + rng.range(0.45, 0.8))
            if abs(x) > visW * 0.5 + 0.2 { continue }
            let footZ = rng.range(-0.3, 0.3)
            let foot = V3(x, seabed.height(x, footZ), footZ)
            corals.append(makeCoral(at: foot, height: rng.range(0.42, 0.66), rng: &rng))
            ground.posts.append(foot)
        }
    }

    private func makeCoral(at base: V3, height: Float, rng: inout RNG) -> Coral {
        var c = Coral(segs: [], tips: [], ph: rng.range(0, TAU),
                      tint: lerp(rgb(226, 62, 84), rgb(236, 96, 60), rng.uni()), foot: base.y)
        func grow(_ p: V3, _ ang: Float, _ len: Float, _ depth: Int) {
            let q = p + V3(sin(ang), cos(ang), rng.range(-0.12, 0.12)) * len
            c.segs.append((p, q))
            if depth == 0 {
                c.tips.append(q)
                return
            }
            let kids = rng.uni() < 0.25 ? 3 : 2
            for k in 0..<kids {
                let spread = (Float(k) / Float(kids - 1) - 0.5) * 1.1
                grow(q, ang * 0.75 + spread + rng.range(-0.2, 0.2), len * rng.range(0.62, 0.8), depth - 1)
            }
        }
        grow(base, rng.range(-0.15, 0.15), height * 0.3, 3)
        return c
    }

    func step(dt h: Float, t time: Float, rng: inout RNG) {
        var movers: [Mover] = []
        movers += school as [Mover]
        movers += crabs as [Mover]
        movers += drifters as [Mover]
        anemone.step(dt: h, t: time, movers: movers)
        seabed.relax(h)

        for i in 0..<snow.count {
            var s = snow[i]
            s.p.x += (0.03 * s.drift + 0.015 * sin(time * 0.2 + s.ph)) * h
            s.p.y += (-0.012 + 0.01 * sin(time * 0.31 + s.ph * 2)) * h
            if s.p.x > visW { s.p.x -= 2 * visW }
            if s.p.y < 0.03 { s.p.y = topY + 0.3 }
            snow[i] = s
        }

        if time >= nextBurst {
            nextBurst = time + rng.range(6, 15)
            var o = V3(rng.range(-bounds.halfW, bounds.halfW) * 0.9, 0.05, rng.range(-0.6, 1.4))
            o.y += seabed.height(o.x, o.z)
            var delay: Float = 0
            for _ in 0..<(4 + rng.int(6)) {
                bubbles.append(Bubble(
                    p: o + V3(rng.range(-0.05, 0.05), 0, rng.range(-0.05, 0.05)),
                    v: rng.range(0.28, 0.5), ph: rng.range(0, TAU), size: rng.range(0.15, 0.8), delay: delay))
                delay += rng.range(0.1, 0.45)
            }
        }
        var k = 0
        while k < bubbles.count {
            if bubbles[k].delay > 0 {
                bubbles[k].delay -= h
            } else {
                bubbles[k].p.y += bubbles[k].v * h
                bubbles[k].p.x += 0.07 * sin(time * 3.1 + bubbles[k].ph) * h
                bubbles[k].size += 0.06 * h
            }
            if bubbles[k].p.y > topY + 0.3 {
                bubbles.remove(at: k)
            } else {
                k += 1
            }
        }
    }

    /// the drift the specks in the water show
    func current(_ t: Float) -> V3 { V3(0.008 + 0.005 * sin(t * 0.2), 0, 0) }

    // MARK: drawing

    func look(_ time: Float) {
        // the eye drifts a little, enough for the layers to slide over each other
        cam.pos.x = still ? 0 : 0.22 * sin(time * 0.045)
        cam.pos.y = 0.45 + 0.03 * sin(time * 0.037)
    }

    func draw(_ buf: CellBuffer, t time: Float, cast: (Camera) -> Void, silt: (Camera) -> Void) {
        drawSeabed(buf)
        anemone.draw(buf, cam)
        cast(cam)
        drawCorals(buf, time)
        drawSnow(buf, time)
        silt(cam)
        drawBubbles(buf)
    }

    /// Where a point of a sea fan is now. It sways with the water and, like
    /// the arms of the anemone, goes along with the water the fish drags
    /// past. The higher up the fan, the more it gives; the foot stays put.
    @inline(__always) private func swayed(_ p: V3, _ c: Coral, _ time: Float) -> V3 {
        let up = p.y - c.foot
        let q = p + V3(0.05 * up * sin(time * 0.6 + c.ph + up * 2), 0, 0)
        var drag = V3.zero
        for fish in school { drag += fish.vel * exp(-simd_length_squared(p - fish.pos) / 0.2) }
        return q + drag * (0.5 * up)
    }

    private func drawCorals(_ buf: CellBuffer, _ time: Float) {
        for c in corals {
            for s in c.segs {
                let a = cam.project(swayed(s.a, c, time))
                let b = cam.project(swayed(s.b, c, time))
                let lit = (0.35 + 0.9 * (s.b.y - c.foot)) * cam.fog(b.z)
                buf.stroke(a, b, c.tint * min(lit, 0.85))
            }
            for (i, t) in c.tips.enumerated() {
                let p = cam.project(swayed(t, c, time) + V3(0, 0.02, 0))
                let lit = min((0.5 + 0.9 * (t.y - c.foot)) * cam.fog(p.z), 1)
                buf.plot(V3(p.x, p.y, p.z - 0.01), i % 3 == 0 ? ch("o") : ch("*"), c.tint * lit)
            }
        }
    }

    /// The seabed, column by column from the eye outwards: each step fills the rows it rises above the last.
    private func drawSeabed(_ buf: CellBuffer) {
        let cols = grid.cols, rows = grid.rows
        let k = 1 / (cam.focal * cam.aspect)
        for c in 0..<cols {
            let dx = (Float(c) + 0.5 - cam.cx) * k
            var top = rows
            var d: Float = 1.2
            while d < 13 && top > 0 {
                let wx = cam.pos.x + dx * d, wz = cam.pos.z - d
                let h = seabed.height(wx, wz)
                let row = cam.cy - (h - cam.pos.y) * cam.focal / d
                let first = max(Int((row - 0.5).rounded(.up)), 0)
                if first < top {
                    for r in first..<top {
                        let i = r * cols + c
                        buf.depth[i] = d
                        buf.mat[i] = Mat.sand
                        buf.par[i] = V3(wx, h, wz)
                    }
                    top = first
                }
                d += max(0.03, d * 0.015)
            }
        }
    }

    /// Sand at a cell of the seabed: light drifting over it, slopes lit from the left, ripple marks up close.
    private func sand(_ buf: CellBuffer, _ c: Int, _ r: Int, _ i: Int, _ time: Float) -> (UInt8, V3) {
        let cols = grid.cols
        let p = buf.par[i], zd = buf.depth[i]
        let e = seabed.spread(p.x, p.z)
        let (sx, sz) = seabed.slope(p.x, p.z)
        if e < 1 && !seabed.bare {
            // the body of the anemone: a dim grain that fades out into the sand
            let nrm = norm(V3(-sx, 1, -sz))
            let l = (0.08 + 0.16 * max(0, simd_dot(nrm, sideLight))) * smooth(1.1, 0.75, e) * armFog(zd)
            if l < 0.07 { return (0, .zero) }
            return (l > 0.15 ? ch(":") : ch("."), Anemone.dimTint * (0.22 + l))
        }
        // past about as far behind the anemone as the eye is in front of it, haze
        let fade = smooth(12.5, 7.5, zd)
        if fade <= 0 { return (0, .zero) }
        // the lit lip of a dune, where the sand behind it is a good way further off
        // (on level ground the row above is `down / (down - 1)` times as far away)
        let down = Float(r) + 0.5 - cam.cy
        let lip = r > 0 && down > 1.6 && zd < 7 && buf.mat[i - cols] == Mat.sand
            && buf.depth[i - cols] > zd * down / (down - 1) * 1.25 + 0.3
        guard c & 1 == 0 || lip else { return (0, .zero) }
        var b = 0.4 + 0.6 * vnoise(p.x * 1.25 + time * 0.07, p.z * 1.25 - time * 0.05)
        b *= clampf(0.62 + 4.5 * (0.7 * sx - 0.45 * sz), 0.12, 1.5)
        if lip { b = max(b, 0.7) * 1.25 }
        b *= 1 + 0.35 * sin(p.z * 11 + 4 * vnoise(p.x * 0.7, p.z * 0.7)) * smooth(6.5, 3.5, zd)
        b *= fade
        // it is dark under the anemone
        if !seabed.bare {
            let ex = p.x / (anemone.rx * 1.25), ez = p.z / 1.0
            b *= 0.15 + 0.85 * smooth(0.45, 1.25, (ex * ex + ez * ez).squareRoot())
        }
        for crab in crabs {
            let dx = p.x - crab.pos.x, dz = (p.z - crab.pos.z) * 1.3
            b *= 0.2 + 0.8 * smooth(0.12, 0.42, (dx * dx + dz * dz).squareRoot())
        }
        if b <= 0.1 { return (0, .zero) }
        return (b > 0.52 ? ch(":") : ch("."), V3(0.56, 0.58, 0.68) * (0.3 + 0.55 * min(b, 1.3)))
    }

    private func drawSnow(_ buf: CellBuffer, _ time: Float) {
        let blue = rgb(104, 160, 250)
        for s in snow {
            let p = cam.project(s.p)
            if p.z < 0.6 { continue }
            let w = 0.5 + 0.5 * sin(time * s.sp + s.ph)
            let b = 0.3 + 0.7 * w * w
            let g: UInt8 = b < 0.5 ? ch(".") : (b < 0.8 ? ch("+") : ch("*"))
            buf.plot(p, g, blue * (b * (0.45 + 0.55 * cam.fog(p.z))))
        }
    }

    private func drawBubbles(_ buf: CellBuffer) {
        let pale = rgb(170, 214, 255)
        for b in bubbles where b.delay <= 0 {
            let p = cam.project(b.p)
            if p.z < 0.6 { continue }
            let g: UInt8 = b.size < 0.4 ? ch(".") : (b.size < 0.75 ? ch("o") : ch("O"))
            buf.plot(p, g, pale * (0.85 * cam.fog(p.z)))
        }
    }

    /// What shows through where nothing was drawn: shafts of light.
    @inline(__always) private func background(_ c: Int, _ r: Int, _ time: Float) -> (UInt8, V3) {
        // light falls in slanted lanes; the dashes on a lane creep downwards
        // (lanes stay 3 cells apart: smaller characters draw finer lanes, while
        // the shafts they make keep their width, length and pace on screen)
        let lane = c + r
        if lane % 3 == 0 {
            let density = grid.density
            let band = vnoise(Float(lane) * 0.042 / density + time * 0.025, 3.7)
            var inten = max(0, band - 0.56) / 0.44
            inten *= smooth(cam.cy + 8 * density, cam.cy - 14 * density, Float(r))
            if inten > 0.04 {
                let shift = Int(time * 1.3 * density)
                if hash01(lane, floorDiv(r - shift, max(Int((4 * density).rounded()), 1))) < 0.5 {
                    return (ch("/"), V3(0.30, 0.37, 0.52) * (0.22 + 0.7 * inten))
                }
            }
        }
        return (0, .zero)
    }

    func resolve(_ buf: CellBuffer, _ c: Int, _ r: Int, t time: Float) -> Bool {
        let i = r * grid.cols + c
        switch buf.mat[i] {
        case Mat.empty:
            (buf.glyph[i], buf.color[i]) = background(c, r, time)
            return false

        case Mat.sand:
            var (g, col) = sand(buf, c, r, i, time)
            if g == 0 { (g, col) = background(c, r, time) }
            buf.glyph[i] = g
            buf.color[i] = col
            return false

        case Mat.arm:
            let l = buf.lum[i]
            let e = buf.rim(c, r)
            if e.edge {
                let p = buf.par[i]
                let g: UInt8
                if abs(e.gx) + abs(e.gy) < 0.5 {
                    g = strokeGlyph(p.y, p.z)
                } else {
                    g = rimGlyph(e.gx, e.gy, round: false)
                }
                let lb = max(l, 0.17)
                buf.glyph[i] = g
                buf.color[i] = lerp(Anemone.dimTint, Anemone.tipTint, smooth(0.15, 0.7, lb)) * (0.3 + 0.7 * lb)
                return true
            }
            if l < 0.09 {
                buf.glyph[i] = 0
                buf.color[i] = .zero
                return false
            }
            let k = min(Int(pow(l, 0.8) * Float(Anemone.ramp.count)), Anemone.ramp.count - 1)
            buf.glyph[i] = Anemone.ramp[k]
            buf.color[i] = lerp(Anemone.dimTint, Anemone.tipTint, smooth(0.1, 0.65, l)) * (0.3 + 0.72 * l)
            return true

        default:
            return false
        }
    }
}
