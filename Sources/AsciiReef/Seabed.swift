import Foundation
#if canImport(simd)
import simd
#endif

/// The floor of a scene, as heights over a grid. Everything stands on it and it hides what is behind its crests.
final class Seabed {
    private let cell: Float
    private let x0: Float
    private let z0: Float
    private let nx: Int
    private let nz: Int
    private var grid: [Float]
    /// which stone lies at each place of the grid, 0 where it is sand; empty when there are none
    private var stones: [UInt8] = []
    let rx: Float
    let rz: Float
    /// plain sand, no anemone
    let bare: Bool

    /// A hollow something dug, with the sand it pushed aside heaped around it.
    private struct Dent { var x: Float; var z: Float; var r: Float; var depth: Float }
    private var dents: [Dent] = []
    private var dug = (x0: Float(0), x1: Float(0), z0: Float(0), z1: Float(0))

    /// The reef: dunes and a rise with the low body of the anemone on top of it.
    /// `bare`: no anemone; `level`: and the sand flat in the middle with no dune close to the eye.
    init(rx: Float, rz: Float, seed: UInt64, bare: Bool = false, level: Bool = true) {
        self.rx = rx
        self.rz = rz
        self.bare = bare
        cell = 0.06
        x0 = -12
        z0 = -12
        nx = Int(24 / cell) + 1
        nz = Int(17.4 / cell) + 1
        grid = [Float](repeating: 0, count: nx * nz)
        let ox = Float(seed % 977) * 0.37, oz = Float(seed % 613) * 0.41
        let near: Float = seed & 1 == 0 ? 1 : -1
        for j in 0..<nz {
            let z = z0 + Float(j) * cell
            // one dune close to the eye, off to a side
            let front = 0.24 * exp(-pow((z - 3.1) / 0.9, 2))
            for i in 0..<nx {
                let x = x0 + Float(i) * cell
                let e = (x * x / (rx * rx) + z * z / (rz * rz)).squareRoot()
                let dunes = 0.2 * (vnoise(x * 0.33 + ox, z * 0.26 + oz) - 0.5)
                    + 0.16 * (vnoise(x * 0.85 + oz, z * 0.7 + ox) - 0.5)
                    + 0.04 * (vnoise(x * 2.1 + ox, z * 1.7 + oz) - 0.5)
                let rise = bare ? 0 : 0.14 * exp(-e * e / 5)
                // level ground where the anemone stands
                let calm = bare && !level ? 1 : 0.25 + 0.75 * smooth(1.05, 1.9, e)
                grid[j * nx + i] = dunes * calm + rise
                    + (bare && level ? 0 : front * smooth(0.1, 0.9, near * x)) + (bare ? 0 : Seabed.body(e))
            }
        }
    }

    /// Any floor: `shape` gives its height at a place and which stone lies there, 0 for none.
    init(x: ClosedRange<Float>, z: ClosedRange<Float>, cell: Float, shape: (Float, Float) -> (Float, UInt8)) {
        rx = 0
        rz = 0
        bare = true
        self.cell = cell
        x0 = x.lowerBound
        z0 = z.lowerBound
        nx = Int((x.upperBound - x.lowerBound) / cell) + 2
        nz = Int((z.upperBound - z.lowerBound) / cell) + 2
        grid = [Float](repeating: 0, count: nx * nz)
        stones = [UInt8](repeating: 0, count: nx * nz)
        for j in 0..<nz {
            for i in 0..<nx {
                (grid[j * nx + i], stones[j * nx + i]) = shape(x0 + Float(i) * cell, z0 + Float(j) * cell)
            }
        }
    }

    /// The stone at a place, 0 where the floor is loose.
    func stone(_ x: Float, _ z: Float) -> UInt8 {
        guard !stones.isEmpty else { return 0 }
        let i = Int(clampf((x - x0) / cell + 0.5, 0, Float(nx - 1)))
        let j = Int(clampf((z - z0) / cell + 0.5, 0, Float(nz - 1)))
        return stones[j * nx + i]
    }

    /// 1 on the edge of the anemone's body, less inside it.
    @inline(__always) func spread(_ x: Float, _ z: Float) -> Float {
        guard rx > 0, !bare else { return .greatestFiniteMagnitude }
        let ex = x / rx, ez = z / rz
        return (ex * ex + ez * ez).squareRoot()
    }

    private static func body(_ e: Float) -> Float {
        (0.03 + 0.14 * max(1 - e * e, 0).squareRoot()) * smooth(1.12, 0.92, e)
    }

    func height(_ x: Float, _ z: Float) -> Float {
        let fx = clampf((x - x0) / cell, 0, Float(nx - 1) - 0.001)
        let fz = clampf((z - z0) / cell, 0, Float(nz - 1) - 0.001)
        let i = Int(fx), j = Int(fz)
        let u = fx - Float(i), v = fz - Float(j)
        let k = j * nx + i
        var h = lerp(lerp(grid[k], grid[k + 1], u), lerp(grid[k + nx], grid[k + nx + 1], u), v)
        if x > dug.x0 && x < dug.x1 && z > dug.z0 && z < dug.z1 {
            for d in dents {
                let dx = x - d.x, dz = z - d.z
                let q = (dx * dx + dz * dz) / (d.r * d.r)
                if q < 5 {
                    let rim = q.squareRoot() - 1.3
                    h += d.depth * (0.45 * exp(-6 * rim * rim) - exp(-1.5 * q))
                }
            }
        }
        return h
    }

    /// Something pokes into the sand here.
    func press(_ x: Float, _ z: Float, radius: Float, depth: Float) {
        guard stone(x, z) == 0 else { return }
        if let k = dents.firstIndex(where: { abs($0.x - x) < radius * 0.5 && abs($0.z - z) < radius * 0.5 }) {
            dents[k].depth = min(dents[k].depth + depth * 0.6, depth * 2.5)
        } else {
            if dents.count >= 24 { dents.removeFirst() }
            dents.append(Dent(x: x, z: z, r: radius, depth: depth))
        }
        fence()
    }

    /// Loose sand slumps back into what was dug.
    func relax(_ dt: Float) {
        guard !dents.isEmpty else { return }
        for k in dents.indices { dents[k].depth *= 1 - dt / 30 }
        if dents.contains(where: { $0.depth < 0.002 }) {
            dents.removeAll { $0.depth < 0.002 }
            fence()
        }
    }

    private func fence() {
        dug = (0, 0, 0, 0)
        guard let first = dents.first else { return }
        dug = (first.x, first.x, first.z, first.z)
        for d in dents {
            dug = (min(dug.x0, d.x - 2.3 * d.r), max(dug.x1, d.x + 2.3 * d.r),
                   min(dug.z0, d.z - 2.3 * d.r), max(dug.z1, d.z + 2.3 * d.r))
        }
    }

    /// How steeply it rises to the right and towards the eye.
    func slope(_ x: Float, _ z: Float) -> (x: Float, z: Float) {
        let d = cell
        return ((height(x + d, z) - height(x - d, z)) / (2 * d), (height(x, z + d) - height(x, z - d)) / (2 * d))
    }
}
