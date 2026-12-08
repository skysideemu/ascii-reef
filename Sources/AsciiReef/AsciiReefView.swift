import AppKit
import ScreenSaver
import os

private let log = Logger(subsystem: "com.a0s.AsciiReef", category: "saver")

@objc(AsciiReefView)
public final class AsciiReefView: ScreenSaverView {
    private var canvas: SurfaceCanvas?
    /// The displays draw their scenes one after another on a thread of their own, as long as that keeps up.
    /// When frames are left out there, each display draws on its own: threads running side by side keep
    /// up further, but cost a third more of the processor, so they are not the first choice.
    private static let together = DispatchQueue(label: "com.a0s.AsciiReef.scenes", qos: .userInteractive)
    private let alone = DispatchQueue(label: "com.a0s.AsciiReef.scene", qos: .userInteractive)
    private static var apart = false
    /// frames left out while together, and since when they are counted
    private static var missed = (count: 0, since: 0.0)
    /// how long the last frame took to work out and draw, seconds
    private var took: Double = 0
    /// a frame is being drawn: the scene and the canvas are the other thread's until it is back
    private var busy = false
    private var scene: ReefScene?
    private var lastFrame: CFTimeInterval = 0
    private var holdsMusic = false
    private var musicPending = false
    private var musicDeadline: CFTimeInterval = 0
    private var stopped = false
    private var showHUD = true
    private var charSize: Float = 1
    private var options = Settings.options(for: .reef)
    private var choice = SceneChoice.random
    private var kind = SceneKind.reef
    /// the scene a random choice came to, for as long as this run of the saver lasts
    private var drawn = AsciiReefView.anyScene()
    private var stage: Stage?
    private static let live = NSHashTable<AsciiReefView>.weakObjects()
    /// shown as the desktop picture by Tools/wallpaper: no music, no status line, no leaving with the saver
    private static let isWallpaper = ProcessInfo.processInfo.environment["ASCII_REEF_WALLPAPER"] != nil
    /// The desktop picture is there all day and moves slowly: half the saver's frames, half its share of the processor.
    private static let wallpaperFPS = 15
    /// `reef-wallpaper --video FILE`: that video instead of a scene, at the pace of a film
    private static let videoPath = ProcessInfo.processInfo.environment["ASCII_REEF_VIDEO"]
    private static var pace: Int { isWallpaper ? (videoPath != nil ? 30 : wallpaperFPS) : Settings.fps }
    private lazy var video: VideoSource? = AsciiReefView.videoPath.flatMap { VideoSource(path: $0) }
    /// `reef-wallpaper --seconds`: drawn even under the terminal it was started from
    private static let measuring = ProcessInfo.processInfo.environment["ASCII_REEF_MEASURE"] != nil
    private var startedAt: CFTimeInterval = 0
    private var dismissedAt: CFTimeInterval?
    private var lastWatch: CFTimeInterval = 0
    private var dormant = false
    /// frames that made it to the screen (the test host reads this)
    @objc public private(set) dynamic var framesDrawn = 0
    /// seconds spent working out the scene, and drawing it with Metal, over all frames (the wallpaper host reports them)
    @objc public private(set) dynamic var sceneSeconds = 0.0
    @objc public private(set) dynamic var drawSeconds = 0.0
    @objc public var sceneName: String { scene?.kind.rawValue ?? "" }

    /// The same scene worked out frame after frame, on threads of different kinds, with no pause and with the
    /// wallpaper's pause between frames: how fast the processor is for each. Milliseconds a frame.
    /// Stop the animation first.
    @objc public var benchmark: String {
        guard let r = canvas?.renderer, r.cols > 0 else { return "" }
        let scene = { () -> ReefScene in
            let s = ReefScene(cols: r.cols, rows: r.rows, cellAspect: r.cellAspect, seed: 7, kind: self.kind,
                              density: r.density, scattered: true, hidden: self.options.hidden)
            self.options.apply(to: s)
            s.showHUD = false
            for _ in 0..<30 { s.advance(1 / 15); s.render() }
            return s
        }
        /// `pause`: seconds between two frames, as the wallpaper has them
        func frames(_ s: ReefScene, pause: Double) -> Double {
            let n = pause > 0 ? 20 : 60
            var took = 0.0
            for _ in 0..<n {
                if pause > 0 { usleep(useconds_t(pause * 1e6)) }
                let began = CACurrentMediaTime()
                s.advance(1 / 15)
                s.render()
                took += CACurrentMediaTime() - began
            }
            return took * 1000 / Double(n)
        }
        func onQueue(_ qos: DispatchQoS.QoSClass, pause: Double) -> Double {
            var ms = 0.0
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: qos).async {
                ms = frames(scene(), pause: pause)
                done.signal()
            }
            done.wait()
            return ms
        }
        func onRealtime(pause: Double) -> Double {
            var ms = 0.0
            let done = DispatchSemaphore(value: 0)
            let t = Thread {
                AsciiReefView.makeRealtime(period: 1 / Double(AsciiReefView.wallpaperFPS))
                ms = frames(scene(), pause: pause)
                done.signal()
            }
            t.start()
            done.wait()
            return ms
        }
        let pause = 1 / Double(AsciiReefView.wallpaperFPS)
        return String(format: """
            scene without pauses: %.1f ms on the fast thread, %.1f ms on a background one
            scene with pauses:    %.1f ms on the fast thread, %.1f ms on a realtime one
            """, onQueue(.userInteractive, pause: 0), onQueue(.background, pause: 0),
            onQueue(.userInteractive, pause: pause), onRealtime(pause: pause))
    }

    /// Tells the scheduler that the calling thread has a little work at a steady pace, every `period` seconds,
    /// to be done on time: as sound is. It then runs on the fast cores from the start of each burst.
    static func makeRealtime(period: Double) {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        func ticks(_ s: Double) -> UInt32 { UInt32(s * 1e9 * Double(tb.denom) / Double(tb.numer)) }
        // the work takes about 2 ms; allowed more, so a slow frame is not taken for one that runs away
        var policy = thread_time_constraint_policy_data_t(
            period: ticks(period), computation: ticks(0.008), constraint: ticks(period / 2), preemptible: 1)
        let count = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count)
            }
        }
        if result != KERN_SUCCESS { log.error("realtime: \(result)") }
    }

    public override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        setUp()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        if holdsMusic { Music.shared.release() }
        stage?.close()
    }

    private func setUp() {
        animationTimeInterval = 1 / Double(AsciiReefView.pace)
        wantsLayer = true
        AsciiReefView.live.add(self)
        log.info("view \(Int(self.bounds.width))x\(Int(self.bounds.height)) in \(ProcessInfo.processInfo.processName, privacy: .public)[\(getpid())]")

        guard let cv = SurfaceCanvas(size: bounds.size) else { return }
        cv.autoresizingMask = [.width, .height]
        addSubview(cv)
        canvas = cv

        // Since macOS 14 the host process is kept around after the saver is
        // dismissed and stopAnimation is not always called, so listen for
        // the system-wide notice as well.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(saverWillStop),
            name: Notification.Name("com.apple.screensaver.willstop"), object: nil)
    }

    /// The little picture in System Settings, as opposed to the real thing.
    /// Judged by size: `isPreview` is not reliable on recent systems.
    private var isThumbnail: Bool {
        bounds.width < 520 || bounds.height < 340
    }

    public override func startAnimation() {
        super.startAnimation()
        stopped = false
        lastFrame = 0
        startedAt = CACurrentMediaTime()
        dismissedAt = nil
        dormant = false
        log.info("start \(Int(self.bounds.width))x\(Int(self.bounds.height))")
        drawn = AsciiReefView.anyScene()
        readOptions()
        // Decided over the first seconds: the view has to get its real size
        // first, and the system takes a moment to bring the saver forward.
        musicPending = true
        musicDeadline = CACurrentMediaTime() + 10
    }

    public override func stopAnimation() {
        super.stopAnimation()
        log.info("stop \(Int(self.bounds.width))x\(Int(self.bounds.height))")
        stage?.close()
        musicPending = false
        if holdsMusic {
            holdsMusic = false
            Music.shared.release()
        }
    }

    /// System Settings loads the saver into the same kind of host process
    /// as the real screen saver does: a small preview and, out of sight, a
    /// full-size one that can outlive the Settings window. Nothing about the
    /// view or its window tells that one from the real thing. What does is
    /// who is in front: the login window, which shows the real saver (since
    /// macOS 26 without ScreenSaverEngine running at all), or
    /// ScreenSaverEngine. During a preview it is System Settings, and for a
    /// left-over instance whatever the user is working in.
    /// Any other host (the test host, for one) is taken at its word.
    private var isRealScreenSaver: Bool {
        guard ProcessInfo.processInfo.processName == "legacyScreenSaver" else { return true }
        if AsciiReefView.isRunning("com.apple.ScreenSaver.Engine") {
            return true
        }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
    }

    private static func anyScene() -> SceneKind { [.reef, .aquarium, .forest].randomElement() ?? .reef }

    private func readOptions() {
        // a view that is running takes the new pace as it is set
        animationTimeInterval = 1 / Double(AsciiReefView.pace)
        showHUD = Settings.hud && !AsciiReefView.isWallpaper
        charSize = Settings.charSize
        choice = Settings.scene
        // `make reef` and `make aquarium` ask for a scene by name
        if let asked = ProcessInfo.processInfo.environment["ASCII_REEF_SCENE"].flatMap(SceneChoice.init) { choice = asked }
        switch choice {
        case .reef: kind = .reef
        case .aquarium: kind = .aquarium
        case .forest: kind = .forest
        case .random: kind = drawn
        }
        options = Settings.options(for: kind)
    }

    private func startMusicIfWanted() {
        // cheapest first: this runs on every frame until the music is decided
        guard !AsciiReefView.isWallpaper, !holdsMusic, !isThumbnail, Settings.music, isRealScreenSaver else { return }
        holdsMusic = true
        Music.shared.acquire(volume: Settings.volume)
    }

    @objc private func saverWillStop(_ note: Notification) {
        guard !isThumbnail, !AsciiReefView.isWallpaper else { return }
        log.info("willstop: leaving")
        stopped = true
        musicPending = false
        holdsMusic = false
        Music.shared.stopAll(fade: 0.25)
        if #available(macOS 14.0, *) {
            // Nothing will ask us to go away; without this the process (and
            // the music) would live on behind the desktop.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { exit(0) }
        }
    }

    public override func draw(_ rect: NSRect) {
        NSColor.black.setFill()
        rect.fill()
    }

    public override func animateOneFrame() {
        guard !stopped else { return }
        watchForDismissal()
        guard !dormant else { return }
        drawFrame()
    }

    private static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private static var screenIsLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// Behind the lock screen the saver goes on; the System Settings preview
    /// is a full-size view shown scaled down.
    private var mayBeSeen: Bool {
        isRealScreenSaver || AsciiReefView.screenIsLocked
            || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences"
    }

    /// The host can outlive the saver and keep asking for frames (seen: 20 hours).
    private func watchForDismissal() {
        let now = CACurrentMediaTime()
        guard !isThumbnail, now - lastWatch >= 1 else { return }
        lastWatch = now
        if mayBeSeen {
            if dormant || dismissedAt != nil { log.info("may be seen again") }
            dormant = false
            dismissedAt = nil
            return
        }
        if dormant {
            leaveIfNothingToShow()
            return
        }
        let sinceStart = now - startedAt
        let sinceInput = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if dismissedAt == nil, sinceStart > 3, sinceInput < sinceStart - 2 {
            dismissedAt = now - sinceInput
            log.info("input \(Int(sinceInput)) s ago, \(Int(sinceStart)) s after the start: dismissed")
        }
        if let at = dismissedAt, now - at > 60 { goDormant() }
    }

    private func goDormant() {
        dormant = true
        musicPending = false
        if holdsMusic {
            holdsMusic = false
            Music.shared.release()
        }
        scene = nil
        canvas?.clear()
        let all = AsciiReefView.live.allObjects
        log.notice("dormant; \(all.filter { !$0.dormant }.count) of \(all.count) views still drawing")
        leaveIfNothingToShow()
    }

    private func leaveIfNothingToShow() {
        guard ProcessInfo.processInfo.processName == "legacyScreenSaver",
              AsciiReefView.live.allObjects.allSatisfy({ $0.dormant }),
              !AsciiReefView.isRunning("com.apple.systempreferences") else { return }
        log.notice("nothing left to show: leaving")
        exit(0)
    }

    private func drawFrame() {
        guard let canvas = canvas else { return }
        // a frame that is not ready when the next is due is not waited for: that one is left out
        if busy {
            AsciiReefView.missedOne()
            return
        }
        // the desktop picture under windows that hide all of it: nothing to draw
        if AsciiReefView.isWallpaper, !AsciiReefView.measuring, let w = window, !w.occlusionState.contains(.visible) { return }
        if musicPending {
            startMusicIfWanted()
            if holdsMusic || CACurrentMediaTime() > musicDeadline { musicPending = false }
        }

        // a new scene when the grid changes, and now and then on a very long
        // run, before its clock loses precision
        guard let resized = canvas.layout(charSize: charSize) else { return }
        let renderer = canvas.renderer
        if resized || scene == nil || scene?.cols != renderer.cols || scene?.rows != renderer.rows
            || scene?.kind != kind || scene?.hidden != options.hidden || (scene?.time ?? 0) > 6 * 3600 {
            scene = ReefScene(
                cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect,
                seed: UInt64.random(in: 1...UInt64.max >> 1), kind: kind, density: renderer.density,
                scattered: true, hidden: options.hidden)
            log.info("scene: \(self.kind.rawValue, privacy: .public)")
        }
        guard let scene = scene else { return }

        let now = CACurrentMediaTime()
        let dt = lastFrame == 0 ? 1.0 / 30.0 : now - lastFrame
        lastFrame = now
        scene.showHUD = showHUD && !isThumbnail
        scene.fps = canvas.fps
        options.apply(to: scene)
        if let video = video {
            // black until the first frame of the video is there
            scene.picture = video.colors(cols: scene.cols, rows: scene.rows, cellAspect: renderer.cellAspect)
                ?? [V3](repeating: .zero, count: scene.cols * scene.rows)
        }
        guard let frame = canvas.next() else { return }
        busy = true
        if AsciiReefView.apart {
            // what they take apart is more than they would take together, so this is on the safe side
            let all = AsciiReefView.live.allObjects.filter { !$0.dormant }.reduce(0) { $0 + $1.took }
            if all < 0.5 * animationTimeInterval { AsciiReefView.apart = false }
        }
        (AsciiReefView.apart ? alone : AsciiReefView.together).async { [weak self] in
            let began = CACurrentMediaTime()
            scene.advance(Float(dt))
            scene.render()
            let rendered = CACurrentMediaTime()
            let drawn = canvas.draw(scene, into: frame)
            let took = CACurrentMediaTime() - began
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = false
                self.took = took
                self.sceneSeconds += rendered - began
                self.drawSeconds += took - (rendered - began)
                // not if the scene was dropped or changed meanwhile
                if drawn, self.scene === scene, canvas.present(frame) { self.framesDrawn += 1 }
            }
        }
    }

    /// Together, a few frames left out within two seconds send the displays apart; one now and then does not.
    private static func missedOne() {
        guard !apart else { return }
        let now = CACurrentMediaTime()
        if now - missed.since > 2 { missed = (0, now) }
        missed.count += 1
        if missed.count >= 6 {
            apart = true
            missed = (0, now)
            log.info("the displays draw apart")
        }
    }

    // MARK: options

    public override var hasConfigureSheet: Bool { true }

    public override var configureSheet: NSWindow? {
        let s = stage ?? Stage()
        stage = s
        log.info("options")
        s.onChange = { [weak self] in
            guard let self = self else { return }
            self.readOptions()
            if Settings.music {
                if self.isAnimating && !self.holdsMusic {
                    self.startMusicIfWanted()
                }
                Music.shared.setVolume(Settings.volume)
            } else if self.holdsMusic {
                self.holdsMusic = false
                Music.shared.release()
            }
        }
        return s.prepare()
    }
}
