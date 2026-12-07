import Foundation
#if canImport(simd)
import simd
#endif

struct SwimBounds {
    var seabed: Seabed
    var halfW: Float  // half the width of the view at the anemone's depth
    var top: Float    // height of the top edge of the view there
    var eye: V3       // where the camera is
    var yLo: Float    // as low as the fish goes: its belly all but on the sand
    var zLo: Float
    var zHi: Float
    var home: Float   // half width of the anemone
    var homeZ: Float  // and half its depth
    /// How far down the fish swims: the bottom of its range as a share of
    /// the way up from the lowest it can go to the top of the range. 0 lets
    /// it go all the way down, 1 keeps it at the top.
    var lowest: Float = 0
    /// The crab, when there is one: the fish rides up over it.
    var crab: V3?
    /// any other crabs: it rides up over them too
    var moreCrabs: [V3] = []
    var crabClawsUp = false
    /// in a tank: how far to either side the glass is
    var wall: Float?
    /// the size of the fish next to the one of the reef: everything it keeps clear of by a body's length scales with it
    var scale: Float = 1
    /// in a tank: quiet places to hang in
    var nooks: [V3] = []
    /// open water with no floor in sight: how far below the eye the picture ends, at the depth of the scene's middle
    var deep: Float?

    /// As high as the fish can be at this depth and still be in view whole.
    func ceiling(_ z: Float) -> Float {
        if wall != nil { return top - 0.72 * scale }
        let k = max(eye.z - z, 1) / eye.z
        return max(eye.y + (top - eye.y) * k - 0.66, yLo + 0.45)
    }

    /// Pull a point back to where the whole fish is still in view: the
    /// nearer it comes, the less room there is.
    func fit(_ p: V3, side: Float = 0.9) -> V3 {
        if let w = wall {
            let xr = w - side * scale
            return V3(min(max(p.x, -xr), xr), min(max(p.y, bed(p.x, p.z)), ceiling(p.z)), min(max(p.z, zLo), zHi))
        }
        let k = max(eye.z - p.z, 1) / eye.z
        let xr = max(halfW * k - side, 0.3)
        return V3(min(max(p.x, -xr), xr), min(max(p.y, yLo), ceiling(p.z)), p.z)
    }

    /// As low as the fish goes at a place. Over the anemone that is higher:
    /// the arms get out of its way, the crown they grow from cannot.
    func bed(_ x: Float, _ z: Float) -> Float {
        var y = yLo + seabed.height(x, z) + max(0.55 - yLo, 0) * smooth(1.3, 0.5, seabed.spread(x, z))
        if let c = crab {
            let dx = x - c.x, dz = z - c.z
            y = max(y, c.y + 0.62 * scale * smooth(0.8, 0.3, (dx * dx + dz * dz).squareRoot()))
        }
        for c in moreCrabs {
            let dx = x - c.x, dz = z - c.z
            y = max(y, c.y + 0.62 * scale * smooth(0.8, 0.3, (dx * dx + dz * dz).squareRoot()))
        }
        return y
    }

    /// As low as `lowest` lets the fish swim at a place.
    func floor(_ x: Float, _ z: Float) -> Float { lerp(bed(x, z), ceiling(z), lowest) }

    /// Bring a point at the top of the range down to a height to swim at,
    /// anywhere from the bottom of the range up, for a random `u` in 0..<1.
    /// The two ends come up more often than the middle: the fish spends
    /// most of its time on the way from one height to another as it is.
    func level(_ p: V3, _ u: Float) -> V3 {
        let share = lerp(lowest, 1, 0.5 - 0.5 * cos(.pi * u))
        return V3(p.x, lerp(bed(p.x, p.z), p.y, share), p.z)
    }
}

/// A clownfish: a bending body of revolution plus fins made of single rays.
final class Fish {
    static let orange = rgb(255, 126, 26)
    static let deep = rgb(230, 72, 20)
    static let face = rgb(255, 172, 62)
    static let white = rgb(250, 248, 240)
    static let dark = rgb(104, 80, 148)
    static let rimTint = rgb(208, 224, 255)
    static let eyeTint = rgb(255, 236, 170)
    static let ramp: [UInt8] = Array("-=+#@&%8BQ$".utf8)
    /// body length in world units
    var size: Float
    /// tells this fish from another one in front of it
    let oid: UInt16

    init(size: Float = 1.2, oid: UInt16 = 1) {
        self.size = size
        self.oid = oid
    }

    // half height of the body along its length (0 = nose, 1 = root of the tail)
    private static let profS: [Float] = [0, 0.02, 0.06, 0.12, 0.20, 0.30, 0.42, 0.55, 0.68, 0.80, 0.90, 1.0]
    private static let profH: [Float] = [0, 0.074, 0.124, 0.168, 0.206, 0.236, 0.248, 0.236, 0.194, 0.132, 0.086, 0.070]
    static let eyeAt = V3(0.5 - 0.09, 0.055, 0)
    static let eyeR: Float = 0.044
    static let pupilTint = rgb(74, 64, 124)

    static func halfHeight(_ s: Float) -> Float {
        if s <= 0 { return 0 }
        if s >= 1 { return profH[profH.count - 1] }
        var i = 1
        while profS[i] < s { i += 1 }
        let t = (s - profS[i - 1]) / (profS[i] - profS[i - 1])
        return lerp(profH[i - 1], profH[i], t)
    }

    /// A plump head that thins out towards the tail.
    static func halfWidth(_ s: Float) -> Float { halfHeight(s) * (0.68 - 0.38 * min(s, 1)) }

    /// Colour of the skin at a point of the unbent body. `mark` is 1 on the
    /// iris, 2 on the pupil, 3 on the dark edge of a bar and 4 on the mouth.
    static func skin(_ lp: V3) -> (color: V3, mark: Int) {
        let s = 0.5 - lp.x
        let h = max(halfHeight(s), 1e-3)
        let v = clampf(lp.y / h, -1, 1)

        let ex = lp.x - eyeAt.x, ey = lp.y - eyeAt.y
        let ed = (ex * ex + ey * ey).squareRoot()
        if ed < eyeR * 0.5 { return (pupilTint, 2) }
        if ed < eyeR { return (eyeTint, 1) }

        // the mouth: a slit round the tip of the snout, corners turned down
        if s < 0.036 && abs(lp.y - (-0.010 - 0.35 * s)) < 0.010 { return (dark, 4) }

        // three white bars, each edged in dark
        let d1 = abs(s - (0.222 - 0.030 * v)) - 0.046
        let d2 = abs(s - (0.535 - 0.045 * (1 - v * v))) - (0.058 + 0.012 * v)
        let d3 = abs(s - 0.885) - 0.030
        let d = min(d1, min(d2, d3))
        if d < 0 { return (white, 0) }
        if d < 0.011 { return (dark, 3) }

        var c = lerp(deep, orange, smooth(-1.4, 0.2, v))
        c = lerp(c, face, smooth(0.17, 0.02, s) * 0.8)
        return (c, 0)
    }

    static func finColor(_ q: Float) -> V3 {
        if q < 0.5 { return lerp(deep, orange, q * 2) }
        if q < 0.62 { return lerp(orange, dark, (q - 0.5) / 0.12) }
        if q < 0.84 { return dark }
        return rimTint
    }

    // state
    var pos = V3(0.9, 1.35, 0.35)
    var vel = V3.zero
    var yaw: Float = .pi
    var pitch: Float = 0
    var roll: Float = 0
    var yawRate: Float = 0
    var bend: Float = 0
    var speed: Float = 0.25
    var effort: Float = 0.4
    var hz: Float = 1.2
    var phase: Float = 0
    var pect: Float = 0
    var F = V3(-1, 0, 0), U = V3(0, 1, 0), S = V3(0, 0, -1)

    private enum Leg { case cruise, toRest, resting, approach, gazing, visit, peering }

    private var target = V3(-0.8, 1.2, 0.3)
    var mood: String { "\(leg)" }
    private var leg = Leg.cruise
    private var legCount = 0
    private var sinceApproach = 0
    private var sinceCrab = 0
    private var crabSide: Float = 1
    private var restLeft: Float = 0
    private var legEffort: Float = 0.6
    private var legTime: Float = 0

    /// In a tank: to and fro through all of it, a rest by the grass, a look at the crab, a look through the glass.
    private func pickInTank(_ rng: inout RNG, _ b: SwimBounds, _ wall: Float) {
        let mid = (b.yLo + b.top) / 2
        if leg == .gazing || leg == .peering {
            target = b.fit(V3((pos.x > 0 ? -1 : 1) * rng.range(0.2, 0.7) * wall, rng.range(mid - 0.2, mid + 0.3), b.zLo + 0.3))
            target.y = max(target.y, b.floor(target.x, target.z))
            leg = .cruise
            legEffort = rng.range(0.45, 0.6)
            return
        }
        sinceCrab += 1
        if let c = b.crab, sinceCrab > 7 {
            sinceCrab = -rng.int(6)
            crabSide = pos.x > c.x ? 1 : -1
            target = beside(c)
            leg = .visit
            legEffort = rng.range(0.4, 0.55)
            return
        }
        if legCount == 1 || (sinceApproach > 5 && rng.uni() < 0.25) {
            sinceApproach = 0
            target = V3(rng.range(-0.25, 0.25) * wall, b.eye.y + rng.range(-0.25, -0.05), b.zHi)
            leg = .approach
            legEffort = rng.range(0.4, 0.55)
            return
        }
        if !b.nooks.isEmpty && rng.uni() < 0.2 {
            target = b.fit(b.nooks[rng.int(b.nooks.count)] + V3(rng.range(-0.1, 0.1), rng.range(-0.1, 0.1), 0))
            target.y = max(target.y, b.floor(target.x, target.z))
            leg = .toRest
            legEffort = rng.range(0.35, 0.5)
            return
        }
        for _ in 0..<10 {
            target = b.fit(V3(rng.range(-wall, wall), 0, rng.range(b.zLo, b.zHi)))
            target = b.level(V3(target.x, b.ceiling(target.z), target.z), rng.uni())
            // mostly from one end of the tank towards the other, so it shows its side
            let d = target - pos
            if abs(d.x) > 0.45 * wall && abs(d.x) > 1.5 * abs(d.z) { break }
        }
        leg = .cruise
        legEffort = rng.range(0.4, 0.75)
    }

    private func pickTarget(_ rng: inout RNG, _ b: SwimBounds) {
        legCount += 1
        sinceApproach += 1
        legTime = 0
        restLeft = rng.range(3.5, 9)
        if let wall = b.wall {
            pickInTank(&rng, b, wall)
            return
        }

        if leg == .gazing || leg == .peering {
            // done looking: turn round and go back in among the arms
            let side: Float = pos.x > 0 ? -1 : 1
            target = V3(side * rng.range(0.1, 0.6) * b.home, rng.range(1.1, 1.5), rng.range(0.2, 0.8))
            leg = .cruise
            legEffort = rng.range(0.45, 0.6)
            return
        }

        // and now and then it goes to see what the crab is up to
        sinceCrab += 1
        if let c = b.crab, sinceCrab > 9 {
            sinceCrab = -rng.int(8)
            crabSide = pos.x > c.x ? 1 : -1
            target = beside(c)
            leg = .visit
            legEffort = rng.range(0.4, 0.55)
            return
        }

        // Now and then swim straight up to the glass and have a look at
        // whoever is out there.
        if legCount == 1 || (sinceApproach > 4 && rng.uni() < 0.25) {
            sinceApproach = 0
            let x = rng.range(-0.22, 0.22)
            // as close as it can come and still turn round inside the view
            let z = min(rng.range(2.0, 2.35), b.eye.z * (1 - 0.86 / b.halfW))
            // a third of the way up from eye level, so the whole face fits
            let k = (b.eye.z - z) / b.eye.z
            let y = b.eye.y + (b.top - b.eye.y) * k * rng.range(0.3, 0.4)
            target = b.fit(V3(x, 0, z), side: 0.5)
            target.y = y
            leg = .approach
            legEffort = rng.range(0.4, 0.55)
            return
        }

        var best = target
        var rest = false
        for _ in 0..<14 {
            let r = rng.uni()
            var t: V3
            var isRest = false
            if r < 0.2 {
                // a quiet place among the arms
                t = V3(rng.range(-0.6, 0.6) * b.home, rng.range(1.05, 1.35), rng.range(0.35, 0.85))
                isRest = true
            } else if r < 0.68 {
                // around and above the anemone
                t = V3(rng.range(-1.2, 1.2) * b.home, rng.range(1.1, 1.9), rng.range(0.0, 1.05))
            } else {
                // out into open water
                t = V3(rng.range(-b.halfW, b.halfW), rng.range(1.1, b.top), rng.range(b.zLo, b.zHi))
            }
            t = b.fit(t)
            // All three kinds of place start about as high as a wide
            // screen has room for, so `fit` used to bring nearly every one
            // down to that one height, and there the fish stayed. What comes
            // out of `fit` is the top of the range now.
            t = b.level(t, rng.uni())
            best = t
            rest = isRest
            let d = t - pos
            let hl = (d.x * d.x + d.z * d.z).squareRoot()
            if simd_length(d) > 0.8 && abs(d.x) > 0.6 * hl { break }
        }
        target = best
        leg = rest ? .toRest : .cruise
        legEffort = rest ? rng.range(0.35, 0.5) : rng.range(0.42, 0.85)
    }

    /// Put anywhere in its water, heading one way or the other, with any of the things it does next.
    func scatter(_ rng: inout RNG, bounds b: SwimBounds) {
        func somewhere() -> V3 {
            let w = b.wall ?? b.halfW
            let p = b.fit(V3(rng.range(-w, w), 0, rng.range(b.zLo, b.zHi)))
            return b.level(V3(p.x, b.ceiling(p.z), p.z), rng.uni())
        }
        pos = somewhere()
        target = somewhere()
        yaw = wrapAngle((target.x > pos.x ? 0 : .pi) + rng.range(-0.5, 0.5))
        F = V3(cos(yaw), 0, sin(yaw))
        S = simd_cross(F, U)
        phase = rng.range(0, TAU)
        // the look through the glass is not always the first thing it does
        legCount = rng.int(2)
        sinceApproach = rng.int(5)
        sinceCrab = rng.int(8)
    }

    /// Where to hang to look at the crab: off to one side, nose just over it.
    private func beside(_ c: V3) -> V3 {
        let k = size / 1.2
        return V3(c.x + crabSide * 0.8 * k, c.y + 0.62 * k, c.z + 0.2 * k)
    }

    func update(dt: Float, t: Float, rng: inout RNG, bounds b: SwimBounds) {
        legTime += dt
        if leg == .visit || leg == .peering {
            if let c = b.crab { target = beside(c) } else { pickTarget(&rng, b) }
        }
        let k = size / 1.2
        var to = target - pos
        var dist = simd_length(to) / k

        switch leg {
        case .resting, .gazing:
            restLeft -= dt
            if restLeft <= 0 { pickTarget(&rng, b) }
        case .toRest:
            if dist < 0.26 { leg = .resting } else if legTime > 24 { pickTarget(&rng, b) }
        case .approach:
            if dist < 0.3 || legTime > 20 {
                leg = .gazing
                restLeft = rng.range(3.5, 6)
            }
        case .visit:
            if dist < 0.3 || legTime > 20 {
                leg = .peering
                restLeft = rng.range(4, 7)
            }
        case .peering:
            restLeft -= dt
            if b.crabClawsUp {
                // claws up: it bolts for the anemone
                pickTarget(&rng, b)
                legEffort = 0.85
                effort = 0.9
            } else if restLeft <= 0 {
                pickTarget(&rng, b)
            }
        case .cruise:
            if dist < 0.34 || legTime > 22 { pickTarget(&rng, b) }
        }
        let resting = leg == .resting || leg == .gazing || leg == .peering
        to = target - pos
        dist = simd_length(to) / k

        let hl = max((to.x * to.x + to.z * to.z).squareRoot(), 1e-4)
        var wantYaw = atan2(to.z, to.x)
        var wantPitch = clampf(atan2(to.y, hl), -0.42, 0.42) * 0.7
        var wantEffort = clampf(0.3 + dist * 0.22, 0.3, legEffort)
        // ease off well before the glass
        if leg == .approach { wantEffort = clampf(0.08 + dist * 0.32, 0.08, legEffort) }
        if leg == .resting {
            // hang side-on, looking around a little
            let look = 0.3 * sin(t * 0.23) + 0.12 * sin(t * 0.61)
            wantYaw = cos(yaw) >= 0 ? look : .pi + look
            wantPitch = 0.07 * sin(t * 0.47)
            wantEffort = 0.05
        } else if leg == .gazing {
            // face the eye, turning the head a little from side to side
            let e = b.eye - pos
            wantYaw = atan2(e.z, e.x) + 0.2 * sin(t * 0.8) + 0.06 * sin(t * 1.9)
            wantPitch = -0.05 + 0.05 * sin(t * 0.47)
            wantEffort = 0.05
        } else if leg == .peering, let c = b.crab {
            let e = c - pos
            wantYaw = atan2(e.z, e.x) + 0.08 * sin(t * 0.9)
            wantPitch = clampf(atan2(e.y, max((e.x * e.x + e.z * e.z).squareRoot(), 1e-3)), -0.35, 0) * 0.7
            wantEffort = 0.05
        }

        let dyaw = wrapAngle(wantYaw - yaw)
        let maxTurn: Float = resting ? 0.5 : 0.6 + 1.1 * effort + (dist < 0.9 ? 0.8 : 0)
        let wantRate = clampf(dyaw * 1.8, -maxTurn, maxTurn)
        yawRate += (wantRate - yawRate) * min(1, dt * 2.5)
        yaw = wrapAngle(yaw + yawRate * dt)
        pitch += (wantPitch - pitch) * min(1, dt * 1.3)
        roll += (clampf(yawRate * 0.2, -0.28, 0.28) - roll) * min(1, dt * 2)
        bend += (yawRate - bend) * min(1, dt * 4)
        effort += (wantEffort - effort) * min(1, dt * 1.4)

        hz = 0.75 + 1.5 * effort
        phase += TAU * hz * dt
        if phase > 1000 * TAU { phase -= 1000 * TAU }
        pect += TAU * (0.8 + 0.6 * (1 - effort)) * dt
        if pect > 1000 * TAU { pect -= 1000 * TAU }

        // every sweep of the tail gives a push, twice per beat
        var want: Float = resting ? 0 : (0.12 + 0.8 * effort) * (1 - 0.55 * min(1, abs(dyaw) / 2.2))
        want *= 1 + 0.22 * sin(2 * phase)
        speed += (want - speed) * min(1, dt * 1.3)

        let cp = cos(pitch)
        F = V3(cp * cos(yaw), sin(pitch), cp * sin(yaw))
        let s0 = norm(simd_cross(F, V3(0, 1, 0)), V3(0, 0, 1))
        let u0 = simd_cross(s0, F)
        U = u0 * cos(roll) + s0 * sin(roll)
        S = s0 * cos(roll) - u0 * sin(roll)

        vel = F * (speed * k)
        pos += vel * dt
        if let w = b.wall {
            // the glass does not give
            let room = w - 0.3 * size
            pos.x = clampf(pos.x, -room, room)
            pos.z = clampf(pos.z, b.zLo - 0.2, b.zHi + 0.15)
            pos.y = min(pos.y, b.top - 0.5 * size)
        }
        if resting {
            pos += (target - pos) * min(1, dt * 0.2)
            pos.y += 0.03 * sin(t * 0.9) * dt
        }
        // and it rides up over the crown of the anemone, not through it:
        // the head and the tail have to clear it as well as the middle
        let reach = F * (0.45 * size)
        let head = pos + reach, tail = pos - reach
        let bed = max(b.bed(pos.x, pos.z), b.bed(head.x, head.z), b.bed(tail.x, tail.z))
        if pos.y < bed { pos.y += (bed - pos.y) * min(1, dt * 3) }
    }

    /// Sideways displacement of the spine: the swimming wave plus the curl
    /// of a turn.
    @inline(__always) private func lateral(_ s: Float) -> Float {
        let amp = 0.04 + 0.075 * effort
        let env = 0.08 + 0.92 * pow(max(s, 0), 1.8)
        let c = s - 0.4
        return amp * env * sin(phase - TAU * 0.85 * s) + bend * 0.2 * c * c
    }

    @inline(__always) private func world(_ lx: Float, _ ly: Float, _ lz: Float) -> V3 {
        pos + (F * lx + U * ly + S * lz) * size
    }

    /// Is a world point inside the body? Returns where to push it to if so.
    func pushOut(_ p: V3, margin: Float) -> V3? {
        let d = p - pos
        let lx = simd_dot(d, F), ly = simd_dot(d, U), lz = simd_dot(d, S)
        let a = 0.54 * size + margin, b = 0.28 * size + margin, c = 0.17 * size + margin
        let q = (lx * lx) / (a * a) + (ly * ly) / (b * b) + (lz * lz) / (c * c)
        if q >= 1 || q < 1e-6 { return nil }
        let k = 1 / q.squareRoot()
        return pos + F * (lx * k) + U * (ly * k) + S * (lz * k)
    }

    // MARK: drawing

    private func ray(_ buf: CellBuffer, _ cam: Camera, _ a: V3, _ m: V3, _ b: V3, _ bright: Float) {
        let n = 7
        var prev = cam.project(a)
        for k in 1...n {
            let q = Float(k) / Float(n)
            let ab = lerp(a, m, q), mb = lerp(m, b, q)
            let cur = cam.project(lerp(ab, mb, q))
            let col = Fish.finColor(q - 0.5 / Float(n)) * (bright * (0.45 + 0.55 * cam.fog(cur.z)))
            buf.stroke(prev, cur, col)
            prev = cur
        }
    }

    private func ray(_ buf: CellBuffer, _ cam: Camera, _ a: V3, _ b: V3, _ bright: Float) {
        ray(buf, cam, a, (a + b) * 0.5, b, bright)
    }

    func draw(_ buf: CellBuffer, _ cam: Camera, time: Float) {
        // body
        let NS = 34, NT = 22
        var P = [V3](repeating: .zero, count: NS * NT)
        var LP = [V3](repeating: .zero, count: NS * NT)
        var C = [V3](repeating: .zero, count: NS)
        for i in 0..<NS {
            let s = pow(Float(i) / Float(NS - 1), 1.25)
            let h = Fish.halfHeight(s), w = Fish.halfWidth(s)
            let lat = lateral(s)
            C[i] = world(0.5 - s, 0, lat)
            for j in 0..<NT {
                let a = Float(j) / Float(NT) * TAU
                // not quite an ellipse: narrower along the back and the belly
                let ca = cos(a)
                let ly = h * sin(a), lz = w * (ca < 0 ? -1 : 1) * pow(abs(ca), 1.25)
                LP[i * NT + j] = V3(0.5 - s, ly, lz)
                // the eyes stand out from the head, so they show from the front too
                let ex = 0.5 - s - Fish.eyeAt.x, ey = ly - Fish.eyeAt.y
                let ed = (ex * ex + ey * ey).squareRoot() / (Fish.eyeR * 1.7)
                var bulge: Float = 0
                if ed < 1 && abs(ca) > 0.3 {
                    let q = 1 - ed * ed
                    bulge = (ca < 0 ? -1 : 1) * 0.026 * q * q
                }
                P[i * NT + j] = world(0.5 - s, ly, lz + bulge + lat)
            }
        }
        var V = [Vtx](repeating: Vtx(s: .zero, lum: 0, p: .zero), count: NS * NT)
        for i in 0..<NS {
            let ia = max(i - 1, 0), ib = min(i + 1, NS - 1)
            for j in 0..<NT {
                let k = i * NT + j
                let ja = (j + NT - 1) % NT, jb = (j + 1) % NT
                let ds = P[ib * NT + j] - P[ia * NT + j]
                let da = P[i * NT + jb] - P[i * NT + ja]
                var n = norm(simd_cross(da, ds), F)
                if simd_dot(n, P[k] - C[i]) < 0 { n = -n }
                if i == 0 { n = F }
                let toCam = norm(cam.pos - P[k])
                let diff = max(0, simd_dot(n, lightDir))
                let head = max(0, simd_dot(n, toCam))
                var l = 0.3 + 0.5 * diff + 0.3 * head * head
                // light rippling down from the surface
                l *= 0.82 + 0.36 * vnoise(P[k].x * 3.1 + time * 0.9, P[k].y * 2.2 + P[k].z * 3.1 - time * 0.6)
                let sp = cam.project(P[k])
                V[k] = Vtx(s: sp, lum: min(l, 1) * (0.45 + 0.55 * cam.fog(sp.z)), p: LP[k])
            }
        }
        for i in 0..<(NS - 1) {
            for j in 0..<NT {
                let jb = (j + 1) % NT
                let a = V[i * NT + j], b = V[(i + 1) * NT + j]
                let c = V[i * NT + jb], d = V[(i + 1) * NT + jb]
                buf.tri(a, b, c, mat: Mat.body, oid: oid)
                buf.tri(c, b, d, mat: Mat.body, oid: oid)
            }
        }

        // eyes: one sure mark each, the near one wins the depth test
        for side in [Float(-1), 1] {
            let s = 0.5 - Fish.eyeAt.x
            let w = Fish.halfWidth(s)
            let hh = Fish.halfHeight(s)
            let y = Fish.eyeAt.y
            let z = w * (1 - (y * y) / (hh * hh)).squareRoot() * side
            var sp = cam.project(world(Fish.eyeAt.x, y, z + lateral(s)) + S * (side * 0.004))
            // only when the fish is so small that the eye could fall between cells
            let cols = Fish.eyeR * size * cam.focal * cam.aspect / sp.z
            if cols > 1.2 { continue }
            sp.z -= 0.012
            buf.plot(sp, ch("@"), Fish.eyeTint)
        }

        let lit: Float = 0.95

        // A fin gets about one ray per column it covers, so it reads as a
        // row of strokes at any distance.
        func rays(_ s0: Float, _ s1: Float, _ y: Float) -> Int {
            let a = cam.project(world(0.5 - s0, y, lateral(s0)))
            let b = cam.project(world(0.5 - s1, y, lateral(s1)))
            let d = max(abs(b.x - a.x), abs(b.y - a.y) * 1.5)
            return min(max(Int(d * 0.92) + 1, 5), 72)
        }

        // dorsal fin: two lobes with a notch between them
        let nd = rays(0.24, 0.81, 0.2)
        for i in 0..<nd {
            let u = Float(i) / Float(nd - 1)
            let s = 0.24 + 0.57 * u
            let l1: Float = u < 0.52 ? pow(sin(.pi * u / 0.52), 0.55) * 0.12 : 0
            let l2: Float = u > 0.42 ? pow(sin(.pi * (u - 0.42) / 0.58), 0.6) * 0.15 : 0
            let h = max(max(l1, l2), 0.03)
            let lean = 0.03 + 0.2 * u * u
            let y0 = Fish.halfHeight(s) * 0.9
            let st = s + h * lean
            let flutter = 0.012 * sin(phase * 1.3 - 9 * u)
            let a = world(0.5 - s, y0, lateral(s))
            let b = world(0.5 - st, y0 + h, lateral(st + 0.04) + flutter)
            ray(buf, cam, a, b, lit)
        }

        // anal fin
        let na = rays(0.60, 0.83, -0.15)
        for i in 0..<na {
            let u = Float(i) / Float(na - 1)
            let s = 0.60 + 0.23 * u
            let h = 0.03 + 0.1 * pow(sin(.pi * u), 0.6)
            let y0 = -Fish.halfHeight(s) * 0.9
            let st = s + h * 0.45
            let a = world(0.5 - s, y0, lateral(s))
            let b = world(0.5 - st, y0 - h, lateral(st + 0.04))
            ray(buf, cam, a, b, lit * 0.8)
        }

        for side in [Float(-1), 1] {
            // pelvic fins
            let ps: Float = 0.37
            let pb = V3(0.5 - ps, -Fish.halfHeight(ps) * 0.88, side * Fish.halfWidth(ps) * 0.45)
            for k in 0..<6 {
                let u = Float(k) / 5
                let ang = 0.3 + 0.75 * u
                let len = 0.15 * (1 - 0.35 * abs(u - 0.45) * 2)
                let tip = pb + V3(-sin(ang), -cos(ang), side * 0.28) * len
                let a = world(pb.x, pb.y, pb.z + lateral(ps))
                let b = world(tip.x, tip.y, tip.z + lateral(0.5 - tip.x))
                ray(buf, cam, a, b, lit * 0.8)
            }

            // pectoral fins beat like oars
            let qs: Float = 0.31
            let hinge = V3(0.5 - qs, -0.22 * Fish.halfHeight(qs), side * Fish.halfWidth(qs) * 0.9)
            let beat = pect + (side > 0 ? 0 : 2.2)
            let open = 0.62 + 0.36 * sin(beat) - 0.25 * effort
            let back = norm(V3(-1, -0.18, 0))
            let out = norm(V3(0, -0.25, side))
            let axis = back * cos(open) + out * sin(open)
            let upv = norm(V3(0.2, 1, 0))
            for k in 0..<10 {
                let a = Float(k) / 9 * 2 - 1
                let phi = 0.8 * a + 0.22 * sin(beat - 1.3 * a)
                let len = 0.2 * (1 - 0.3 * a * a)
                let dir = axis * cos(phi) + upv * sin(phi)
                let tip = hinge + dir * len
                let lat = lateral(qs)
                let p0 = world(hinge.x, hinge.y, hinge.z + lat)
                let p1 = world(tip.x, tip.y, tip.z + lat)
                ray(buf, cam, p0, p1, lit)
            }
        }

        // tail fin: a rounded fan that trails the wave of the body
        let nc = 21
        for k in 0..<nc {
            let a = Float(k) / Float(nc - 1) * 2 - 1
            let phi = 0.82 * a
            let len = 0.23 * (1 - 0.12 * a * a)
            let y0 = Fish.halfHeight(1) * 0.9 * a
            let dx = len * cos(phi), dy = len * sin(phi)
            let p0 = world(-0.48, y0, lateral(0.98))
            let pm = world(-0.48 - dx * 0.5, y0 + dy * 0.5, lateral(0.98 + dx * 0.5 + 0.03))
            let p1 = world(-0.48 - dx, y0 + dy, lateral(0.98 + dx + 0.08))
            ray(buf, cam, p0, pm, p1, lit)
        }
    }
}
