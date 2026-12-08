// Shows the built .saver as the desktop picture: one borderless window per
// screen at the desktop level, under the icons and every app window.
//
//   reef-wallpaper build/AsciiReef.saver               until it is stopped
//   reef-wallpaper build/AsciiReef.saver --seconds 5   then report the frames drawn and exit
//   reef-wallpaper build/AsciiReef.saver --video FILE  that video in characters, over and over, instead of a scene
//   reef-wallpaper build/AsciiReef.saver --film FILE   that video as it is, over and over (one made in characters already)

import AppKit
import AVFoundation
import ImageIO
import ScreenSaver

// the saver leaves out the music and the status line, and stays when the real saver stops
setenv("ASCII_REEF_WALLPAPER", "1", 1)

var path = "build/AsciiReef.saver"
var seconds = 0.0
var film: String?
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    if a == "--seconds" {
        seconds = Double(args.isEmpty ? "" : args.removeFirst()) ?? 0
    } else if a == "--film", !args.isEmpty {
        film = (args.removeFirst() as NSString).expandingTildeInPath
    } else if a == "--video", !args.isEmpty {
        setenv("ASCII_REEF_VIDEO", args.removeFirst(), 1)
    } else {
        path = a
    }
}
if seconds > 0 { setenv("ASCII_REEF_MEASURE", "1", 1) }

guard let bundle = Bundle(path: path), bundle.load(),
      let cls = bundle.principalClass as? ScreenSaverView.Type
else {
    FileHandle.standardError.write("cannot load \(path)\n".data(using: .utf8)!)
    exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)  // no Dock icon, no menu bar
// an app in the background with no window of its own in front is put to sleep by App Nap: its frames
// come late and run on the slow cores, where each costs three times the processor's time; sleep stays allowed
let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "the desktop picture moves")

var windows: [NSWindow] = []

// a film is played by the video hardware: next to nothing for the processor
let player = AVQueuePlayer()
let looper = film.map { AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: URL(fileURLWithPath: $0))) }
if film != nil {
    player.isMuted = true
    player.preventsDisplaySleepDuringVideoPlayback = false
    player.play()
}

// While Spaces slide past each other, macOS shows its own desktop picture, and windows on all Spaces come only
// after: so that picture is kept the frame of the film now showing, made again on each change of Space.
let stills = film.map { AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: $0))) }
var stillName = 0
func keepStill() {
    guard let stills = stills else { return }
    stills.generateCGImagesAsynchronously(forTimes: [NSValue(time: player.currentTime())]) { _, image, _, result, _ in
        guard result == .succeeded, let image = image else { return }
        DispatchQueue.main.async {
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("AsciiReef")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // a new name each time: macOS keeps showing what it read from a name it already knows
            stillName = 1 - stillName
            let url = dir.appendingPathComponent("still-\(stillName).jpg")
            guard let out = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            guard CGImageDestinationFinalize(out) else { return }
            for screen in NSScreen.screens {
                try? NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [
                    .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, .allowClipping: true,
                ])
            }
        }
    }
}
if film != nil {
    keepStill()
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                      object: nil, queue: .main) { _ in keepStill() }
    // nothing played while windows hide all of the desktop
    NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                           object: nil, queue: .main) { _ in
        if windows.contains(where: { $0.occlusionState.contains(.visible) }) { player.play() } else { player.pause() }
    }
}

// a window per screen, made again when screens come, go or change size
func cover() {
    for w in windows {
        (w.contentView as? ScreenSaverView)?.stopAnimation()
        w.close()
    }
    windows = NSScreen.screens.compactMap { screen in
        let frame = NSRect(origin: .zero, size: screen.frame.size)
        let view: NSView
        if film != nil {
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspectFill
            view = NSView(frame: frame)
            view.layer = layer
            view.wantsLayer = true
        } else {
            guard let saver = cls.init(frame: frame, isPreview: false) else { return nil }
            view = saver
        }
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)))
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.contentView = view
        w.setFrame(screen.frame, display: false)
        w.orderFront(nil)
        (view as? ScreenSaverView)?.startAnimation()
        return w
    }
}

var startedAt = 0.0, cpuAtStart = 0.0
cover()
NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                       object: nil, queue: .main) { _ in cover() }

if seconds > 0 {
    // from here on: loading the bundle and making the windows are not what is measured
    DispatchQueue.main.async {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        startedAt = CACurrentMediaTime()
        cpuAtStart = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        if film != nil {
            print("\(windows.count) screen(s), film: \(player.currentItem?.status == .readyToPlay ? "playing" : "not playing")")
            exit(player.currentItem?.status == .readyToPlay ? 0 : 1)
        }
        let drawn = windows.map { ($0.contentView?.value(forKey: "framesDrawn") as? Int) ?? 0 }
        print("\(windows.count) screen(s), frames drawn: \(drawn)")
        // where the processor's time goes: the scene, the Metal draw (waiting for the GPU included), and all of it
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        let cpu = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        for (w, n) in zip(windows, drawn) where n > 0 {
            let v = w.contentView!
            let sc = (v.value(forKey: "sceneSeconds") as? Double) ?? 0, dr = (v.value(forKey: "drawSeconds") as? Double) ?? 0
            print(String(format: "%@: scene %.1f ms, draw %.1f ms per frame", (v.value(forKey: "sceneName") as? String) ?? "?", sc * 1000 / Double(n), dr * 1000 / Double(n)))
        }
        print(String(format: "process: %.0f%% of one core over %.0f s", (cpu - cpuAtStart) / (CACurrentMediaTime() - startedAt) * 100, CACurrentMediaTime() - startedAt))
        for w in windows { (w.contentView as? ScreenSaverView)?.stopAnimation() }
        if let v = windows.first?.contentView, let b = v.value(forKey: "benchmark") as? String { print(b) }
        exit(!drawn.isEmpty && drawn.allSatisfy { $0 > 0 } ? 0 : 1)
    }
}
app.run()
