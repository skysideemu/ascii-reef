import Foundation
#if canImport(simd)
import simd
#endif

/// Something that pushes the arms of the anemone aside as it moves.
protocol Mover: AnyObject {
    var pos: V3 { get }
    var vel: V3 { get }
    func pushOut(_ p: V3, margin: Float) -> V3?
}

extension Fish: Mover {}

/// Where the crab walks: the sand around the anemone, mostly behind it, and the crown its arms grow from.
struct CrabGround {
    var seabed: Seabed
    var halfW: Float
    var eye: V3
    var zBack: Float
    var zFront: Float
    var home: Float
    var homeZ: Float
    /// the feet of the sea fans
    var posts: [V3] = []
    /// set to keep the crab to a small patch around this place, for looking at it
    var stage: V3?
    /// in a tank: the places it goes between, and how much it likes each
    var haunts: [(at: V3, spread: Float, liking: Float)] = []
    /// things too big to climb over, and how far to keep from the middle of each
    var blocks: [(at: V3, r: Float)] = []

    func spread(_ x: Float, _ z: Float) -> Float { seabed.spread(x, z) }
    func height(_ x: Float, _ z: Float) -> Float { seabed.height(x, z) }

    /// How far to either side the whole crab is still in view at this depth.
    func reach(_ z: Float) -> Float {
        max(halfW * (eye.z - z) / eye.z - 0.42, 0.3)
    }
}

/// A Sally Lightfoot crab: a flat shell on eight stepping legs and two claws it feeds with.
/// Local coordinates are (forward, up, side) in shell widths.
final class Crab: Mover {
    /// shell width in world units
    static let baseW: Float = 0.28
    private(set) var W = Crab.baseW
    let shellOid: UInt16
    let eyeOid: UInt16
    let limbOid: UInt16
    static let ramp: [UInt8] = Array(":=+x#%@".utf8)

    static let red = rgb(236, 62, 46)
    static let deep = rgb(150, 34, 48)
    static let orange = rgb(255, 136, 44)
    static let yellow = rgb(255, 218, 124)
    static let face = rgb(168, 204, 242)
    static let pale = rgb(255, 228, 216)
    static let eyeTint = rgb(255, 240, 190)
    static let pupil = rgb(74, 64, 124)

    private static let stance: Float = 0.33
    private static let upperLeg: Float = 0.50
    private static let lowerLeg: Float = 0.80
    private static let upperArm: Float = 0.30
    private static let forearm: Float = 0.32
    private static let shoulder = V3(0.38, -0.12, 0.40)
    private static let carry = V3(0.60, -0.10, 0.46)
    private static let carryAim = V3(0.25, -0.05, -1)

    private struct Leg {
        let side: Float
        /// 0 is the front leg of its side, 3 the rear one
        let rank: Int
        /// each leg has its own way with a step, a little quicker or slower than the rest
        let temper: Float
        let hip: V3
        let rest: V3
        let stride: Float
        let length: Float
        /// how far its knee leans forward, and how strongly it is bowed
        let lean: Float
        let bow: Float
        var foot = V3.zero
        var from = V3.zero
        var nudge = V3.zero
        var swing: Float = 1
        /// how high this step goes, and how long it takes next to the others
        var lift: Float = 0.045
        var slow: Float = 1
        /// how far the body gets ahead of this foot before it steps again, next to its usual stride
        var patience: Float = 1
    }

    private struct Spring {
        var x = V3.zero
        var v = V3.zero

        mutating func pull(_ to: V3, stiff: Float, damp: Float, _ dt: Float) {
            v += ((to - x) * stiff - v * (2 * damp * stiff.squareRoot())) * dt
            x += v * dt
        }
    }

    private struct Bone {
        var a: V3
        var b: V3
        var r: Float
    }

    private enum Job { case carry, reach, grip, lift, eat, wipe, clack }

    private struct Claw {
        let side: Float
        var hand: Spring
        var aim: V3
        var open: Float = 0.45
        var job = Job.carry
        var left: Float
        var total: Float = 1
        var spot = V3.zero
        var nook = V3.zero
        /// how it holds the claw while it has nothing to do with it
        var rest = V3.zero
        var slack: Float = 0.6
        var dabs = 0
        var strokes: Float = 2
        var snap: Float = 60
        /// how high and how far out it goes up when the crab is alarmed; not at all at 0
        var up: Float = 0.5
        var wide: Float = 0.8
        var clackLeft: Float = 0.6
    }

    private struct Eye {
        let side: Float
        var look: V3
        var want: V3
        /// how far the tip of its stalk leans, forward and to the side
        var stalk = Spring()
        var holdLeft: Float
        var tracking = false
        var blink: Float = 0
        var tuck: Float = 0
    }

    /// What it has just done that moves the sand or can be heard: a claw digging in or coming out
    /// of it, a foot coming down, a claw snapping shut.
    struct Stir {
        enum Kind { case dig, pull, step, snap }
        var kind: Kind
        var at: V3
        var force: Float
    }

    private var stirs: [Stir] = []

    func takeStirs() -> [Stir] {
        defer { stirs.removeAll(keepingCapacity: true) }
        return stirs
    }

    /// Legs drawn with an outline and a filling, like the claws, not as strokes.
    var outlinedLegs = false
    /// Restless in fits: for a few seconds it shifts its weight and lifts a foot or two, then it is still again.
    var lively = true
    private var fit: Float = 0
    private var fitLeft: Float = 3
    private var inFit = false

    private(set) var pos: V3
    private(set) var vel = V3.zero
    private(set) var F = V3(0, 0, 1), U = V3(0, 1, 0), S = V3(-1, 0, 0)
    private(set) var yaw: Float = .pi / 2
    private var yawRate: Float = 0
    private var speed: Float = 0
    private var slope = V3(0, 1, 0)
    private var legs: [Leg] = []
    private var claws: [Claw] = []
    private var bones: [Bone] = []
    private var eyes: [Eye] = []
    private var nextBlink: Float = 6
    /// the shell rocking on its legs: nose down, up and down, the side it leans to
    private var tilt = Spring()
    private var bodyY: Float = 0
    private var perk: Float = 0
    private var perkNow: Float = 0
    private var gape: Float = 0
    private var chewPhase: Float = 0
    private var munchLeft: Float = 0
    private var mouthLeft: Float = 5

    private var target: V3
    private var walking = false
    private var foraging = true
    private var inAnemone = false
    private var busyLeft: Float = 6
    private var legTime: Float = 0
    private var pace: Float = 0.3
    private var burstPace: Float = 0.3
    private var punt: Float = 0
    private var puntRate: Float = 2
    private var burstLeft: Float = 1.5
    private var pauseLeft: Float = 0
    private var detour: Float = 0
    private var dart: Float = 0
    private var dartLeft: Float = 0
    private var dartSpeed: Float = 0.45
    private var tiltUp: Float = 0.3
    private var threatRoll: Float = 0
    private var swingTime: Float = 0.4
    private var fidgetLeft: Float = 5
    private var settled = false
    private var flat: Float = 0
    private var tapLeft: Float = 1
    private var tapsOwed = 0
    private var stretch = false
    private var lastFidget = 5
    private var showLeft: Float = 14
    private var shuffling = false
    private var restYaw: Float = .pi / 2
    private(set) var rear: Float = 0
    private var alarmLeft: Float = 0
    private var calmFor: Float = 0
    private var chewing = false
    private var clock: Float = 0

    /// The first has the numbers the one crab always had; each other a run of its own.
    init(at start: V3, ground g: CrabGround, index: Int = 0) {
        let run = 800 + 64 * UInt16(index)
        shellOid = index == 0 ? 2 : run
        eyeOid = index == 0 ? 3 : run + 1
        limbOid = index == 0 ? 10 : run + 8
        pos = V3(start.x, g.height(start.x, start.z) + Crab.stance * W, start.z)
        bodyY = pos.y
        target = pos
        let fan: [Float] = [0.75, 0.25, -0.3, -0.8]
        let reach: [Float] = [0.56, 0.80, 0.86, 0.62]
        let length: [Float] = [0.74, 1, 0.94, 0.8]
        let lean: [Float] = [0.3, 0.1, -0.12, -0.32]
        let bow: [Float] = [0.8, 1.15, 1, 1.25]
        let hipF: [Float] = [0.30, 0.10, -0.10, -0.30]
        for side in [Float(-1), 1] {
            for i in 0..<4 {
                legs.append(Leg(
                    side: side, rank: i, temper: 0.86 + 0.28 * hash01(i * 7 + 3, side > 0 ? 11 : 5),
                    hip: V3(hipF[i], -0.04, side * 0.44),
                    rest: V3(hipF[i] + reach[i] * sin(fan[i]), 0, side * (0.44 + reach[i] * cos(fan[i]))),
                    stride: 0.09 * (0.9 + 0.07 * Float(i)), length: length[i],
                    lean: lean[i], bow: bow[i] * (side > 0 ? 1 : 0.9)))
            }
            claws.append(Claw(side: side, hand: Spring(x: Crab.carry * V3(1, 1, side)),
                              aim: Crab.carryAim * V3(1, 1, side), left: side > 0 ? 0.4 : 1.5))
            let ahead = norm(V3(1, 0.1, 0.4 * side))
            eyes.append(Eye(side: side, look: ahead, want: ahead, holdLeft: side > 0 ? 1.2 : 2.1))
        }
        for i in legs.indices { legs[i].foot = home(legs[i], g) }
    }

    /// Put down at one of the places it goes to, facing any way, with not long to stay there.
    func scatter(_ rng: inout RNG, ground g: CrabGround) {
        guard g.stage == nil else { return }
        // each errand is picked from where the last one ended: a few of them reach every place
        for k in 0..<12 {
            pickErrand(&rng, g)
            let open = !inAnemone && !g.posts.contains { simd_length(V3(target.x - $0.x, 0, target.z - $0.z)) < 0.5 }
            if open { pos = V3(target.x, pos.y, target.z) }
            if open && k >= 2 { break }
        }
        inAnemone = false
        target = pos
        yaw = rng.range(-.pi, .pi)
        pos.y = g.height(pos.x, pos.z) + Crab.stance * W
        bodyY = pos.y
        for i in legs.indices {
            legs[i].foot = home(legs[i], g)
            legs[i].from = legs[i].foot
        }
        arrive(&rng, g)
        restYaw = yaw
        busyLeft = rng.range(2, 30)
    }

    /// Grown or shrunk where it stands: the feet go down on the sand where the new legs reach, the shell at its height over them.
    func resize(_ w: Float, ground g: CrabGround) {
        guard w != W else { return }
        W = w
        for i in legs.indices {
            legs[i].foot = home(legs[i], g)
            legs[i].from = legs[i].foot
            legs[i].swing = 1
        }
        var floor: Float = 0
        for l in legs { floor += g.height(l.foot.x, l.foot.z) }
        bodyY = floor / Float(legs.count) + Crab.stance * W * (1 + 0.22 * rear + perkNow) * (1 - 0.3 * flat)
        pos.y = bodyY
    }

    @inline(__always) private func world(_ l: V3) -> V3 {
        pos + (F * l.x + U * l.y + S * l.z) * W
    }

    private func home(_ l: Leg, _ g: CrabGround) -> V3 {
        let f = V3(cos(yaw), 0, sin(yaw)), s = V3(-sin(yaw), 0, cos(yaw))
        // settled down, the feet stand further out from the hips
        let rest = l.hip + (l.rest - l.hip) * (1 + 0.3 * flat)
        var p = pos + (f * rest.x + s * rest.z) * W + vel * (swingTime * l.slow) + l.nudge
        p.y = g.height(p.x, p.z)
        return p
    }

    // MARK: what it is up to

    private func pickErrand(_ rng: inout RNG, _ g: CrabGround) {
        walking = true
        legTime = 0
        detour = 0
        pace = rng.range(0.24, 0.38)
        burstPace = pace
        burstLeft = rng.range(0.8, 2.4)
        perk = 0
        if let stage = g.stage {
            inAnemone = false
            target = stage + V3(rng.range(-0.15, 0.15), 0, rng.range(-0.12, 0.12))
            return
        }
        if !g.haunts.isEmpty {
            inAnemone = false
            // somewhere else than where it is
            let far = g.haunts.filter { simd_length(V3($0.at.x - pos.x, 0, $0.at.z - pos.z)) > 0.5 }
            var pick = rng.uni() * far.reduce(0) { $0 + $1.liking }
            let h = far.first { pick -= $0.liking; return pick <= 0 } ?? g.haunts[0]
            let x = h.at.x + rng.range(-1, 1) * h.spread, z = h.at.z + rng.range(-0.5, 0.5) * h.spread
            target = V3(clampf(x, -g.reach(z), g.reach(z)), 0, clampf(z, g.zBack, g.zFront))
            return
        }
        let r = rng.uni()
        inAnemone = r < 0.1 && !g.seabed.bare
        if inAnemone {
            // up onto the crown from behind, in among the arms
            let a = rng.range(.pi + 0.2, TAU - 0.2), e = rng.range(0.5, 0.9)
            target = V3(g.home * e * cos(a), 0, g.homeZ * e * sin(a))
            return
        }
        for _ in 0..<8 {
            if r < 0.25 {
                // out in front, right up to the glass if it likes
                let z = rng.range(min(0.95, g.zFront - 0.1), g.zFront)
                target = V3(rng.range(-1, 1) * g.reach(z), 0, z)
            } else if r < 0.47 {
                // beside the anemone, by the sea fans
                let z = rng.range(-0.8, 0.5)
                let side: Float = rng.uni() < 0.5 ? -1 : 1
                target = V3(side * rng.range(min(g.home * 1.4, g.reach(z)), g.reach(z)), 0, z)
            } else {
                // behind it: more often out on a flank, where it shows, than straight behind
                let z = rng.range(g.zBack, -g.homeZ * 1.4)
                let far = g.reach(z)
                let x = rng.uni() < 0.8 ? rng.range(min(g.home + 0.25, far), far) : rng.range(0, g.home)
                target = V3((rng.uni() < 0.5 ? -x : x), 0, z)
            }
            let d = target - pos
            if d.x * d.x + d.z * d.z > 0.5 { break }
        }
    }

    private func arrive(_ rng: inout RNG, _ g: CrabGround) {
        walking = false
        perk = 0
        // a foot or two is set down again once it has stopped
        tapsOwed = 1 + rng.int(3)
        tapLeft = rng.range(0.2, 0.6)
        if shuffling {
            shuffling = false
            return
        }
        foraging = rng.uni() < 0.7
        settled = rng.uni() < 0.3
        busyLeft = inAnemone ? rng.range(15, 30) : rng.range(40, 90)
        if g.stage != nil { busyLeft = rng.range(8, 14) }
        if !g.haunts.isEmpty { busyLeft = rng.range(16, 38) }
        fidgetLeft = rng.range(4, 10)
        restYaw = rng.range(-.pi, .pi)
    }

    /// Staying where it is: it feeds, sits a while, turns, takes a few steps to fresh sand,
    /// wipes an eye, tries a claw, stands up tall to look about, or stretches a leg.
    private func fidget(_ rng: inout RNG, _ g: CrabGround) {
        fidgetLeft = rng.range(4, 10)
        perk = 0
        var r = rng.uni()
        // never the same little thing twice running
        let kind = r < 0.15 ? 0 : (r < 0.28 ? 1 : (r < 0.36 ? 2 : (r < 0.46 ? 3 : (r < 0.54 ? 4 : 5))))
        if kind < 5 && kind == lastFidget { r = rng.range(0.54, 1) }
        lastFidget = kind
        if r < 0.15 && !inAnemone {
            let side = V3(-sin(yaw), 0, cos(yaw)) * (rng.uni() < 0.5 ? -1 : 1)
            let p = pos + side * rng.range(0.15, 0.35)
            guard abs(p.x) < g.reach(p.z), p.z > g.zBack, p.z < g.zFront, g.spread(p.x, p.z) > 1.4 else { return }
            target = V3(p.x, 0, p.z)
            walking = true
            shuffling = true
            legTime = 0
            pace = rng.range(0.15, 0.25)
            burstLeft = 3
            pauseLeft = 0
        } else if r < 0.28 {
            give(rng.int(2), .wipe, rng.range(1.3, 2.3), &rng)
        } else if r < 0.36 {
            give(rng.int(2), .clack, rng.range(0.9, 1.6), &rng)
        } else if r < 0.46 {
            perk = rng.range(0.15, 0.28)
            settled = false
        } else if r < 0.54 {
            stretch = true
            tapsOwed += 1
        } else {
            foraging = r < 0.87
            // now and then it settles low and wide for a while, then gets up again
            settled = rng.uni() < 0.4
            if rng.uni() < 0.3 { restYaw = wrapAngle(yaw + rng.range(-1.2, 1.2)) }
        }
    }

    private func give(_ k: Int, _ job: Job, _ time: Float, _ rng: inout RNG) {
        claws[k].job = job
        claws[k].left = time
        claws[k].total = time
        claws[k].strokes = Float(2 + rng.int(3))
    }

    /// No two frights look the same: how far it rears, which claws go up and how high, whether it bolts.
    private func startle(_ rng: inout RNG) {
        tiltUp = rng.range(0.2, 0.36)
        threatRoll = dart * rng.range(0, 0.12)
        let low = rng.uni() < 0.25 ? rng.int(2) : -1
        for i in claws.indices {
            claws[i].up = i == low ? 0 : rng.range(0.38, 0.62)
            claws[i].wide = rng.range(0.62, 0.9)
            claws[i].clackLeft = rng.range(0.3, 1.2)
        }
        dartLeft = rng.uni() < 0.3 ? 0 : rng.range(0.4, 0.9)
        dartSpeed = rng.range(0.3, 0.55)
    }

    /// A fish close by: claws up, a dart sideways away from it, then stock still.
    private func watch(_ fish: Fish?, _ rng: inout RNG, _ dt: Float, staged: Bool) {
        calmFor -= dt
        var near = false
        var from = V3.zero
        if let f = fish {
            let half = f.F * (0.45 * f.size)
            for p in [f.pos, f.pos + half, f.pos - half] where simd_length(p - pos) < 0.75 * (f.size / 1.2) {
                near = true
                from = p
            }
        }
        if alarmLeft > 0 {
            alarmLeft -= dt
            if !near && !staged { alarmLeft = min(alarmLeft, 0.8) }
        } else if near && calmFor <= 0 {
            alarmLeft = rng.range(2.5, 4)
            calmFor = alarmLeft + rng.range(12, 20)
            dart = simd_dot(S, pos - from) >= 0 ? 1 : -1
            startle(&rng)
        }
        rear += ((alarmLeft > 0 ? 1 : 0) - rear) * min(1, dt * 4)
    }

    /// The way to go that keeps clear of the anemone: along its edge until the way is open.
    private func around(_ dir: V3, _ g: CrabGround) -> V3 {
        let ahead = pos + dir * 0.4
        let here = g.spread(pos.x, pos.z)
        guard !inAnemone, here < 1.5 || g.spread(ahead.x, ahead.z) < 1.5 else {
            detour = 0
            return dir
        }
        let out = norm(V3(pos.x / (g.home * g.home), 0, pos.z / (g.homeZ * g.homeZ)), V3(0, 0, -1))
        let tangent = V3(-out.z, 0, out.x)
        if detour == 0 { detour = simd_dot(tangent, dir) >= 0 ? 1 : -1 }
        // the way is open again once it no longer leads inwards
        if simd_dot(dir, out) > 0.15 && here > 1.35 { return dir }
        return norm(tangent * detour + out * (1.45 - here) * 2)
    }

    func update(dt: Float, t: Float, rng: inout RNG, ground g: CrabGround, fish: Fish?) {
        clock = t
        let before = vel
        // alone, with nobody to be startled by, it shows its claws now and then anyway
        let alone = g.stage != nil || (!g.haunts.isEmpty && fish == nil)
        watch(fish, &rng, dt, staged: alone)
        if alone {
            showLeft -= dt
            if showLeft <= 0 && (g.stage != nil || !walking) {
                showLeft = g.stage != nil ? rng.range(16, 24) : rng.range(35, 70)
                alarmLeft = 3
                dart = rng.uni() < 0.5 ? 1 : -1
                startle(&rng)
            }
        }

        // a place another has taken is given up for the nearest free one
        if walking {
            for b in g.blocks {
                let off = V3(target.x - b.at.x, 0, target.z - b.at.z), gap = simd_length(off)
                if gap < b.r {
                    let away = gap > 1e-3 ? off / gap : norm(V3(pos.x - b.at.x, 0, pos.z - b.at.z), V3(1, 0, 0))
                    target = V3(b.at.x, target.y, b.at.z) + away * b.r
                }
            }
        }
        var to = V3(target.x - pos.x, 0, target.z - pos.z)
        var dist = simd_length(to)
        if walking {
            legTime += dt
            if dist < 0.06 || legTime > (g.haunts.isEmpty ? 90 : 25) { arrive(&rng, g) }
        } else if rear < 0.3 {
            busyLeft -= dt
            fidgetLeft -= dt
            if busyLeft <= 0 {
                pickErrand(&rng, g)
            } else if fidgetLeft <= 0 {
                fidget(&rng, g)
            }
            to = V3(target.x - pos.x, 0, target.z - pos.z)
            dist = simd_length(to)
        }

        var dir = dist > 1e-4 ? to / dist : V3(1, 0, 0)
        var wantYaw = restYaw
        var wantSpeed: Float = 0
        if walking && rear < 0.3 {
            dir = around(dir, g)
            for post in g.posts {
                let off = V3(pos.x - post.x, 0, pos.z - post.z), gap = simd_length(off)
                if gap < 0.5 && gap > 1e-4 { dir = norm(dir + off * ((0.5 - gap) * 6 / gap), dir) }
            }
            for b in g.blocks {
                let off = V3(pos.x - b.at.x, 0, pos.z - b.at.z), gap = simd_length(off)
                if gap < b.r && gap > 1e-4 { dir = norm(dir + off * ((b.r - gap) * 6 / gap), dir) }
            }
            // side on to the way it is going, whichever way round is the smaller turn
            let a = atan2(dir.z, dir.x)
            func turn(_ y: Float) -> Float { abs(wrapAngle(y - yaw)) }
            wantYaw = turn(a + .pi / 2) < turn(a - .pi / 2) ? a + .pi / 2 : a - .pi / 2
            // a run, then stock still for a moment, then another run: a hop or a long one, slow or fast
            if pauseLeft > 0 {
                pauseLeft -= dt
                if pauseLeft <= 0 { perk = 0 }
            } else {
                burstLeft -= dt
                if burstLeft <= 0 {
                    pauseLeft = rng.uni() < 0.25 ? rng.range(0.15, 0.4) : rng.range(0.5, 2.6)
                    burstLeft = rng.uni() < 0.3 ? rng.range(0.25, 0.6) : rng.range(0.8, 2.4)
                    burstPace = pace * rng.range(0.55, 1.2)
                    // it may stop up on its toes to look about, or ducked
                    let r = rng.uni()
                    perk = pauseLeft < 0.5 ? 0 : (r < 0.3 ? rng.range(0.1, 0.25) : (r < 0.45 ? -0.15 : 0))
                }
                wantSpeed = clampf(dist * 1.5, 0.05, burstPace)
                if wantSpeed > 0.2 {
                    // at a run under water it punts: a shove off the sand, then a glide
                    punt += dt * puntRate
                    if punt >= 1 {
                        punt -= 1
                        puntRate = 1 / rng.range(0.4, 0.8)
                        tilt.v.y += 0.3
                    }
                    wantSpeed *= 1 + 0.4 * cos(punt * TAU)
                }
            }
        }
        let turning: Float = walking ? 1.5 : 0.7
        let wantRate = clampf(wrapAngle(wantYaw - yaw) * 2.5, -turning, turning)
        yawRate += (wantRate - yawRate) * min(1, dt * 5)
        yaw = wrapAngle(yaw + yawRate * dt)

        let flatS = V3(-sin(yaw), 0, cos(yaw))
        // it only runs sideways: until it has turned, it stays put
        wantSpeed *= smooth(0.75, 0.97, abs(simd_dot(flatS, dir)))
        speed += (wantSpeed - speed) * min(1, dt * 6)
        vel = dir * speed
        if dartLeft > 0 {
            dartLeft -= dt
            let p = pos + flatS * (dart * 0.1)
            if abs(p.x) < g.reach(p.z) + 0.2, p.z < g.zFront, p.z > g.zBack {
                vel = flatS * (dart * dartSpeed * smooth(0, 0.15, dartLeft))
            }
        }
        pos += vel * dt
        if !g.haunts.isEmpty {
            // it stays where the glass shows it
            pos.x = clampf(pos.x, -g.reach(pos.z), g.reach(pos.z))
            pos.z = clampf(pos.z, g.zBack, g.zFront)
        }

        fitLeft -= dt
        if fitLeft <= 0 {
            inFit.toggle()
            fitLeft = inFit ? rng.range(3, 8) : rng.range(9, 28)
        }
        fit += ((lively && inFit ? 1 : 0) - fit) * min(1, dt * 1.5)
        if fit > 0.01 && speed < 0.02 && rear < 0.3 {
            pos += flatS * (0.04 * fit * (vnoise(t * 0.6, 1.3) - 0.5) * dt)
            yaw += 0.1 * fit * (vnoise(t * 0.45, 7.9) - 0.5) * dt
        }
        stepLegs(dt, &rng, g)

        // it sinks down slowly and is up at once
        let low = !walking && rear < 0.3 && perk <= 0 && (settled || !foraging)
        flat += ((low ? 1 : 0) - flat) * min(1, dt * (low ? 1.2 : 4))
        perkNow += (perk - perkNow) * min(1, dt * 3)
        var floor: Float = 0
        for l in legs { floor += g.height(l.foot.x, l.foot.z) }
        let wantY = floor / Float(legs.count)
            + Crab.stance * W * (1 + 0.22 * rear + perkNow) * (1 - 0.3 * flat)
        bodyY += (wantY - bodyY) * min(1, dt * 6)

        // the shell goes with what the claws are doing, and is thrown back when the legs start or stop
        var lean = V3(0, 0, threatRoll * rear)
        for c in claws {
            if c.job == .reach || c.job == .grip { lean += V3(0.11, -0.05, 0.12 * c.side) }
            if c.job == .wipe { lean += V3(-0.04, 0, -0.06 * c.side) }
        }
        if fit > 0.01 {
            lean += V3(0.13 * (vnoise(t * 0.5, 2.7) - 0.5), 0.04 * (vnoise(t * 0.7, 4.4) - 0.5),
                       0.13 * (vnoise(t * 0.45, 6.1) - 0.5)) * fit
        }
        let push = (vel - before) / W
        tilt.v += V3(simd_dot(push, F), 0, -simd_dot(push, S)) * 0.5
        tilt.pull(lean, stiff: 40, damp: 0.45, dt)
        tilt.x = simd_clamp(tilt.x, V3(repeating: -0.3), V3(repeating: 0.3))
        pos.y = bodyY + tilt.x.y * W

        let e: Float = 0.12
        let n = norm(V3(g.height(pos.x - e, pos.z) - g.height(pos.x + e, pos.z), 2 * e,
                        g.height(pos.x, pos.z - e) - g.height(pos.x, pos.z + e)))
        slope += (n - slope) * min(1, dt * 3)
        let up = norm(slope)
        let fwd = norm(V3(cos(yaw), 0, sin(yaw)) - up * simd_dot(V3(cos(yaw), 0, sin(yaw)), up), V3(0, 0, 1))
        // rearing up lifts the front
        let tip = tiltUp * rear - tilt.x.x
        F = fwd * cos(tip) + up * sin(tip)
        let level = up * cos(tip) - fwd * sin(tip)
        U = level * cos(tilt.x.z) + simd_cross(F, level) * sin(tilt.x.z)
        S = simd_cross(F, U)

        moveClaws(dt, &rng, g)
        moveEyes(dt, &rng, fish, V3(simd_dot(push, F), 0, simd_dot(push, S)))
        layBones()

        // the plates over its mouth work while it eats and for a moment after, and now and then for nothing
        mouthLeft -= dt
        if mouthLeft <= 0 {
            mouthLeft = rng.range(4, 14)
            munchLeft = max(munchLeft, rng.range(0.3, 0.9))
        }
        munchLeft -= dt
        var agape: Float = 0
        if chewing || munchLeft > 0 {
            chewPhase += dt * (8 + 7 * vnoise(t * 0.8, 9.1))
            agape = (chewing ? 1 : 0.55) * (0.5 + 0.5 * sin(chewPhase))
        }
        gape += (agape - gape) * min(1, dt * 20)
    }

    /// Each eye looks about on its own; its stalk leans the way it looks and whips when the crab starts or stops.
    private func moveEyes(_ dt: Float, _ rng: inout RNG, _ fish: Fish?, _ push: V3) {
        var prey: V3?
        if let f = fish, simd_length(f.pos - pos) < 1.5 {
            let d = f.pos - pos
            prey = norm(V3(simd_dot(d, F), simd_dot(d, U), simd_dot(d, S)))
        }
        nextBlink -= dt
        if nextBlink <= 0 {
            nextBlink = rng.range(4, 11)
            eyes[rng.int(2)].blink = 1
        }
        let going = simd_dot(vel, S)
        for i in eyes.indices {
            var e = eyes[i]
            let job = claws[i].job
            e.blink = max(0, e.blink - dt * 1.6)
            e.tuck += ((job == .wipe ? 0.45 : 0) - e.tuck) * min(1, dt * 6)
            e.holdLeft -= dt
            if alarmLeft > 0 && prey != nil { e.tracking = true }
            if e.holdLeft <= 0 {
                e.holdLeft = rng.uni() < 0.3 ? rng.range(0.25, 0.7) : rng.range(0.8, 3.5)
                e.tracking = prey != nil && rng.uni() < 0.65
                if abs(going) > 0.05 && rng.uni() < 0.7 {
                    e.want = norm(V3(rng.range(0, 0.6), rng.range(-0.1, 0.3), going > 0 ? 1 : -1))
                } else if (job == .reach || job == .grip) && rng.uni() < 0.6 {
                    e.want = norm(V3(0.7, -0.6, 0.35 * e.side))
                } else {
                    // mostly out to its own side, sometimes across
                    let a = rng.range(-0.5, 2.0) * e.side
                    e.want = norm(V3(cos(a), rng.range(-0.25, 0.7), sin(a)))
                }
            }
            if e.tracking, let p = prey { e.want = p }
            e.look = norm(e.look + (e.want - e.look) * min(1, dt * 10), e.want)
            var lean = V3(0.07 * e.look.x, 0, 0.11 * e.look.z)
            if job == .wipe { lean += V3(-0.05, 0, -0.05 * e.side) }
            e.stalk.v -= push * 0.5
            e.stalk.pull(lean, stiff: 70, damp: 0.3, dt)
            e.stalk.x = simd_clamp(e.stalk.x, V3(repeating: -0.17), V3(repeating: 0.17))
            eyes[i] = e
        }
    }

    /// Two sets of four take turns: a foot stays where it was put until the body has left it behind.
    private func stepLegs(_ dt: Float, _ rng: inout RNG, _ g: CrabGround) {
        let pace = simd_length(vel)
        tapLeft -= dt
        if (fit > 0.5 || tapsOwed > 0) && pace < 0.02 && tapLeft <= 0 && !legs.contains(where: { $0.swing < 1 }) {
            tapLeft = tapsOwed > 0 ? rng.range(0.2, 0.7) : rng.range(0.3, 1.2)
            tapsOwed = max(tapsOwed - 1, 0)
            let k = rng.int(legs.count)
            var l = legs[k]
            if stretch {
                // one leg out to the side, held up, and slowly down again
                stretch = false
                l.nudge = norm(V3(l.foot.x - pos.x, 0, l.foot.z - pos.z)) * 0.04
                l.lift = 0.11
                l.slow = 2.4
            } else {
                l.nudge = V3(rng.range(-0.035, 0.035), 0, rng.range(-0.035, 0.035))
                l.lift = rng.range(0.04, 0.08)
                l.slow = rng.range(1, 1.5)
            }
            l.from = l.foot
            l.swing = 0
            legs[k] = l
        }
        let longer = 1 + 1.2 * min(pace / 0.4, 1)
        swingTime = clampf(0.07 * longer / max(pace, 0.02), 0.12, 0.4)
        // the legs on the side it is going to reach out and pull, those behind push it along
        let going = clampf(simd_dot(vel, S) / 0.1, -1, 1)
        var down = legs.filter { $0.swing >= 1 }.count
        var standing = [legs[..<4].filter { $0.swing >= 1 }.count, legs[4...].filter { $0.swing >= 1 }.count]
        let fewest = pace > 0.2 ? 3 : (pace > 0.08 ? 4 : 5)
        for i in legs.indices {
            var l = legs[i]
            let lead = going * l.side
            // a foot goes no further from its hip than the leg is long
            let hip = world(l.hip)
            let most = (Crab.upperLeg + Crab.lowerLeg) * l.length * W
            var h = home(l, g)
            let out = V3(h.x - hip.x, 0, h.z - hip.z), far = simd_length(out)
            let room = max(0.81 * most * most - (hip.y - h.y) * (hip.y - h.y), 0.0004).squareRoot()
            if far > room {
                h = V3(hip.x + out.x * room / far, 0, hip.z + out.z * room / far)
                h.y = g.height(h.x, h.z)
            }
            if l.swing >= 1 {
                let dx = h.x - l.foot.x, dz = h.z - l.foot.z
                let off = (dx * dx + dz * dz).squareRoot()
                let stride = l.stride * longer * l.patience * (1 - 0.15 * lead)
                // not while the leg next to it or its opposite number is in the air, or too few would be left standing
                let block = i < 4 ? 0 : 4
                var free = down > fewest && standing[i / 4] > (pace > 0.2 ? 1 : 2) && legs[(i + 4) % 8].swing >= 0.7
                if l.rank > 0 && legs[block + l.rank - 1].swing < 0.7 { free = false }
                if l.rank < 3 && legs[block + l.rank + 1].swing < 0.7 { free = false }
                // a leg at full stretch has to step whatever the others are doing, as long as something holds that side up
                let taut = simd_length(l.foot - hip) > 0.94 * most && off > 0.02
                let must = (taut || off > 2.2 * l.stride * longer) && down > 3 && standing[i / 4] > 1
                if (off > stride && free) || must {
                    l.from = l.foot
                    l.swing = 0
                    down -= 1
                    standing[i / 4] -= 1
                    // no two steps alike: a leading leg is lifted high and reaches, a trailing one barely clears the sand
                    l.lift = rng.range(0.03, 0.062) * (1 + 0.45 * lead)
                    l.slow = rng.range(0.85, 1.2) * (1 + 0.25 * lead) * l.temper
                    if l.rank == 3 && lead < 0 { l.lift *= 0.6 }
                    if pace > 0.2 && rng.uni() < 0.22 {
                        // carried through the water for a beat while the others do the work
                        l.slow *= 1.6
                        l.lift *= 1.5
                    }
                    let loose: Float = pace < 0.08 ? 0.03 : 0.012
                    l.nudge = V3(rng.range(-loose, loose), 0, rng.range(-loose, loose))
                        + S * (l.side * 0.02 * max(lead, 0))
                    l.nudge.y = 0
                }
            }
            if l.swing < 1 {
                l.swing = min(1, l.swing + dt / (swingTime * l.slow))
                l.foot = lerp(l.from, h, smooth(0, 1, l.swing)) + V3(0, l.lift * sin(.pi * l.swing), 0)
                if l.swing >= 1 {
                    down += 1
                    standing[i / 4] += 1
                    // now and then a foot is not happy where it landed and is put down again at once
                    l.patience = pace > 0.05 && rng.uni() < 0.1 ? 0.3 : rng.range(0.8, 1.3)
                    // each foot that lands jolts the shell a little
                    let hard = min(1, 0.3 + pace / 0.15)
                    tilt.v += V3(rng.range(-0.3, 0.3), -0.08, rng.range(-0.3, 0.3)) * hard
                    stirs.append(Stir(kind: .step, at: l.foot, force: min(pace / 0.45, 1)))
                }
            }
            legs[i] = l
        }
    }

    private func moveClaws(_ dt: Float, _ rng: inout RNG, _ g: CrabGround) {
        // it picks at the sand whenever it stands still for long enough
        let feeding = rear < 0.3 && perk <= 0.05 && (walking ? pauseLeft > 0.9 : foraging)
        chewing = false
        for i in claws.indices {
            var c = claws[i]
            let other = claws[1 - i].job
            var hand = Crab.carry + c.rest
            var aim = Crab.carryAim
            var open = c.slack
            var stiff: Float = 35
            c.left -= dt

            func sand() -> Float {
                let at = world(V3(c.spot.x, 0, c.spot.z * c.side))
                return max((g.height(at.x, at.z) - pos.y) / W + 0.27, -0.2)
            }
            func tip() -> V3 {
                let dir = norm(F * c.aim.x + U * c.aim.y + S * c.aim.z, F)
                var p = world(c.hand.x) + dir * (0.36 * W)
                p.y = g.height(p.x, p.z)
                return p
            }
            // back to carrying it, a little differently every time, for a moment or for a good while
            func drop() {
                c.job = .carry
                c.rest = V3(rng.range(-0.05, 0.05), rng.range(-0.04, 0.05), rng.range(-0.06, 0.06))
                c.slack = rng.range(0.3, 0.75)
                let r = rng.uni()
                c.left = r < 0.55 ? rng.range(0.05, 0.7) : (r < 0.88 ? rng.range(0.7, 2.5) : rng.range(2.5, 6))
            }
            if c.job != .carry && (rear > 0.3 || (walking && !feeding)) { drop() }
            if !feeding && [.reach, .grip, .lift, .eat].contains(c.job) { drop() }

            if rear > 0.3 {
                // claws up and snapping, each in its own time
                c.clackLeft -= dt
                if c.clackLeft <= -0.11 && c.clackLeft + dt > -0.11 {
                    stirs.append(Stir(kind: .snap, at: world(c.hand.x), force: 1))
                }
                if c.clackLeft <= -0.22 { c.clackLeft = rng.range(0.3, 1.4) }
                let shut = c.clackLeft < 0 ? sin(.pi * -c.clackLeft / 0.22) : 0
                if c.up > 0 {
                    let wave = vnoise(clock * 1.6, 3 + c.side) - 0.5
                    hand = V3(0.30 + 0.1 * wave, c.up + 0.08 * wave, c.wide)
                    aim = V3(0.15, 1, 0.25)
                    open = 1 - 0.8 * shut
                } else {
                    hand = V3(0.68, 0, 0.34)
                    aim = V3(1, 0.25, -0.25)
                    open = 0.85 - 0.6 * shut
                }
                stiff = 90
            } else {
                switch c.job {
                case .carry:
                    if feeding && c.left <= 0 && other != .lift && other != .eat {
                        c.job = .reach
                        c.left = rng.range(0.3, 0.6)
                        c.total = c.left
                        c.spot = V3(rng.range(0.66, 0.95), 0, rng.range(0.3, 0.68))
                        c.snap = rng.range(45, 110)
                        let r = rng.uni()
                        c.dabs = r < 0.6 ? 0 : (r < 0.9 ? 1 : 2)
                    }
                case .reach:
                    // down onto the sand from above
                    hand = V3(c.spot.x, sand() + 0.12 * smooth(0.3, 1, c.left / c.total), c.spot.z)
                    aim = V3(0.45, -0.8, -0.35)
                    open = 0.9
                    stiff = c.snap
                    if c.left <= 0 {
                        c.job = .grip
                        c.left = rng.range(0.12, 0.4)
                        stirs.append(Stir(kind: .dig, at: tip(), force: 1))
                    }
                case .grip:
                    hand = V3(c.spot.x - 0.04, sand(), c.spot.z)
                    aim = V3(0.45, -0.8, -0.35)
                    open = 0.1
                    stiff = c.snap
                    if c.left <= 0 {
                        if c.dabs > 0 {
                            // not that: another go next to it
                            c.dabs -= 1
                            c.spot += V3(rng.range(-0.08, 0.08), 0, rng.range(-0.08, 0.08))
                            c.job = .reach
                            c.left = rng.range(0.18, 0.35)
                            c.total = c.left
                        } else if rng.uni() < 0.2 {
                            drop()
                        } else {
                            stirs.append(Stir(kind: .pull, at: tip(), force: 0.6))
                            c.job = .lift
                            c.left = rng.range(0.22, 0.42)
                            c.nook = V3(rng.range(-0.03, 0.03), rng.range(-0.03, 0.02), rng.range(-0.03, 0.03))
                        }
                    }
                case .lift, .eat:
                    hand = V3(0.62, -0.10, 0.42) + c.nook
                    aim = V3(0.1, 0.05, -1)
                    open = 0.12
                    stiff = 60
                    if c.job == .eat { chewing = true }
                    if c.left <= 0 {
                        if c.job == .lift {
                            c.job = .eat
                            c.left = rng.range(0.35, 1.1)
                        } else {
                            munchLeft = rng.range(0.4, 1.6)
                            drop()
                        }
                    }
                case .wipe:
                    // up to the eye on its side and over it a few times
                    let phase = 1 - c.left / c.total
                    let rub = sin(phase * TAU * c.strokes) * smooth(0, 0.2, phase) * smooth(1, 0.8, phase)
                    hand = V3(0.57, 0.30 + 0.06 * rub, 0.56)
                    aim = V3(-0.35, 0.5, -0.75)
                    open = 0.25
                    stiff = 55
                    if c.left <= 0 { drop() }
                case .clack:
                    // held out in front and tried a few times
                    let phase = 1 - c.left / c.total
                    let shuts = (phase * c.strokes).rounded(.down)
                    if shuts > 0 && shuts > ((phase - dt / c.total) * c.strokes).rounded(.down) {
                        stirs.append(Stir(kind: .snap, at: world(c.hand.x), force: 0.7))
                    }
                    hand = V3(0.74, 0.04, 0.5)
                    aim = V3(1, 0.2, -0.2)
                    open = 0.15 + 0.85 * abs(sin(phase * .pi * c.strokes))
                    stiff = 55
                    if c.left <= 0 { drop() }
                }
            }
            hand.z *= c.side
            aim.z *= c.side
            c.hand.pull(hand, stiff: stiff, damp: 0.55, dt)
            c.aim += (aim - c.aim) * min(1, dt * 7)
            c.open += (open - c.open) * min(1, dt * 12)
            claws[i] = c
        }
    }

    private func joints(_ l: Leg) -> (hip: V3, knee: V3, shin: V3, foot: V3) {
        let hip = world(l.hip)
        let upper = Crab.upperLeg * l.length * W, lower = Crab.lowerLeg * l.length * W
        // over an edge the foot hangs where the leg ends
        let span = l.foot - hip
        let foot = hip + span * min(1, (upper + lower) * 0.98 / max(simd_length(span), 1e-4))
        let knee = joint(hip, foot, upper, lower, bend: U + S * (0.25 * l.side) + F * l.lean)
        return (hip, knee, lerp(knee, foot, 0.55) + S * (0.03 * W * l.side), foot)
    }

    private func joints(_ c: Claw) -> (shoulder: V3, elbow: V3, wrist: V3, hand: V3, dir: V3) {
        let sh = world(Crab.shoulder * V3(1, 1, c.side))
        let hand = world(c.hand.x)
        let dir = norm(F * c.aim.x + U * c.aim.y + S * c.aim.z, F)
        let wrist = hand - dir * (0.17 * W)
        let elbow = joint(sh, wrist, Crab.upperArm * W, Crab.forearm * W, bend: S * c.side - F * 0.3 + U * 0.2)
        return (sh, elbow, wrist, hand, dir)
    }

    /// The legs and claws as rods, for whatever has to make room for them.
    private func layBones() {
        bones.removeAll(keepingCapacity: true)
        for l in legs {
            let j = joints(l)
            bones.append(Bone(a: j.hip, b: j.knee, r: 0.1 * W))
            bones.append(Bone(a: j.knee, b: j.foot, r: 0.07 * W))
        }
        for c in claws {
            let j = joints(c)
            bones.append(Bone(a: j.shoulder, b: j.elbow, r: 0.07 * W))
            bones.append(Bone(a: j.elbow, b: j.wrist, r: 0.07 * W))
            bones.append(Bone(a: j.wrist, b: j.hand + j.dir * (0.4 * W), r: 0.13 * W))
        }
    }

    func owns(_ id: UInt16) -> Bool {
        id == shellOid || (id >= eyeOid && id < eyeOid + 2) || (id >= limbOid && id < limbOid + 50)
    }

    /// Moved bodily by another crab that is where it is: its feet catch up.
    func shove(_ by: V3) {
        pos += V3(by.x, 0, by.z)
    }

    func pushOut(_ p: V3, margin: Float) -> V3? {
        let d = p - pos
        let far = 1.7 * W + margin
        if simd_length_squared(d) > far * far { return nil }
        let lx = simd_dot(d, F), ly = simd_dot(d, U), lz = simd_dot(d, S)
        let a = 0.45 * W + margin, b = 0.32 * W + margin, c = 0.52 * W + margin
        let q = (lx * lx) / (a * a) + (ly * ly) / (b * b) + (lz * lz) / (c * c)
        if q < 1 && q > 1e-6 {
            let k = 1 / q.squareRoot()
            return pos + F * (lx * k) + U * (ly * k) + S * (lz * k)
        }
        for bone in bones {
            let ab = bone.b - bone.a
            let t = clamp01(simd_dot(p - bone.a, ab) / max(simd_length_squared(ab), 1e-8))
            let nearest = bone.a + ab * t
            let off = p - nearest, len = simd_length(off), reach = bone.r + margin
            if len < reach && len > 1e-5 { return nearest + off * (reach / len) }
        }
        return nil
    }

    // MARK: drawing

    /// Colour of the shell at a local point, or of an eye. `mark` is 2 on a pupil.
    func skin(_ p: V3, eye: Bool) -> (color: V3, mark: Int) {
        if eye { return p.x > 0.82 ? (Crab.pupil, 2) : (Crab.eyeTint, 0) }
        if p.x > 0.12 && p.y < 0.09 { return (Crab.face, 0) }
        if p.y < -0.02 { return (lerp(Crab.deep, Crab.orange, 0.45), 0) }
        let mottle = vnoise(p.x * 9 + 3, p.z * 9)
        return (lerp(lerp(Crab.deep, Crab.red, smooth(-0.05, 0.16, p.y)), Crab.orange, 0.5 * smooth(0.55, 0.8, mottle)), 0)
    }

    /// Colour along a limb: 0...1 runs down a leg to its toe, 2...3 along a claw to the tips of its
    /// fingers, 4...5 down a plate of its mouth.
    static func limbColor(_ tone: Float) -> V3 {
        if tone >= 4 { return lerp(face, pale, 0.3 + 0.5 * (tone - 4)) }
        if tone >= 2 { return lerp(red, pale, smooth(2.15, 2.75, tone)) }
        // red thigh, orange shin, a pale last joint with a dark tip, and a light band at each joint
        var c = tone < 0.45 ? lerp(red, orange, tone / 0.45 * 0.5) : lerp(orange, yellow, (tone - 0.45) / 0.55)
        for at in [Float(0.4), 0.8] { c = lerp(c, pale, 0.55 * smooth(0.06, 0.01, abs(tone - at))) }
        return lerp(c, deep, smooth(0.93, 1, tone))
    }

    @inline(__always) private func sgnpow(_ x: Float, _ e: Float) -> Float {
        x < 0 ? -pow(-x, e) : pow(x, e)
    }

    /// The joint of a limb of two bones from `a` to `b`, bent towards `bend`.
    private func joint(_ a: V3, _ b: V3, _ la: Float, _ lb: Float, bend: V3) -> V3 {
        let ab = b - a
        let d = clampf(simd_length(ab), abs(la - lb) + 1e-3, la + lb - 1e-3)
        let dir = norm(ab, V3(1, 0, 0))
        let along = (la * la + d * d - lb * lb) / (2 * d)
        let out = max(la * la - along * along, 0).squareRoot()
        return a + dir * along + norm(bend - dir * simd_dot(bend, dir)) * out
    }

    private func shade(_ p: V3, _ n: V3, _ cam: Camera, _ time: Float) -> Float {
        let head = max(0, simd_dot(n, norm(cam.pos - p)))
        var l = 0.32 + 0.5 * max(0, simd_dot(n, lightDir)) + 0.3 * head * head
        l *= 0.84 + 0.32 * vnoise(p.x * 3.1 + time * 0.9, p.y * 2.2 + p.z * 3.1 - time * 0.6)
        return min(l, 1)
    }

    /// A closed surface from rings of points, the first and the last ring being its two ends.
    private func surface(_ buf: CellBuffer, _ cam: Camera, _ P: [V3], _ LP: [V3], rings: Int, around: Int,
                         centre: V3, oid: UInt16, time: Float) {
        var V = [Vtx](repeating: Vtx(s: .zero, lum: 0, p: .zero), count: rings * around)
        for i in 0..<rings {
            let ia = max(i - 1, 0), ib = min(i + 1, rings - 1)
            for j in 0..<around {
                let k = i * around + j
                let ja = (j + around - 1) % around, jb = (j + 1) % around
                let out = norm(P[k] - centre)
                var n = norm(simd_cross(P[i * around + jb] - P[i * around + ja], P[ib * around + j] - P[ia * around + j]), out)
                if simd_dot(n, out) < 0 { n = -n }
                if i == 0 || i == rings - 1 { n = out }
                let sp = cam.project(P[k])
                V[k] = Vtx(s: sp, lum: shade(P[k], n, cam, time) * (0.5 + 0.5 * cam.fog(sp.z)), p: LP[k])
            }
        }
        for i in 0..<(rings - 1) {
            for j in 0..<around {
                let jb = (j + 1) % around
                let a = V[i * around + j], b = V[(i + 1) * around + j]
                let c = V[i * around + jb], d = V[(i + 1) * around + jb]
                buf.tri(a, b, c, mat: Mat.shell, oid: oid)
                buf.tri(c, b, d, mat: Mat.shell, oid: oid)
            }
        }
    }

    func draw(_ buf: CellBuffer, _ cam: Camera, time: Float) {

        // the shell: flat, squarish, higher above than below
        let NA = 10, NT = 20
        var P = [V3](repeating: .zero, count: NA * NT)
        var LP = P
        for i in 0..<NA {
            let a = Float(i) / Float(NA - 1) * .pi
            let r = pow(sin(a), 0.55), ca = cos(a)
            let u = ca >= 0 ? 0.30 * pow(ca, 0.8) : 0.22 * ca
            for j in 0..<NT {
                let phi = Float(j) / Float(NT) * TAU
                let lp = V3(0.43 * r * sgnpow(sin(phi), 0.7), u, 0.5 * r * sgnpow(cos(phi), 0.7))
                LP[i * NT + j] = lp
                P[i * NT + j] = world(lp)
            }
        }
        surface(buf, cam, P, LP, rings: NA, around: NT, centre: pos, oid: shellOid, time: time)

        // two plates hang over its mouth, hinged at the top; they part when it chews
        for (i, side) in [Float(-1), 1].enumerated() {
            let g = gape * (i == 0 ? 1 : 0.6 + 0.4 * sin(chewPhase * 0.37))
            tube(buf, cam,
                 [world(V3(0.42, 0.0, side * 0.045)), world(V3(0.455, -0.06, side * (0.05 + 0.03 * g))),
                  world(V3(0.43 + 0.03 * g, -0.125, side * (0.04 + 0.07 * g)))],
                 [0.04 * W, 0.05 * W, 0.035 * W], [4.0, 4.3, 4.8], oid: limbOid + 40 + UInt16(i), time: time)
        }

        // eyes on stalks at the front corners: the stalks bend the way the eyes look, and now and then one folds down
        for (i, e) in eyes.enumerated() {
            let side = e.side
            let fold = max(smooth(0, 0.5, e.blink) * smooth(1, 0.5, e.blink), e.tuck)
            let off = e.stalk.x
            let foot = V3(0.38, 0.2, side * 0.27)
            let top = V3(0.44 + off.x, 0.3 + 0.25 * (1 - 0.8 * fold) - 1.3 * (off.x * off.x + off.z * off.z),
                         side * (0.29 - 0.16 * fold) + off.z)
            var stalk = [V3]()
            for s in [Float(0), 0.35, 0.7, 1] {
                let bend = pow(s, 1.7)
                stalk.append(world(V3(lerp(foot.x, top.x, bend), lerp(foot.y, top.y, s), lerp(foot.z, top.z, bend))))
            }
            let eye = stalk[3]
            tube(buf, cam, stalk, [0.05 * W, 0.045 * W, 0.042 * W, 0.04 * W], [0.5, 0.5, 0.5, 0.5],
                 oid: limbOid + 30 + UInt16(i), time: time)
            let gaze = norm(F * e.look.x + U * e.look.y + S * e.look.z, F)
            let over = norm(U - gaze * simd_dot(U, gaze), F)
            let across = simd_cross(gaze, over)
            let R = 6, K = 8
            var Q = [V3](repeating: .zero, count: R * K)
            var LQ = Q
            for r in 0..<R {
                let a = Float(r) / Float(R - 1) * .pi
                for k in 0..<K {
                    let ang = Float(k) / Float(K) * TAU
                    let lp = V3(sin(a) * cos(ang), cos(a), sin(a) * sin(ang))
                    LQ[r * K + k] = lp
                    Q[r * K + k] = eye + (gaze * lp.x + over * lp.y + across * lp.z) * (0.095 * W)
                }
            }
            surface(buf, cam, Q, LQ, rings: R, around: K, centre: eye, oid: eyeOid + UInt16(i), time: time)
        }

        for (i, l) in legs.enumerated() {
            let (hip, knee, _, foot) = joints(l)
            // legs on the far side stand in the shade of the shell
            // and each leg is lit a little differently from the next, so they do not merge
            let lit: Float = (simd_dot(foot - pos, cam.pos - pos) > 0 ? 1 : 0.7) * (i % 2 == 0 ? 1 : 0.8)
            let (pts, rad, tone) = legCurve(hip, knee, foot, l)
            tube(buf, cam, pts, rad, tone, oid: limbOid + UInt16(i), lit: lit, time: time)
        }

        for (i, c) in claws.enumerated() {
            let n = UInt16(i)
            let (sh, elbow, wrist, hand, dir) = joints(c)
            tube(buf, cam, [sh, elbow, wrist], [0.07 * W, 0.065 * W, 0.06 * W], [0.05, 0.15, 0.25],
                 oid: limbOid + 10 + n, time: time)

            // raised claws open towards each other, lowered ones upwards
            let wide = lerp(U, S * -c.side, rear)
            let across = norm(wide - dir * simd_dot(wide, dir), U)
            func at(_ along: Float, _ off: Float) -> V3 { hand + (dir * along + across * off) * W }

            // the palm runs into the finger that does not move
            tube(buf, cam, [at(-0.17, 0), at(-0.05, 0.01), at(0.09, -0.02), at(0.23, -0.1), at(0.4, -0.09)],
                 [0.07 * W, 0.13 * W, 0.115 * W, 0.06 * W, 0.018 * W], [2.0, 2.1, 2.3, 2.7, 3.0],
                 oid: limbOid + 12 + n, time: time)

            let hinge = at(0.09, 0.07)
            let along = dir * cos(c.open) + across * sin(c.open)
            let out = across * cos(c.open) - dir * sin(c.open)
            tube(buf, cam, [hinge, hinge + (along * 0.15 + out * 0.035) * W, hinge + along * (0.32 * W)],
                 [0.065 * W, 0.05 * W, 0.014 * W], [2.4, 2.7, 3.0], oid: limbOid + 14 + n, time: time)
        }
    }

    /// A leg as it is drawn: the thigh arched, the knee rounded, the shin bowed outwards and the
    /// last joint hooked down, each part thicker in its middle than at its joints.
    private func legCurve(_ hip: V3, _ knee: V3, _ foot: V3, _ l: Leg) -> ([V3], [Float], [Float]) {
        let out = norm(V3(foot.x - hip.x, 0, foot.z - hip.z), S * l.side)
        let ctl: [V3] = [
            hip,
            lerp(hip, knee, 0.5) + U * (0.04 * l.bow * W),
            knee - U * (0.02 * W),
            lerp(knee, foot, 0.5) + out * (0.06 * l.bow * W) + U * (0.02 * W),
            lerp(knee, foot, 0.82) + out * (0.04 * l.bow * W),
            foot,
        ]
        // how thick it is at each of those, and half way between them
        let thick: [Float] = [0.09, 0.105, 0.1, 0.088, 0.066, 0.08, 0.076, 0.06, 0.044, 0.046, 0.016]
        var pts = [V3](), rad = [Float](), tone = [Float]()
        let spans = ctl.count - 1
        for k in 0..<spans {
            let p0 = ctl[max(k - 1, 0)], p1 = ctl[k], p2 = ctl[k + 1], p3 = ctl[min(k + 2, spans)]
            for step in 0..<2 {
                let t = Float(step) / 2, t2 = t * t, t3 = t2 * t
                // in parts: as one expression it is too much for the type checker of some compilers
                let c1: V3 = (p2 - p0) * t
                let c2: V3 = (p0 * 2 - p1 * 5 + p2 * 4 - p3) * t2
                let c3: V3 = (p1 * 3 - p0 - p2 * 3 + p3) * t3
                pts.append((p1 * 2 + c1 + c2 + c3) * 0.5)
                rad.append(thick[k * 2 + step] * W)
                tone.append(Float(k * 2 + step) / Float(spans * 2))
            }
        }
        pts.append(foot)
        rad.append(thick[spans * 2] * W)
        tone.append(1)
        return (pts, rad, tone)
    }

    /// A round limb through `pts`, as thick as `rad` at each of them; `tone` picks the colour along it.
    private func tube(_ buf: CellBuffer, _ cam: Camera, _ pts: [V3], _ rad: [Float], _ tone: [Float],
                      oid: UInt16, lit: Float = 1, time: Float) {
        let n = pts.count, K = 8
        var ring = [(s: V3, lum: Float)](repeating: (.zero, 0), count: n * K)
        var sc = [V3](repeating: .zero, count: n)
        var mid = [Float](repeating: 0, count: n)
        for k in 0..<n { sc[k] = cam.project(pts[k]) }
        for k in 0..<n {
            let T = norm(pts[min(k + 1, n - 1)] - pts[max(k - 1, 0)])
            let e1 = norm(simd_cross(T, norm(cam.pos - pts[k])), V3(1, 0, 0))
            let e2 = simd_cross(e1, T)
            let dim = lit * (0.5 + 0.5 * cam.fog(sc[k].z))
            mid[k] = shade(pts[k], e2, cam, time) * dim
            for j in 0..<K {
                let ang = Float(j) / Float(K) * TAU
                let nrm = e1 * cos(ang) + e2 * sin(ang)
                let p = pts[k] + nrm * rad[k]
                ring[k * K + j] = (cam.project(p), shade(p, nrm, cam, time) * dim)
            }
        }
        for k in 0..<(n - 1) {
            // which way this stretch runs on the grid, for the strokes it is drawn with
            let ax = sc[k + 1].x - sc[k].x, ay = sc[k + 1].y - sc[k].y
            let al = max((ax * ax + ay * ay).squareRoot(), 1e-4)
            let pa = V3(tone[k], ax / al, ay / al), pb = V3(tone[k + 1], ax / al, ay / al)
            for j in 0..<K {
                let jb = (j + 1) % K
                let v0 = Vtx(s: ring[k * K + j].s, lum: ring[k * K + j].lum, p: pa)
                let v1 = Vtx(s: ring[(k + 1) * K + j].s, lum: ring[(k + 1) * K + j].lum, p: pb)
                let v2 = Vtx(s: ring[k * K + jb].s, lum: ring[k * K + jb].lum, p: pa)
                let v3 = Vtx(s: ring[(k + 1) * K + jb].s, lum: ring[(k + 1) * K + jb].lum, p: pb)
                buf.tri(v0, v1, v2, mat: Mat.limb, oid: oid)
                buf.tri(v2, v1, v3, mat: Mat.limb, oid: oid)
            }
            // the centre line keeps a limb thinner than a cell from breaking up
            var p0 = sc[k], p1 = sc[k + 1]
            p0.z += 0.01
            p1.z += 0.01
            buf.thread(p0, p1, mat: Mat.limb, oid: oid, lumA: mid[k], lumB: mid[k + 1], par: (pa + pb) / 2)
        }
    }
}
