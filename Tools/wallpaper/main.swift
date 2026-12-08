// Shows the built .saver as the desktop picture: one borderless window per
// screen at the desktop level, under the icons and every app window.
//
//   reef-wallpaper build/AsciiReef.saver               until it is stopped
//   reef-wallpaper build/AsciiReef.saver --seconds 5   then report the frames drawn and exit

import AppKit
import ScreenSaver

// the saver leaves out the music and the status line, and stays when the real saver stops
setenv("ASCII_REEF_WALLPAPER", "1", 1)

var path = "build/AsciiReef.saver"
var seconds = 0.0
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    if a == "--seconds" { seconds = Double(args.isEmpty ? "" : args.removeFirst()) ?? 0 } else { path = a }
}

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

// a window per screen, made again when screens come, go or change size
func cover() {
    for w in windows {
        (w.contentView as? ScreenSaverView)?.stopAnimation()
        w.close()
    }
    windows = NSScreen.screens.compactMap { screen in
        guard let view = cls.init(frame: NSRect(origin: .zero, size: screen.frame.size), isPreview: false) else { return nil }
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)))
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.contentView = view
        w.setFrame(screen.frame, display: false)
        w.orderFront(nil)
        view.startAnimation()
        return w
    }
}

cover()
NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                       object: nil, queue: .main) { _ in cover() }

if seconds > 0 {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        let drawn = windows.map { ($0.contentView?.value(forKey: "framesDrawn") as? Int) ?? 0 }
        print("\(windows.count) screen(s), frames drawn: \(drawn)")
        exit(!drawn.isEmpty && drawn.allSatisfy { $0 > 0 } ? 0 : 1)
    }
}
app.run()
