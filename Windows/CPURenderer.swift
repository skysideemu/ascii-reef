import Dispatch

/// What the Metal shader in Renderer.swift does, on the CPU: the water, the light
/// behind the characters and the characters themselves, into BGRA pixels.
/// Without the status line: a wallpaper has none.
final class CPURenderer {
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

    /// per column of pixels: its cell (-1 outside the grid), where in it, the two cells its light comes from
    private var colCell: [Int32] = []
    private var colIn: [Int32] = []
    private var lightC0: [Int32] = []
    private var lightC1: [Int32] = []
    private var lightFx: [Float] = []
    /// per column of pixels, the part of the vignette that depends on x
    private var vignX: [Float] = []
    /// backdrop + glow, per cell, as the shader adds them
    private var light: [SIMD3<Float>] = []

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

        colCell = []; colIn = []; lightC0 = []; lightC1 = []; lightFx = []; vignX = []
        for x in 0..<w {
            let px = x - originX
            let c = px >= 0 ? px / cellW : -1
            colCell.append(Int32(c < cols ? c : -1))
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
        return true
    }

    /// One frame of `scene`, which must have been made for this grid, into `out`: width x height, BGRA, top row first.
    func draw(scene: ReefScene, into out: UnsafeMutablePointer<UInt32>) {
        guard scene.cols == cols, scene.rows == rows, !atlas.isEmpty else { return }
        let n = cols * rows
        let glowK: Float = 0.34 / 255, backK: Float = 1 / 255
        scene.glow.withUnsafeBufferPointer { g in
            scene.backdrop.withUnsafeBufferPointer { b in
                for i in 0..<n {
                    let j = i * 4
                    light[i] = SIMD3(Float(b[j]), Float(b[j + 1]), Float(b[j + 2])) * backK
                        + SIMD3(Float(g[j]), Float(g[j + 1]), Float(g[j + 2])) * glowK
                }
            }
        }
        let water = scene.water
        let (w, h, cols, rows, cw, ch, oy) = (width, height, cols, rows, cellW, cellH, originY)
        let atlasW = cw * 96
        let bands = (h + 15) / 16
        scene.cells.withUnsafeBufferPointer { cells in
        atlas.withUnsafeBufferPointer { atlas in
        light.withUnsafeBufferPointer { light in
        colCell.withUnsafeBufferPointer { colCell in
        colIn.withUnsafeBufferPointer { colIn in
        lightC0.withUnsafeBufferPointer { c0 in
        lightC1.withUnsafeBufferPointer { c1 in
        lightFx.withUnsafeBufferPointer { fx in
        vignX.withUnsafeBufferPointer { vignX in
            DispatchQueue.concurrentPerform(iterations: bands) { band in
                withUnsafeTemporaryAllocation(of: SIMD3<Float>.self, capacity: cols) { rowLight in
                    for y in band * 16..<min(band * 16 + 16, h) {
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
                        for c in 0..<cols { rowLight[c] = light[r0 + c] + (light[r1 + c] - light[r0 + c]) * fy }
                        let cellRow = py >= 0 ? py / ch : -1
                        let inRow = py - cellRow * ch
                        let hasRow = cellRow >= 0 && cellRow < rows
                        let line = out + y * w
                        for x in 0..<w {
                            let a0 = rowLight[Int(c0[x])], a1 = rowLight[Int(c1[x])]
                            var col = sea * (vignY - vignX[x]) + a0 + (a1 - a0) * fx[x]
                            let cc = Int(colCell[x])
                            if hasRow && cc >= 0 {
                                let k = (cellRow * cols + cc) * 4
                                let gi = Int(cells[k + 3])
                                if gi > 0 {
                                    let a = Float(atlas[inRow * atlasW + gi * cw + Int(colIn[x])]) * (1 / 255)
                                    if a > 0 {
                                        let ink = SIMD3(Float(cells[k]), Float(cells[k + 1]), Float(cells[k + 2])) * (1 / 255)
                                        col += (ink - col) * a
                                    }
                                }
                            }
                            col = col.clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 1)) * 255
                            line[x] = 0xFF00_0000 | UInt32(col.x + 0.5) << 16 | UInt32(col.y + 0.5) << 8 | UInt32(col.z + 0.5)
                        }
                    }
                }
            }
        }}}}}}}}}
    }
}
