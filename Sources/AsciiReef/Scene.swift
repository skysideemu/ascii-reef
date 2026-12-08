import Foundation
#if canImport(simd)
import simd
#endif

/// Whoever is in the water, the place they are in, and the pass that turns it all into characters.
final class ReefScene {
    let cols: Int
    let rows: Int
    let kind: SceneKind
    let seed: UInt64
    /// what of the place was left out when it was made
    let hidden: Set<Scenery>
    let buf: CellBuffer
    let place: Habitat
    var cam: Camera { place.cam }
    private(set) var time: Float = 0
    var showHUD = true
    /// How far down the fish swims, 0...1: 0 is all the way to the sand,
    /// 1 keeps it at the top.
    var lowest: Float {
        get { place.bounds.lowest }
        set { place.bounds.lowest = clampf(newValue, 0, 1) }
    }

    var showFish = true
    var showCrab = true
    private var crabShown: Bool { showCrab && place.walkable }
    /// how many crabs there are, 1...5
    var crabCount = 1 { didSet { crabCount = min(max(crabCount, 1), crabs.count) } }
    /// off while the scene settles at its start, so the fish and the crab begin as they do without jellyfish
    var showJelly = false { didSet { if showJelly && !oldValue { settleJellies() } } }
    /// next to the size this place gives them, 1 as it is
    var fishScale: Float = 1 { didSet { sizeFish() } }
    /// how many of the school swim, 1...5
    var fishCount = 1 { didSet { fishCount = min(max(fishCount, 1), school.count) } }
    /// how far the fish of a school are from one size, 0...1 either way
    var fishSpread: Float = 0 { didSet { sizeFish() } }
    /// and how far from one lowest level
    var lowestSpread: Float = 0
    var jellyScale: Float = 1 { didSet { sizeJellies() } }
    var jellyCount = 1 { didSet { jellyCount = min(max(jellyCount, 1), bloom.count) } }
    var jellySpread: Float = 0 { didSet { sizeJellies() } }
    /// how long their tentacles are next to the usual
    var tentacles: Float = 1 { didSet { dressJellies() } }
    /// and how large the arms round their mouths
    var mouthArms: Float = 1 { didSet { dressJellies() } }
    /// how much heavier than the water they are next to the usual
    var jellyWeight: Float = 1 { didSet { dressJellies() } }
    /// how far the jellyfish are from one another in each of these, 0...1 either way
    var tentaclesSpread: Float = 0 { didSet { dressJellies() } }
    var mouthArmsSpread: Float = 0 { didSet { dressJellies() } }
    var jellyWeightSpread: Float = 0 { didSet { dressJellies() } }
    var crabScale: Float = 1 { didSet { sizeCrabs() } }
    var crabSpread: Float = 0 { didSet { sizeCrabs() } }
    /// frames a second as whoever shows the scene counts them, for the status line; 0 leaves it out
    var fps: Float = 0
    /// The status line when it is not in the cells: on a grid that is not of the default size the
    /// renderer draws it over the picture, in characters of the default size.
    private(set) var hudLine: String?
    static let hudTint = V3(0.50, 0.55, 0.63)
    /// where the status line begins, in cells of the default size
    static let hudAt = (col: 4, row: 2)
    /// shown in place of the status line
    var hudText: String?
    /// Set to keep a list of what could be heard, for putting sound to a recording: when, what,
    /// how hard and where across the screen (-1...1).
    var keepsCues = false
    private(set) var cues: [(time: Float, kind: Crab.Stir.Kind, force: Float, pan: Float)] = []

    let school: [Fish]
    var fish: Fish { school[0] }
    private var swimmers: ArraySlice<Fish> { showFish ? school.prefix(fishCount) : [] }
    let crabs: [Crab]
    var crab: Crab { crabs[0] }
    private var walkers: ArraySlice<Crab> { crabShown ? crabs.prefix(crabCount) : [] }
    let bloom: [Jellyfish]
    private var drifters: ArraySlice<Jellyfish> { showJelly ? bloom.prefix(jellyCount) : [] }
    private var seabed: Seabed { place.seabed }
    private(set) var charCount = 0

    /// rgb + glyph index (0 = nothing, otherwise ASCII code - 32), one per cell
    private(set) var cells: [UInt8]
    /// soft light around the characters, rgba per cell
    private(set) var glow: [UInt8]
    /// light on what is behind the characters, rgba per cell
    private(set) var backdrop: [UInt8]
    var water: (top: V3, deep: V3) { picture == nil ? place.water : (.zero, .zero) }
    /// A picture to show instead of the scene, one colour per cell, row by row (a frame of a video):
    /// drawn in characters as the scene is, and the scene stands still meanwhile.
    var picture: [V3]?

    /// Sand off the bottom: fine silt that hangs in the water, and grains that drop straight back.
    private struct Silt { var p: V3; var v: V3; var age: Float; var life: Float; var grain: Bool }

    private var rng: RNG
    private var silt: [Silt] = []
    private var acc: Float = 0
    private var crabRng: RNG
    /// dice for each crab after the first
    private var moreCrabRng: [RNG]
    private var glowA: [V3]
    private var glowB: [V3]
    private var lit: [V3]
    /// the glow is measured in cells: more of them on a finer grid, to look the same
    private let blurAcross: (Int, Int)
    private let blurDown: Int
    private let density: Float

    /// `scattered`: the fish and the crab begin anywhere they might be, not at the one place the scene gives each.
    init(cols: Int, rows: Int, cellAspect: Float, seed: UInt64, kind: SceneKind = .reef, density: Float = 1,
         scattered: Bool = false, hidden: Set<Scenery> = []) {
        self.seed = seed
        self.hidden = hidden
        self.cols = max(cols, 8)
        self.rows = max(rows, 4)
        blurAcross = (max(Int((3 * density).rounded()), 1), max(Int((2 * density).rounded()), 1))
        blurDown = max(Int(density.rounded()), 1)
        self.density = density
        self.kind = kind
        buf = CellBuffer(cols: self.cols, rows: self.rows)
        rng = RNG(seed)
        cells = [UInt8](repeating: 0, count: self.cols * self.rows * 4)
        glow = cells
        backdrop = cells
        glowA = [V3](repeating: .zero, count: self.cols * self.rows)
        glowB = glowA
        lit = glowA

        let grid = Grid(cols: self.cols, rows: self.rows, cellAspect: cellAspect, density: density)
        switch kind {
        case .aquarium: place = Aquarium(grid: grid, seed: seed, rng: &rng, hidden: hidden)
        case .forest: place = Forest(grid: grid, seed: seed, rng: &rng, hidden: hidden)
        case .reef, .stage, .water:
            place = Reef(grid: grid, seed: seed, rng: &rng, bare: kind != .reef, open: kind == .water, hidden: hidden)
        }
        // its own dice, so the fish swims the way it did before there was a crab
        crabRng = RNG(seed ^ 0xC4AB)
        if kind == .stage || kind == .water { showFish = false }
        if kind == .water { showCrab = false }
        let place = place
        // the first where the scene puts its crab; the others anywhere it goes, clear of each other
        var walkers = [Crab(at: place.crabStart, ground: place.ground)]
        var dice = [RNG]()
        for k in 1..<5 {
            var own = RNG(seed ^ 0xC4AB ^ (UInt64(k) &* 0x9E37_79B9_7F4A_7C15))
            let c = Crab(at: place.crabStart, ground: place.ground, index: k)
            for _ in 0..<12 {
                c.scatter(&own, ground: place.ground)
                if !walkers.contains(where: { simd_length($0.pos - c.pos) < 2.6 * Crab.baseW }) { break }
            }
            walkers.append(c)
            dice.append(own)
        }
        crabs = walkers
        moreCrabRng = dice
        school = (0..<5).map { i in
            let f = Fish(size: place.fishSize, oid: i == 0 ? 1 : 300 + UInt16(i))
            let k = place.fishSize / 1.2
            f.pos = i == 0 ? place.fishStart
                : place.bounds.fit(place.fishStart + V3(Float(i % 2 == 0 ? 1 : -1) * 0.7 * k * Float((i + 1) / 2), 0.25 * k * Float(i), -0.3 * k * Float(i)))
            return f
        }
        // each begins in a part of the water of its own, further back than the fish
        let spots: [V3] = [V3(-0.55, 0.8, -0.5), V3(0.6, 0.55, -1.5), V3(0.1, 0.9, -1.0), V3(-0.8, 0.5, -1.9), V3(0.85, 0.85, 0.2)]
        let room = place.bounds
        bloom = spots.enumerated().map { i, at in
            let z = room.wall != nil ? lerp(room.zLo, room.zHi, 0.5 + 0.25 * at.z) : at.z
            let wide = room.wall ?? room.halfW * max(room.eye.z - z, 1) / room.eye.z
            let low = room.bed(at.x * wide, z)
            return Jellyfish(index: i, size: place.jellySize, at: V3(at.x * wide, lerp(low, room.ceiling(z) + 0.3 * place.fishSize, at.y), z),
                             seed: seed)
        }
        if scattered {
            var dice = RNG(seed ^ 0x5CA77E2)
            crabs[0].scatter(&dice, ground: place.ground)
            place.bounds.crab = crabs[0].pos
            for f in school { f.scatter(&dice, bounds: place.bounds) }
            for (i, j) in bloom.enumerated() { j.scatter(bounds: place.bounds, others: Array(bloom.prefix(i))) }
        }
        // let everything settle before the first frame
        for _ in 0..<90 { tick(1 / 60) }
        if kind == .water {
            showJelly = true
            settleJellies()
        }
    }

    /// What hangs from the jellyfish comes to hang the way they are going.
    private func settleJellies() {
        for _ in 0..<120 {
            for j in bloom { j.update(dt: 1 / 60, bounds: place.bounds, current: .zero, movers: [], others: []) }
        }
    }

    // MARK: simulation

    func advance(_ dt: Float) {
        if picture != nil { return }
        acc += min(max(dt, 0), 0.1)
        let h: Float = 1 / 60
        while acc >= h {
            acc -= h
            tick(h)
        }
    }

    private func cast() {
        place.school = Array(swimmers)
        place.crabs = Array(walkers)
        place.drifters = Array(drifters)
    }

    private func tick(_ h: Float) {
        time += h
        cast()
        if showFish {
            place.bounds.crab = crabShown ? crab.pos : nil
            place.bounds.crabClawsUp = crabShown && crab.rear > 0.5
            place.bounds.moreCrabs = walkers.dropFirst().map(\.pos)
            for (i, f) in swimmers.enumerated() {
                var b = place.bounds
                if lowestSpread != 0 { b.lowest = clampf(b.lowest + lowestSpread * ReefScene.lowestAt[i], 0, 1) }
                f.update(dt: h, t: time, rng: &rng, bounds: b)
            }
            keepApart()
        }
        let afoot = Array(walkers)
        for (k, c) in afoot.enumerated() {
            let nearest = swimmers.min { simd_length($0.pos - c.pos) < simd_length($1.pos - c.pos) }
            // each goes round the others
            var ground = place.ground
            for o in afoot where o !== c { ground.blocks.append((o.pos, 0.85 * (c.W + o.W) + 0.1)) }
            if k == 0 {
                c.update(dt: h, t: time, rng: &crabRng, ground: ground, fish: nearest)
            } else {
                c.update(dt: h, t: time, rng: &moreCrabRng[k - 1], ground: ground, fish: nearest)
            }
            for s in c.takeStirs() {
                if keepsCues {
                    cues.append((time, s.kind, s.force, clampf(cam.project(s.at).x / Float(cols) * 2 - 1, -1, 1)))
                }
                stir(s)
            }
        }
        // two shells cannot be in one place
        for (i, a) in afoot.enumerated() {
            for b in afoot[(i + 1)...] {
                let d = V3(b.pos.x - a.pos.x, 0, b.pos.z - a.pos.z), dist = simd_length(d)
                let room = 0.62 * (a.W + b.W)
                guard dist < room else { continue }
                let push = (dist > 1e-4 ? d / dist : V3(1, 0, 0)) * ((room - dist) * 0.5)
                a.shove(-push)
                b.shove(push)
            }
        }
        if showJelly {
            let all = Array(drifters)
            var bodies = Array(swimmers) as [Mover]
            bodies += afoot as [Mover]
            let current = place.current(time)
            for j in all {
                j.update(dt: h, bounds: place.bounds, current: current, movers: bodies, others: all.filter { $0 !== j })
            }
            keepClear(all)
        }
        place.step(dt: h, t: time, rng: &rng)
        settleSilt(h)
    }

    /// Bells make room for each other, and a fish and a bell for one another: the bell gives more.
    private func keepClear(_ all: [Jellyfish]) {
        for (i, a) in all.enumerated() {
            for b in all[(i + 1)...] { a.keepClear(of: b) }
            for f in swimmers {
                let reach = f.F * (0.45 * f.size)
                let along = clampf(simd_dot(a.pos - f.pos, reach) / simd_length_squared(reach), -1, 1)
                let d = a.pos - (f.pos + reach * along), dist = simd_length(d)
                let room = 0.2 * f.size + 0.42 * a.size
                guard dist < room else { continue }
                let push = (dist > 1e-4 ? d / dist : V3(0, 1, 0)) * (room - dist)
                a.pos += push * 0.7
                f.pos -= push * 0.3
            }
        }
    }

    private func sizeJellies() {
        for (i, j) in bloom.enumerated() { j.size = place.jellySize * jellyScale * (1 + jellySpread * ReefScene.sizeAt[i]) }
    }

    private func dressJellies() {
        for (i, j) in bloom.enumerated() {
            j.reach = tentacles * (1 + tentaclesSpread * ReefScene.reachAt[i])
            j.armScale = mouthArms * (1 + mouthArmsSpread * ReefScene.armsAt[i])
            j.weight = jellyWeight * (1 + jellyWeightSpread * ReefScene.weightAt[i])
        }
    }

    private func sizeCrabs() {
        for (i, c) in crabs.enumerated() {
            c.resize(Crab.baseW * crabScale * (1 + crabSpread * ReefScene.sizeAt[i]), ground: place.ground)
        }
    }

    /// How far each of a kind is from the middle, as a share of the spread. The first is always in
    /// the middle, and no two things are spread the same way round: the largest is not also the heaviest.
    private static let sizeAt: [Float] = [0, 1, -1, 0.5, -0.5]
    private static let lowestAt: [Float] = [0, -1, 1, -0.5, 0.5]
    private static let reachAt: [Float] = [0, -1, 1, 0.5, -0.5]
    private static let armsAt: [Float] = [0, 0.5, -0.5, -1, 1]
    private static let weightAt: [Float] = [0, -0.5, 0.5, 1, -1]

    private func sizeFish() {
        for (i, f) in school.enumerated() { f.size = place.fishSize * fishScale * (1 + fishSpread * ReefScene.sizeAt[i]) }
    }

    /// Two fish cannot be in one place: where their bodies, taken as a rod from snout to tail with some
    /// thickness, would go into each other, each is pushed half the way out.
    private func keepApart() {
        let fish = Array(swimmers)
        guard fish.count > 1 else { return }
        for i in 0..<fish.count - 1 {
            for j in (i + 1)..<fish.count {
                let a = fish[i], b = fish[j]
                let ra = 0.45 * a.size, rb = 0.45 * b.size
                let (pa, pb) = closest(a.pos + a.F * ra, a.pos - a.F * ra, b.pos + b.F * rb, b.pos - b.F * rb)
                let d = pb - pa, dist = simd_length(d)
                let room = 0.27 * (a.size + b.size)
                guard dist < room else { continue }
                let away = dist > 1e-4 ? d / dist : V3(0, 1, 0)
                let push = away * ((room - dist) * 0.5)
                a.pos -= push
                b.pos += push
            }
        }
    }

    /// The nearest points of two segments.
    private func closest(_ p1: V3, _ q1: V3, _ p2: V3, _ q2: V3) -> (V3, V3) {
        let d1 = q1 - p1, d2 = q2 - p2, r = p1 - p2
        let a = simd_dot(d1, d1), e = simd_dot(d2, d2), f = simd_dot(d2, r)
        let c = simd_dot(d1, r), b = simd_dot(d1, d2)
        let den = a * e - b * b
        var s = den > 1e-6 ? clampf((b * f - c * e) / den, 0, 1) : 0
        var t = (b * s + f) / e
        if t < 0 { t = 0; s = clampf(-c / a, 0, 1) } else if t > 1 { t = 1; s = clampf((b - c) / a, 0, 1) }
        return (p1 + d1 * s, p2 + d2 * t)
    }

    /// The sand gives where it is dug into, and what was lying loose on it goes up into the water.
    private func stir(_ s: Crab.Stir) {
        guard s.kind != .snap, seabed.bare || seabed.spread(s.at.x, s.at.z) > 1.05 else { return }
        var force = s.force
        if s.kind == .step {
            // only a foot coming down at a run raises anything, and not every one
            guard force > 0.33, crabRng.uni() < 0.35 else { return }
            force = 0.15 + 0.3 * force
        }
        let dig = s.kind == .dig
        if dig { seabed.press(s.at.x, s.at.z, radius: 0.055, depth: 0.014) }
        func fling(_ up: Float, _ out: Float, life: Float, grain: Bool) {
            guard silt.count < 400 else { return }
            let a = crabRng.range(0, TAU), away = V3(cos(a), 0, sin(a))
            silt.append(Silt(p: s.at + away * crabRng.range(0, 0.03) + V3(0, 0.012, 0),
                             v: away * out + V3(0, up, 0), age: 0, life: life, grain: grain))
        }
        let much = 0.4 + 0.6 * force
        for _ in 0..<Int(3 + 13 * force) {
            fling(crabRng.range(0.02, 0.12) * much, crabRng.range(0.04, 0.22) * much,
                  life: crabRng.range(2, 4.5), grain: false)
        }
        if dig {
            for _ in 0..<5 { fling(crabRng.range(0.15, 0.3), crabRng.range(0.04, 0.16), life: 3, grain: true) }
        }
    }

    private func settleSilt(_ h: Float) {
        var k = 0
        while k < silt.count {
            var s = silt[k]
            s.age += h
            if s.grain {
                s.v.y -= 0.9 * h
                s.v *= 1 - 0.8 * h
            } else {
                // the water stops it almost at once; then it drifts with the current and sinks slowly
                s.v *= 1 - 2.4 * h
                s.v.y -= 0.012 * h
                s.p.x += (0.025 + 0.012 * sin(time * 1.1 + s.p.z * 31 + s.life * 5)) * h
            }
            s.p += s.v * h
            let floor = seabed.height(s.p.x, s.p.z)
            if s.age > s.life || (s.grain && s.p.y < floor) {
                silt.remove(at: k)
                continue
            }
            s.p.y = max(s.p.y, floor + 0.004)
            silt[k] = s
            k += 1
        }
    }

    // MARK: drawing

    func render() {
        if let picture = picture, picture.count == cols * rows {
            draw(picture)
            return
        }
        cast()
        place.look(time)
        buf.clear()
        place.draw(buf, t: time, cast: { cam in
            for f in swimmers { f.draw(buf, cam, time: time) }
            for c in walkers { c.draw(buf, cam, time: time) }
            for j in drifters { j.draw(buf, cam, time: time) }
        }, silt: drawSilt)
        resolve()
        for i in lit.indices { lit[i] = .zero }
        place.finish(buf, backdrop: &lit, t: time)
        hudLine = nil
        if showHUD { drawHUD() }
        pack()
    }

    /// Brighter cells in denser characters, each in the colour of its place in the picture, on a dim
    /// copy of the picture so that it still reads between them.
    private func draw(_ picture: [V3]) {
        let ramp: [UInt8] = Array(" .:-=+*#%@".utf8)
        buf.clear()
        for i in 0..<cols * rows {
            let c = picture[i]
            let l = 0.299 * c.x + 0.587 * c.y + 0.114 * c.z
            // the dark of a film lifted: most of a frame is in the lowest quarter of the range
            let bright = pow(min(max(l, 0), 1), 0.55)
            buf.glyph[i] = ramp[min(Int(bright * Float(ramp.count - 1) + 0.5), ramp.count - 1)]
            // the hue of each place at the brightness of its character, so a dim one still shows its colour
            let top = max(c.x, max(c.y, c.z))
            buf.color[i] = top > 0.004 ? c * (min(bright * 1.35, 1.2) / top) : .zero
            lit[i] = c * 0.35
        }
        hudLine = nil
        pack()
    }

    private func drawSilt(_ cam: Camera) {
        let dust = rgb(226, 204, 164)
        for s in silt {
            let p = cam.project(s.p)
            if p.z < 0.6 { continue }
            if s.grain {
                buf.plot(p, s.v.y > 0 ? ch("'") : ch(","), dust * (0.9 * cam.fog(p.z)))
                continue
            }
            // thick at first and hiding what is behind it; thinned out, it only shows against the sand and the water
            let f = 1 - s.age / s.life
            if f < 0.5 {
                guard p.x >= 0, p.y >= 0, p.x < Float(cols), p.y < Float(rows) else { continue }
                let m = buf.mat[Int(p.y) * cols + Int(p.x)]
                if m != Mat.empty && m != Mat.sand && m != Mat.direct { continue }
            }
            buf.plot(p, f > 0.5 ? ch(":") : ch("."), dust * ((0.4 + 0.6 * f) * cam.fog(p.z)))
        }
    }

    private func resolve() {
        var n = 0
        let bodyN = Float(Fish.ramp.count)
        for r in 0..<rows {
            for c in 0..<cols {
                let i = r * cols + c
                switch buf.mat[i] {
                case Mat.direct:
                    n += 1

                case Mat.body:
                    n += 1
                    let l = buf.lum[i]
                    let (base, mark) = Fish.skin(buf.par[i])
                    if mark == 3 {
                        // the dark edge of a bar
                        buf.glyph[i] = ch("|")
                        buf.color[i] = base * (0.45 + 0.5 * l)
                        continue
                    }
                    if mark == 4 {
                        buf.glyph[i] = ch("_")
                        buf.color[i] = base * (0.5 + 0.5 * l)
                        continue
                    }
                    if mark == 2 {
                        buf.glyph[i] = ch("@")
                        buf.color[i] = base
                        continue
                    }
                    if mark == 1 {
                        buf.glyph[i] = ch("0")
                        buf.color[i] = base * min(1, 0.6 + 0.6 * l)
                        continue
                    }
                    let e = buf.rim(c, r)
                    if e.edge && l < 0.5 {
                        buf.glyph[i] = rimGlyph(e.gx, e.gy, round: true)
                        buf.color[i] = base * (0.3 + 0.6 * l)
                    } else {
                        let k = min(Int(pow(l, 0.85) * bodyN), Fish.ramp.count - 1)
                        buf.glyph[i] = Fish.ramp[k]
                        buf.color[i] = base * (0.36 + 0.7 * l)
                    }

                case Mat.shell, Mat.limb:
                    n += 1
                    (buf.glyph[i], buf.color[i]) = crabCell(c, r)

                case Mat.bell, Mat.frill:
                    n += 1
                    let jelly = bloom[min(Int((buf.oid[i] - Jellyfish.firstOid) / Jellyfish.oids), bloom.count - 1)]
                    (buf.glyph[i], buf.color[i]) = buf.mat[i] == Mat.bell ? jelly.bellCell(buf, c, r) : jelly.strandCell(buf, c, r)

                default:
                    if place.resolve(buf, c, r, t: time) { n += 1 }
                }
            }
        }
        charCount = n
    }

    private func crabCell(_ c: Int, _ r: Int) -> (UInt8, V3) {
        let b = buf
        let i = r * cols + c
        let l = b.lum[i], p = b.par[i]
        let fill = Crab.ramp[min(Int(pow(l, 0.85) * Float(Crab.ramp.count)), Crab.ramp.count - 1)]
        let crab = crabs.first { $0.owns(b.oid[i]) } ?? crabs[0]
        if b.mat[i] == Mat.limb {
            let base = Crab.limbColor(p.x)
            let e = b.rim(c, r)
            if p.x < 2 && !crab.outlinedLegs {
                // a leg is a bundle of strokes that run along it, darker at its edges
                return (strokeGlyph(p.y, p.z), base * ((0.42 + 0.58 * l) * (e.edge ? 0.5 : 1)))
            }
            if e.edge { return (rimGlyph(e.gx, e.gy, round: true), base * (0.42 + 0.58 * l)) }
            return (fill, base * (0.4 + 0.66 * l))
        }
        let eye = b.oid[i] != crab.shellOid
        let (base, mark) = crab.skin(p, eye: eye)
        if mark == 2 { return (ch("@"), base) }
        if eye { return (ch("0"), base * min(1, 0.55 + 0.6 * l)) }
        let e = b.rim(c, r)
        // only the sides get an outline: the shell is a few rows high
        if e.edge && abs(e.gx) > abs(e.gy) { return (e.gx > 0 ? ch("(") : ch(")"), base * (0.4 + 0.6 * l)) }
        return (fill, base * (0.4 + 0.66 * l))
    }

    private func drawHUD() {
        guard Float(rows) > 24 * density, Float(cols) > 60 * density else { return }
        let text = hudText ?? (showFish
            ? String(format: "tail %.1f Hz   speed %.2f   chars %d", fish.hz, fish.speed, charCount)
            : "chars \(charCount)") + (fps > 0 ? String(format: "   %.0f fps", fps) : "")
        let row = ReefScene.hudAt.row
        var col = ReefScene.hudAt.col
        if density != 1 {
            hudLine = text
            // room for it among the characters
            let c0 = max(Int(Float(col) * density) - 1, 0)
            let c1 = min(Int((Float(col + text.utf8.count) * density).rounded(.up)) + 1, cols)
            let r0 = max(Int(Float(row) * density) - 1, 0)
            let r1 = min(Int((Float(row + 1) * density).rounded(.up)) + 1, rows)
            for r in r0..<max(r1, r0) {
                for c in c0..<max(c1, c0) { buf.glyph[r * cols + c] = 0 }
            }
            return
        }
        let tint = ReefScene.hudTint
        for b in text.utf8 {
            if col >= cols - 1 { break }
            let i = row * cols + col
            buf.glyph[i] = b == 32 ? 0 : b
            buf.color[i] = tint
            col += 1
        }
    }

    @inline(__always) private func ink(_ g: UInt8) -> Float {
        switch g {
        case 0, 32: return 0
        case 46, 44, 39, 96: return 0.3            // . , ' `
        case 45, 95, 58, 59, 47, 92, 124, 40, 41, 43, 61, 42: return 0.6
        default: return 1
        }
    }

    private func pack() {
        let n = cols * rows
        let (glyphs, colors) = (buf.glyph, buf.color)
        // through pointers: a write into an array held by the scene checks first that no one else holds it
        cells.withUnsafeMutableBufferPointer { cells in
        glowA.withUnsafeMutableBufferPointer { glowA in
            for i in 0..<n {
                let g = glyphs[i]
                let c = colors[i]
                cells[i * 4] = UInt8(clamp01(c.x) * 255)
                cells[i * 4 + 1] = UInt8(clamp01(c.y) * 255)
                cells[i * 4 + 2] = UInt8(clamp01(c.z) * 255)
                cells[i * 4 + 3] = g > 32 && g < 127 ? g - 32 : 0
                glowA[i] = c * ink(g)
            }
        }}
        // blur: wide across, narrow down (cells are twice as tall as wide)
        glowA.withUnsafeMutableBufferPointer { a in
        glowB.withUnsafeMutableBufferPointer { b in
            let a = a.baseAddress!, b = b.baseAddress!
            blurH(a, b, blurAcross.0)
            blurH(b, a, blurAcross.1)
            blurV(a, b, blurDown)
            blurV(b, a, blurDown)
        }}
        glow.withUnsafeMutableBufferPointer { glow in
        backdrop.withUnsafeMutableBufferPointer { backdrop in
        glowA.withUnsafeBufferPointer { glowA in
        lit.withUnsafeBufferPointer { lit in
            for i in 0..<n {
                let c = glowA[i]
                glow[i * 4] = UInt8(clamp01(c.x) * 255)
                glow[i * 4 + 1] = UInt8(clamp01(c.y) * 255)
                glow[i * 4 + 2] = UInt8(clamp01(c.z) * 255)
                glow[i * 4 + 3] = 255
                let b = lit[i]
                backdrop[i * 4] = UInt8(clamp01(b.x) * 255)
                backdrop[i * 4 + 1] = UInt8(clamp01(b.y) * 255)
                backdrop[i * 4 + 2] = UInt8(clamp01(b.z) * 255)
                backdrop[i * 4 + 3] = 255
            }
        }}}}
    }

    private func blurH(_ src: UnsafeMutablePointer<V3>, _ dst: UnsafeMutablePointer<V3>, _ rad: Int) {
        let k = 1 / Float(2 * rad + 1)
        for r in 0..<rows {
            let o = r * cols
            var sum = V3.zero
            for c in -rad...rad { sum += src[o + min(max(c, 0), cols - 1)] }
            for c in 0..<cols {
                dst[o + c] = sum * k
                sum += src[o + min(c + rad + 1, cols - 1)] - src[o + max(c - rad, 0)]
            }
        }
    }

    private func blurV(_ src: UnsafeMutablePointer<V3>, _ dst: UnsafeMutablePointer<V3>, _ rad: Int) {
        let k = 1 / Float(2 * rad + 1)
        for c in 0..<cols {
            var sum = V3.zero
            for r in -rad...rad { sum += src[min(max(r, 0), rows - 1) * cols + c] }
            for r in 0..<rows {
                dst[r * cols + c] = sum * k
                sum += src[min(r + rad + 1, rows - 1) * cols + c] - src[max(r - rad, 0) * cols + c]
            }
        }
    }

    /// The frame as plain text (for tests and curiosity).
    func text() -> String {
        var out = ""
        for r in 0..<rows {
            var line = [UInt8]()
            for c in 0..<cols {
                let g = buf.glyph[r * cols + c]
                line.append(g > 32 && g < 127 ? g : 32)
            }
            out += String(decoding: line, as: UTF8.self) + "\n"
        }
        return out
    }
}
