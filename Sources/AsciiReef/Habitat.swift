import Foundation
#if canImport(simd)
import simd
#endif

enum SceneKind: String, CaseIterable {
    case reef, aquarium, forest
    /// bare sand and the crab close up, to look at it
    case stage
    /// open water over bare sand and a jellyfish close up
    case water
}

/// What stands or grows in a scene and can be left out of it.
enum Scenery: String, CaseIterable {
    case anemone, fans, stones, grass, clam, kelp

    var scene: SceneKind {
        switch self {
        case .anemone, .fans: return .reef
        case .stones, .grass, .clam: return .aquarium
        case .kelp: return .forest
        }
    }

    var title: String {
        switch self {
        case .anemone: return "Anemone and its mound"
        case .fans: return "Red sea fans"
        case .stones: return "Stones"
        case .grass: return "Sea grass"
        case .clam: return "Clam"
        case .kelp: return "Kelp"
        }
    }
}

/// The character grid a scene is drawn into.
struct Grid {
    let cols: Int
    let rows: Int
    let cellAspect: Float
    /// Cells along a line for each one at the default character size (see `ReefRenderer.density`).
    /// What a place measures in cells takes this many times more of them, to look the same.
    var density: Float = 1

    /// width over height of the whole picture
    var aspect: Float { Float(cols) / (Float(rows) * cellAspect) }
}

/// A place the fish, the crab and the jellyfish can be put in: its floor, what stands and grows there, its water and its light.
protocol Habitat: AnyObject {
    var seabed: Seabed { get }
    var ground: CrabGround { get }
    var bounds: SwimBounds { get set }
    var cam: Camera { get }
    /// who is in the water now
    var school: [Fish] { get set }
    var crabs: [Crab] { get set }
    var drifters: [Jellyfish] { get set }
    var crabStart: V3 { get }
    /// whether there is a floor for the crab
    var walkable: Bool { get }
    var fishStart: V3 { get }
    var fishSize: Float { get }
    /// across a jellyfish's bell
    var jellySize: Float { get }
    /// which way the water as a whole is going, and how fast
    func current(_ t: Float) -> V3
    /// the water behind everything, at the top of the picture and at its bottom
    var water: (top: V3, deep: V3) { get }

    func step(dt: Float, t: Float, rng: inout RNG)
    func look(_ t: Float)
    /// Draws everything. `cast` draws the fish and the crab as an eye sees them, `silt` what they raised from the floor.
    func draw(_ buf: CellBuffer, t: Float, cast: (Camera) -> Void, silt: (Camera) -> Void)
    /// The character and colour of a cell that is water, floor or something of this place. True if it is a character of an object.
    func resolve(_ buf: CellBuffer, _ c: Int, _ r: Int, t: Float) -> Bool
    /// After every cell has its character: light that falls on whole surfaces, per cell.
    func finish(_ buf: CellBuffer, backdrop: inout [V3], t: Float)
}

extension Habitat {
    var fishSize: Float { 1.2 }
    var walkable: Bool { true }
    var jellySize: Float { Jellyfish.baseSize }
    func current(_ t: Float) -> V3 { .zero }
    var water: (top: V3, deep: V3) { (V3(0.016, 0.026, 0.050), V3(0.004, 0.006, 0.012)) }
    func finish(_ buf: CellBuffer, backdrop: inout [V3], t: Float) {}
}
