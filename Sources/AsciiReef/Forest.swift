import Foundation
#if canImport(simd)
import simd
#endif

/// Open water with kelp rising through it from somewhere far below: room for jellyfish.
final class Forest: Habitat {
    let seabed: Seabed
    private(set) var ground: CrabGround
    var bounds: SwimBounds
    private(set) var cam = Camera()
    var school: [Fish] = []
    var crabs: [Crab] = []
    var drifters: [Jellyfish] = []
    let crabStart = V3.zero
    let fishStart: V3
    /// the floor is too far down to be seen, or walked on
    let walkable = false
    let water = (top: V3(0.008, 0.030, 0.040), deep: V3(0.003, 0.008, 0.013))

    private struct Speck { var p: V3; var ph: Float; var sp: Float }

    private let grid: Grid
    private let kelp: Kelp
    private var specks: [Speck] = []
    private let visW: Float
    private let visH: Float
    private let eyeY: Float = 1.6
    private let top: Float

    init(grid: Grid, seed: UInt64, rng: inout RNG, hidden: Set<Scenery> = []) {
        self.grid = grid
        let aspect = grid.aspect
        if aspect >= 1 {
            visH = 3.4
            visW = visH * aspect
        } else {
            visW = 3.4
            visH = visW / aspect
        }
        cam.pos = V3(0, eyeY, 5.6)
        cam.aspect = grid.cellAspect
        cam.focal = Float(grid.rows) * cam.pos.z / visH
        cam.cx = Float(grid.cols) / 2
        cam.cy = Float(grid.rows) / 2
        top = eyeY + visH / 2
        let bottom = eyeY - visH / 2
        // deep enough for the foot of the furthest kelp to be under the picture
        let floor = eyeY - 0.85 * visH
        seabed = Seabed(x: -16...16, z: -6...4, cell: 0.5) { _, _ in (floor, 0) }
        bounds = SwimBounds(seabed: seabed, halfW: min(visW / 2, 4.5), top: top, eye: cam.pos, yLo: bottom - floor + 0.35,
                            zLo: -0.9, zHi: 0.9, home: 1, homeZ: 0.7)
        bounds.deep = visH / 2
        ground = CrabGround(seabed: seabed, halfW: visW / 2, eye: cam.pos, zBack: -1, zFront: 1, home: 1, homeZ: 0.7)
        fishStart = V3(0.25 * visW, eyeY + 0.2, 0.4)

        kelp = Kelp(on: seabed)
        // from far behind to close by, more to the sides: the middle of the picture stays open.
        // One alone or two side by side, and every one of them goes on up out of the picture.
        let stands = hidden.contains(.kelp) ? 0 : Int(clampf(visW * 2.6, 8, 18))
        for i in 0..<stands {
            let z = rng.range(-3.4, 1.5)
            let k = (cam.pos.z - z) / cam.pos.z
            let side: Float = i % 2 == 0 ? -1 : 1
            let x = side * rng.range(i < 2 ? 0.7 : 0.3, 1.08) * visW / 2 * k
            let kind = [0, 2, 0, 2, 3][rng.int(5)]
            let over = eyeY + 0.5 * visH * k + 0.5, under = eyeY - 0.5 * visH * k - 0.3
            kelp.plant(at: x, z, top: over + rng.range(0, 0.6), kind: kind, from: under, rng: &rng)
            if rng.uni() < 0.4 {
                let a = rng.range(0, TAU), apart = rng.range(0.22, 0.3)
                kelp.plant(at: x + apart * cos(a), z + 0.6 * apart * sin(a), top: over + rng.range(0, 0.6), kind: kind, from: under, rng: &rng)
            }
        }

        for _ in 0..<Int(34 * visW) {
            specks.append(Speck(p: V3(rng.range(-visW, visW), rng.range(bottom - 0.5, top + 0.5), rng.range(-3, 3.2)),
                                ph: rng.range(0, TAU), sp: rng.range(0.4, 1.6)))
        }
    }

    func current(_ t: Float) -> V3 { V3(0.008 + 0.005 * sin(t * 0.2), 0, 0) }

    func step(dt: Float, t: Float, rng: inout RNG) {
        var movers: [Mover] = []
        movers += school as [Mover]
        movers += drifters as [Mover]
        kelp.step(dt: dt, t: t, movers: movers)
        for i in specks.indices {
            var p = specks[i].p
            p.x += (0.025 + 0.012 * sin(t * 0.2 + specks[i].ph)) * dt
            p.y += (-0.01 + 0.01 * sin(t * 0.31 + specks[i].ph * 2)) * dt
            if p.x > visW { p.x -= 2 * visW }
            if p.y < eyeY - visH / 2 - 0.5 { p.y = top + 0.5 }
            specks[i].p = p
        }
    }

    func look(_ t: Float) {
        cam.pos.x = 0.25 * sin(t * 0.045)
        cam.pos.y = eyeY + 0.04 * sin(t * 0.037)
    }

    func draw(_ buf: CellBuffer, t: Float, cast: (Camera) -> Void, silt: (Camera) -> Void) {
        kelp.draw(buf, cam, lamp: top, time: t)
        cast(cam)
        let pale = rgb(120, 210, 200)
        for s in specks {
            let p = cam.project(s.p)
            if p.z < 0.6 { continue }
            let w = 0.5 + 0.5 * sin(t * s.sp + s.ph)
            let b = 0.3 + 0.7 * w * w
            buf.plot(p, b < 0.5 ? ch(".") : (b < 0.8 ? ch("+") : ch("*")), pale * (b * (0.4 + 0.5 * cam.fog(p.z))))
        }
    }

    /// Light comes down through the water in slanted lanes, strongest at the top.
    private func shafts(_ c: Int, _ r: Int, _ t: Float) -> (UInt8, V3) {
        let lane = c + r
        guard lane % 3 == 0 else { return (0, .zero) }
        let density = grid.density
        let band = vnoise(Float(lane) * 0.04 / density + t * 0.022, 8.3)
        let inten = max(0, band - 0.5) / 0.5 * smooth(Float(grid.rows), 0.15 * Float(grid.rows), Float(r))
        guard inten > 0.04, hash01(lane, floorDiv(r - Int(t * 1.2 * density), max(Int((4 * density).rounded()), 1))) < 0.5 else { return (0, .zero) }
        return (ch("/"), V3(0.16, 0.40, 0.46) * (0.2 + 0.75 * inten))
    }

    func resolve(_ buf: CellBuffer, _ c: Int, _ r: Int, t: Float) -> Bool {
        let i = r * grid.cols + c
        if buf.mat[i] == Mat.kelp {
            (buf.glyph[i], buf.color[i]) = Kelp.cell(buf, c, r)
            return true
        }
        (buf.glyph[i], buf.color[i]) = shafts(c, r, t)
        return false
    }
}
