import Dispatch

/// What the Metal shader in Renderer.swift does, on the CPU: the water, the light
/// behind the characters and the characters themselves, into BGRA pixels.
/// Without the status line: a wallpaper has none.
final class CPURenderer {
    /// pixels, right and bottom not included
    struct Area { let left, top, right, bottom: Int }

    /// draws the 96 characters from " " on, one cell each, into a grey atlas of (cw * 96) x ch bytes
    private let makeAtlas: (_ cw: Int, _ ch: Int) -> [UInt8]
    private var atlas: [UInt8] = []

    private(set) var cellW = 0
    private(set) var cellH = 0
    private(set) var cols = 0
    private(set) var rows = 0
    private(set) var width = 0
    private(set) var height = 0
    private(set) var density: Float = 1
    private var originX = 0
    private var originY = 0
    var cellAspect: Float { cellW > 0 ? Float(cellH) / Float(cellW) : 2 }

    /// per column of pixels: where in its cell, the two cells its light comes from
    private var colIn: [Int32] = []
    private var lightC0: [Int32] = []
    private var lightC1: [Int32] = []
    private var lightFx: [Float] = []
    /// per column of pixels, the part of the vignette that depends on x
    private var vignX: [Float] = []
    /// backdrop + glow, per cell, as the shader adds them, from what is on screen
    private var light: [SIMD3<Float>] = []
    /// what each cell shows now: glyph and colour, glow, backdrop (4 bytes each)
    private var shownCells: [UInt8] = []
    private var shownGlow: [UInt8] = []
    private var shownBack: [UInt8] = []
    private var shownWater: (top: SIMD3<Float>, deep: SIMD3<Float>)?
    /// per cell: drawn again this frame
    private var dirty: [Bool] = []
    /// how much the light of a cell may drift, of 255, before it is drawn again: below what can be seen
    private let drift = 3
    private let bridged = 32

    init(makeAtlas: @escaping (_ cw: Int, _ ch: Int) -> [UInt8]) {
        self.makeAtlas = makeAtlas
    }

    /// The cell size for a target of this many pixels, as `ReefRenderer.layout` chooses it.
    @discardableResult
    func layout(width w: Int, height h: Int, scale: Float = 1, charSize: Float = 1) -> Bool {
        guard w >= 16, h >= 16 else { return false }
        let s = max(scale, 1)
        let wPt = Float(w) / s, hPt = Float(h) / s
        let base = max(Int((min(wPt / 110, hPt / 60 / 2) * s).rounded()), 4)
        let cw = max(Int((Float(base) * charSize).rounded()), 2)
        if w == width && h == height && cw == cellW && !atlas.isEmpty { return false }
        if cw != cellW || atlas.isEmpty { atlas = makeAtlas(cw, cw * 2) }
        width = w
        height = h
        density = Float(base) / Float(cw)
        cellW = cw
        cellH = cw * 2
        cols = (w + cellW - 1) / cellW
        rows = (h + cellH - 1) / cellH
        originX = Int((Float(w - cols * cellW) / 2).rounded())
        originY = Int((Float(h - rows * cellH) / 2).rounded())

        colIn = []; lightC0 = []; lightC1 = []; lightFx = []; vignX = []
        for x in 0..<w {
            let px = x - originX
            let c = px >= 0 ? px / cellW : -1
            colIn.append(Int32(px - c * cellW))
            // a linear sampler with clamp_to_edge, at texel position cf - 0.5
            let t = (Float(px) + 0.5) / Float(cellW) - 0.5
            let f = t.rounded(.down)
            lightC0.append(Int32(min(max(Int(f), 0), cols - 1)))
            lightC1.append(Int32(min(max(Int(f) + 1, 0), cols - 1)))
            lightFx.append(t - f)
            let vx = (Float(x) + 0.5) / Float(w) - 0.5
            vignX.append(0.55 * vx * vx)
        }
        light = [SIMD3<Float>](repeating: .zero, count: cols * rows)
        shownCells = []
        return true
    }

    /// Draw it all again on the next frame, as for a new scene.
    func invalidate() { shownCells = [] }

    /// One frame of `scene`, which must have been made for this grid, into `out`: width x height, BGRA,
    /// top row first. Only cells that look different from what `out` already holds are drawn again
    /// (with their neighbours, whose light they share); `out` must keep the last frame.
    /// Returns the pixels drawn again, the whole picture the first time, nothing when nothing changed.
    @discardableResult
    func draw(scene: ReefScene, into out: UnsafeMutablePointer<UInt32>) -> [Area] {
        guard scene.cols == cols, scene.rows == rows, !atlas.isEmpty else { return [] }
        let n = cols * rows
        let water = scene.water
        let all = shownCells.count != n * 4 || shownWater.map { $0.top != water.top || $0.deep != water.deep } ?? true
        if all {
            shownCells = scene.cells
            shownGlow = scene.glow
            shownBack = scene.backdrop
            shownWater = water
        }
        // a new character or colour is redrawn in its cell; new light also in the cells around,
        // whose pixels take some of it
        var newGlyph = [Bool](repeating: all, count: n)
        var newLight = newGlyph
        let tol = drift
        scene.cells.withUnsafeBufferPointer { c in
        scene.glow.withUnsafeBufferPointer { g in
        scene.backdrop.withUnsafeBufferPointer { b in
        shownCells.withUnsafeMutableBufferPointer { sc in
        shownGlow.withUnsafeMutableBufferPointer { sg in
        shownBack.withUnsafeMutableBufferPointer { sb in
            let glowK: Float = 0.34 / 255, backK: Float = 1 / 255
            for i in 0..<n {
                let j = i * 4
                if !all {
                    var glyph = false, lit = false
                    for k in j..<j + 4 {
                        if c[k] != sc[k] { glyph = true }
                        if abs(Int(g[k]) - Int(sg[k])) > tol || abs(Int(b[k]) - Int(sb[k])) > tol { lit = true }
                    }
                    if glyph {
                        newGlyph[i] = true
                        for k in j..<j + 4 { sc[k] = c[k] }
                    }
                    guard lit else { continue }
                    newLight[i] = true
                    for k in j..<j + 4 { sg[k] = g[k]; sb[k] = b[k] }
                }
                light[i] = SIMD3(Float(sb[j]), Float(sb[j + 1]), Float(sb[j + 2])) * backK
                    + SIMD3(Float(sg[j]), Float(sg[j + 1]), Float(sg[j + 2])) * glowK
            }
        }}}}}}
        if dirty.count != n { dirty = [Bool](repeating: false, count: n) }
        var rowSpan = [(Int, Int)](repeating: (Int.max, -1), count: rows)
        for r in 0..<rows {
            for c in 0..<cols {
                var d = newGlyph[r * cols + c]
                for rr in max(r - 1, 0)...min(r + 1, rows - 1) where !d {
                    for cc in max(c - 1, 0)...min(c + 1, cols - 1) where newLight[rr * cols + cc] { d = true }
                }
                dirty[r * cols + c] = d
                if d { rowSpan[r] = (min(rowSpan[r].0, c), max(rowSpan[r].1, c)) }
            }
        }
        // what to copy to the screen: the runs of redrawn cells on each line; a gap shorter than
        // `bridged` is copied along, since each copy costs more than a few cells' worth of pixels
        var areas: [Area] = []
        let (cw, ch, ox, oy, w, h) = (cellW, cellH, originX, originY, width, height)
        for r in 0..<rows where rowSpan[r].1 >= 0 {
            var c = rowSpan[r].0
            while c <= rowSpan[r].1 {
                var end = c, k = c + 1
                while k <= rowSpan[r].1 && k - end <= bridged {
                    if dirty[r * cols + k] { end = k }
                    k += 1
                }
                let a = Area(left: max(ox + c * cw, 0), top: max(oy + r * ch, 0),
                             right: min(ox + (end + 1) * cw, w), bottom: min(oy + (r + 1) * ch, h))
                if a.left < a.right && a.top < a.bottom { areas.append(a) }
                c = end + 1
                while c <= rowSpan[r].1 && !dirty[r * cols + c] { c += 1 }
            }
        }
        if all { areas = [Area(left: 0, top: 0, right: w, bottom: h)] }
        guard !areas.isEmpty else { return [] }
        let (cols, rows) = (cols, rows)
        let atlasW = cw * 96
        let one = SIMD3<Float>(repeating: 1)
        scene.cells.withUnsafeBufferPointer { cells in
        atlas.withUnsafeBufferPointer { atlas in
        light.withUnsafeBufferPointer { light in
        dirty.withUnsafeBufferPointer { dirty in
        colIn.withUnsafeBufferPointer { colIn in
        lightC0.withUnsafeBufferPointer { c0 in
        lightC1.withUnsafeBufferPointer { c1 in
        lightFx.withUnsafeBufferPointer { fx in
        vignX.withUnsafeBufferPointer { vignX in
            DispatchQueue.concurrentPerform(iterations: rows) { cellRow in
                guard rowSpan[cellRow].1 >= 0 else { return }
                withUnsafeTemporaryAllocation(of: SIMD3<Float>.self, capacity: cols) { rowLight in
                    for y in max(oy + cellRow * ch, 0)..<min(oy + (cellRow + 1) * ch, h) {
                        let uy = (Float(y) + 0.5) / Float(h)
                        let deep = smooth(0, 0.9, uy)
                        let sea = water.top + (water.deep - water.top) * deep
                        let vy = uy - 0.42
                        let vignY = 1 - 0.55 * vy * vy
                        // the light of this line of pixels, between two lines of cells
                        let py = y - oy
                        let t = (Float(py) + 0.5) / Float(ch) - 0.5
                        let f = t.rounded(.down)
                        let r0 = min(max(Int(f), 0), rows - 1) * cols, r1 = min(max(Int(f) + 1, 0), rows - 1) * cols
                        let fy = t - f
                        let lo = max(rowSpan[cellRow].0 - 1, 0), hi = min(rowSpan[cellRow].1 + 1, cols - 1)
                        for c in lo...hi { rowLight[c] = light[r0 + c] + (light[r1 + c] - light[r0 + c]) * fy }
                        let inRow = py - cellRow * ch
                        let line = out + y * w
                        for cc in rowSpan[cellRow].0...rowSpan[cellRow].1 where dirty[cellRow * cols + cc] {
                            let k = (cellRow * cols + cc) * 4
                            let gi = Int(cells[k + 3])
                            let ink = SIMD3(Float(cells[k]), Float(cells[k + 1]), Float(cells[k + 2])) * (1 / 255)
                            let glyph = inRow * atlasW + gi * cw
                            for x in max(ox + cc * cw, 0)..<min(ox + (cc + 1) * cw, w) {
                                let a0 = rowLight[Int(c0[x])], a1 = rowLight[Int(c1[x])]
                                var col = sea * (vignY - vignX[x]) + a0 + (a1 - a0) * fx[x]
                                if gi > 0 {
                                    let a = Float(atlas[glyph + Int(colIn[x])]) * (1 / 255)
                                    if a > 0 { col += (ink - col) * a }
                                }
                                // adding 1.5 * 2^23 leaves the rounded value in the low bits: no checked conversion
                                col = pointwiseMin(pointwiseMax(col, .zero), one) * 255 + 12_582_912
                                line[x] = 0xFF00_0000 | (col.x.bitPattern & 0xFF) << 16 | (col.y.bitPattern & 0xFF) << 8 | (col.z.bitPattern & 0xFF)
                            }
                        }
                    }
                }
            }
        }}}}}}}}}
        return areas
    }
}
