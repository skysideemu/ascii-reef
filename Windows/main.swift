// ASCII Reef as a live desktop background on Windows: one scene across all monitors, drawn on
// the CPU into a window behind the desktop icons.
//
//   AsciiReef.exe [--scene aquarium|reef|forest|random] [--fps 30]   aquarium by default
//   AsciiReef.exe --install [options]   start with Windows (HKCU Run), with these options
//   AsciiReef.exe --uninstall           no longer start with Windows, and close the running one

import Foundation
import WinSDK

// MARK: options

var choice = "aquarium"
var fps = 30
var install = false, uninstall = false
var kept: [String] = []
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--scene":
        choice = args.isEmpty ? choice : args.removeFirst()
        kept += [a, choice]
    case "--fps":
        fps = min(max(Int(args.isEmpty ? "" : args.removeFirst()) ?? 30, 1), 120)
        kept += [a, String(fps)]
    case "--install": install = true
    case "--uninstall": uninstall = true
    default:
        print("unknown option \(a)\nAsciiReef.exe [--scene reef|aquarium|forest|random] [--fps 30] [--install | --uninstall]")
        exit(2)
    }
}

extension String {
    /// UTF-16 with the 0 at the end, for the W functions
    var wide: [WCHAR] { Array(utf16) + [0] }
}

// MARK: autostart

let mainClass = "AsciiReefMain".wide
let runKey = "Software\\Microsoft\\Windows\\CurrentVersion\\Run".wide
let runName = "AsciiReef".wide
// HKEY_CURRENT_USER is a macro with a cast in it, which Swift does not import
let hkcu = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))

if install {
    var path = [WCHAR](repeating: 0, count: 32768)
    let n = Int(GetModuleFileNameW(nil, &path, DWORD(path.count)))
    let exe = String(decoding: path[0..<n], as: UTF16.self)
    let line = (["\"\(exe)\""] + kept).joined(separator: " ").wide
    let r = RegSetKeyValueW(hkcu, runKey, runName, DWORD(REG_SZ), line, DWORD(line.count * 2))
    print(r == ERROR_SUCCESS ? "AsciiReef starts with Windows: \(exe)" : "could not write the Run key: \(r)")
    exit(r == ERROR_SUCCESS ? 0 : 1)
}
if uninstall {
    let r = RegDeleteKeyValueW(hkcu, runKey, runName)
    print(r == ERROR_SUCCESS || r == ERROR_FILE_NOT_FOUND ? "AsciiReef no longer starts with Windows" : "could not delete the Run value: \(r)")
    if let running = FindWindowW(mainClass, nil) { PostMessageW(running, UINT(WM_CLOSE), 0, 0) }
    exit(0)
}
// one at a time
if FindWindowW(mainClass, nil) != nil { exit(0) }

_ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4))  // per monitor v2: real pixels
let instance = GetModuleHandleW(nil)

// MARK: glyphs

/// The characters from " " on in Consolas, one per cell, white on black: what `ReefRenderer.makeAtlas` makes with Core Text.
func gdiAtlas(cw: Int, ch: Int) -> [UInt8] {
    let w = cw * 96
    let dc = CreateCompatibleDC(nil)
    defer { DeleteDC(dc) }
    func font(_ px: Int32) -> HFONT? {
        CreateFontW(-px, 0, 0, 0, Int32(FW_MEDIUM), 0, 0, 0, DWORD(DEFAULT_CHARSET), DWORD(OUT_TT_PRECIS),
                    DWORD(CLIP_DEFAULT_PRECIS), DWORD(ANTIALIASED_QUALITY), DWORD(FIXED_PITCH | FF_MODERN), "Consolas".wide)
    }
    // size the font so that one advance is one cell
    let probe = font(100)
    var old = SelectObject(dc, probe)
    var adv = SIZE()
    GetTextExtentPoint32W(dc, "0".wide, 1, &adv)
    SelectObject(dc, old)
    DeleteObject(probe)
    let ratio = adv.cx > 1 ? Double(adv.cx) / 100 : 0.55
    let f = font(Int32((Double(cw) / ratio).rounded()))
    defer { DeleteObject(f) }

    var bi = BITMAPINFO()
    bi.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
    bi.bmiHeader.biWidth = Int32(w)
    bi.bmiHeader.biHeight = -Int32(ch)
    bi.bmiHeader.biPlanes = 1
    bi.bmiHeader.biBitCount = 32
    bi.bmiHeader.biCompression = DWORD(BI_RGB)
    var bits: UnsafeMutableRawPointer?
    guard let bmp = CreateDIBSection(dc, &bi, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits = bits else { return [] }
    defer { DeleteObject(bmp) }
    let oldBmp = SelectObject(dc, bmp)
    old = SelectObject(dc, f)
    SetTextColor(dc, 0x00FF_FFFF)
    SetBkMode(dc, Int32(TRANSPARENT))
    var tm = TEXTMETRICW()
    GetTextMetricsW(dc, &tm)
    // the baseline where Core Text puts it, counted from the top
    let fromBottom = ((Double(ch) - Double(tm.tmAscent + tm.tmDescent)) / 2 + Double(tm.tmDescent)).rounded()
    let top = Int32(Double(ch) - fromBottom) - tm.tmAscent
    for i in 1..<95 {
        var c = [WCHAR(32 + i)]
        var clip = RECT(left: Int32(i * cw), top: 0, right: Int32(i * cw + cw), bottom: Int32(ch))
        ExtTextOutW(dc, Int32(i * cw), top, UINT(ETO_CLIPPED), &clip, &c, 1, nil)
    }
    GdiFlush()
    SelectObject(dc, old)
    SelectObject(dc, oldBmp)
    let px = bits.assumingMemoryBound(to: UInt32.self)
    return (0..<w * ch).map { UInt8(truncatingIfNeeded: px[$0] >> 8) }
}

// MARK: the window behind the icons

func className(_ h: HWND?) -> String {
    var buf = [WCHAR](repeating: 0, count: 64)
    let n = Int(GetClassNameW(h, &buf, 64))
    return String(decoding: buf[0..<n], as: UTF16.self)
}

/// The window to draw into and the one to go below. Before Windows 11 24H2 that is the WorkerW
/// Progman makes behind the icons when it is asked to; from 24H2 the icons (SHELLDLL_DefView)
/// are a child of Progman, and the wallpaper goes between them and Progman's WorkerW.
func desktop() -> (parent: HWND, below: HWND?)? {
    guard let progman = FindWindowW("Progman".wide, nil) else { return nil }
    var result: DWORD_PTR = 0
    SendMessageTimeoutW(progman, 0x052C, 0xD, 0x1, UINT(SMTO_NORMAL), 1000, &result)
    if let icons = FindWindowExW(progman, nil, "SHELLDLL_DefView".wide, nil) { return (progman, icons) }
    var worker: HWND?
    withUnsafeMutablePointer(to: &worker) { out in
        _ = EnumWindows({ top, out in
            if FindWindowExW(top, nil, "SHELLDLL_DefView".wide, nil) != nil,
               let w = FindWindowExW(nil, top, "WorkerW".wide, nil) {
                UnsafeMutablePointer<HWND?>(bitPattern: Int(out))!.pointee = w
                return false
            }
            return true
        }, LPARAM(Int(bitPattern: out)))
    }
    return worker.map { ($0, nil) }
}

/// One scene across every monitor. Each shows its own stretch of it from top to bottom, so a monitor
/// smaller or set higher than the others has nothing cut off: the scene is as tall as the tallest, and
/// is drawn smaller on the others.
final class Screen {
    struct Part {
        let hwnd: HWND
        let rect: RECT
        /// where in the scene, pixels
        let srcX: Int32
        let srcW: Int32
    }
    let parts: [Part]
    let height: Int32
    let dc: HDC
    let bitmap: HBITMAP
    let pixels: UnsafeMutablePointer<UInt32>
    let renderer = CPURenderer(makeAtlas: gdiAtlas)
    let kind: SceneKind
    var scene: ReefScene?
    var last: UInt64 = 0

    init?(monitors: [RECT], parent: HWND, below: HWND?) {
        let h = monitors.map { $0.bottom - $0.top }.max() ?? 0
        height = h
        var w: Int32 = 0
        var parts: [Part] = []
        for m in monitors.sorted(by: { $0.left < $1.left }) {
            let mw = m.right - m.left, mh = m.bottom - m.top
            guard mw > 0, mh > 0 else { continue }
            let srcW = Int32((Double(mw) * Double(h) / Double(mh)).rounded())
            var tl = POINT(x: m.left, y: m.top)
            ScreenToClient(parent, &tl)
            guard let hwnd = CreateWindowExW(DWORD(WS_EX_LAYERED | WS_EX_NOACTIVATE), screenClass, nil,
                                             DWORD(WS_CHILD | WS_VISIBLE), tl.x, tl.y, mw, mh, parent, nil, instance, nil)
            else { continue }
            SetLayeredWindowAttributes(hwnd, 0, 255, DWORD(LWA_ALPHA))
            if let below = below {
                SetWindowPos(hwnd, below, 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE))
            }
            parts.append(Part(hwnd: hwnd, rect: m, srcX: w, srcW: srcW))
            w += srcW
        }
        guard w > 0, h > 0 else { return nil }
        var bi = BITMAPINFO()
        bi.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        bi.bmiHeader.biWidth = w
        bi.bmiHeader.biHeight = -h
        bi.bmiHeader.biPlanes = 1
        bi.bmiHeader.biBitCount = 32
        bi.bmiHeader.biCompression = DWORD(BI_RGB)
        var bits: UnsafeMutableRawPointer?
        guard let dc = CreateCompatibleDC(nil),
              let bmp = CreateDIBSection(dc, &bi, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits = bits
        else { for p in parts { DestroyWindow(p.hwnd) }; return nil }
        self.parts = parts
        self.dc = dc
        bitmap = bmp
        pixels = bits.assumingMemoryBound(to: UInt32.self)
        SelectObject(dc, bmp)
        let kinds: [SceneKind] = [.reef, .aquarium, .forest]
        kind = SceneKind(rawValue: choice).flatMap { kinds.contains($0) ? $0 : nil } ?? kinds.randomElement()!
        renderer.layout(width: Int(w), height: Int(h))
    }

    func close() {
        for p in parts { DestroyWindow(p.hwnd) }
        DeleteDC(dc)
        DeleteObject(bitmap)
    }

    func frame(now: UInt64) {
        // a new scene now and then on a very long run, before its clock loses precision
        if scene == nil || scene!.time > 6 * 3600 {
            let s = ReefScene(cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect,
                              seed: UInt64.random(in: 1...UInt64.max >> 1), kind: kind, density: renderer.density, scattered: true)
            dress(s)
            scene = s
            last = now
        }
        guard let scene = scene else { return }
        scene.advance(Float(Double(now - last) / 1e9))
        last = now
        scene.render()
        renderer.draw(scene: scene, into: pixels)
        for p in parts {
            let screen = GetDC(p.hwnd)
            blit(p, to: screen)
            ReleaseDC(p.hwnd, screen)
        }
    }

    func blit(_ p: Part, to target: HDC?) {
        let w = p.rect.right - p.rect.left, h = p.rect.bottom - p.rect.top
        if w == p.srcW && h == height {
            BitBlt(target, 0, 0, w, h, dc, p.srcX, 0, DWORD(SRCCOPY))
        } else {
            // smoothed, or the characters break up
            SetStretchBltMode(target, Int32(HALFTONE))
            SetBrushOrgEx(target, 0, 0, nil)
            StretchBlt(target, 0, 0, w, h, dc, p.srcX, 0, p.srcW, height, DWORD(SRCCOPY))
        }
    }

    /// What `Settings` gives each scene when nothing was changed in its options.
    private func dress(_ s: ReefScene) {
        s.showHUD = false
        s.lowest = 0
        for c in s.crabs { c.outlinedLegs = false }
        switch kind {
        case .aquarium:
            s.showFish = false
            s.showCrab = true
        case .forest:
            s.showFish = false
            s.showCrab = false
            s.jellyCount = 3
            s.jellySpread = 0.25
            s.showJelly = true
        default:
            s.showFish = true
            s.showCrab = true
            s.showJelly = true
        }
    }
}

var screens: [Screen] = []

let screenClass = "AsciiReefScreen".wide
var wc = WNDCLASSEXW()
wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
wc.hInstance = instance
wc.lpfnWndProc = { hwnd, msg, wp, lp in
    switch msg {
    case UINT(WM_ERASEBKGND): return 1
    case UINT(WM_PAINT):
        var ps = PAINTSTRUCT()
        let dc = BeginPaint(hwnd, &ps)
        for s in screens { for p in s.parts where p.hwnd == hwnd { s.blit(p, to: dc) } }
        EndPaint(hwnd, &ps)
        return 0
    default: return DefWindowProcW(hwnd, msg, wp, lp)
    }
}
screenClass.withUnsafeBufferPointer { wc.lpszClassName = $0.baseAddress; _ = RegisterClassExW(&wc) }

// MARK: the hidden window that hears about the desktop

var rebuild = true
var running = true
let taskbarCreated = RegisterWindowMessageW("TaskbarCreated".wide)
var mc = WNDCLASSEXW()
mc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
mc.hInstance = instance
mc.lpfnWndProc = { hwnd, msg, wp, lp in
    switch msg {
    case UINT(WM_DISPLAYCHANGE), UINT(WM_DPICHANGED), taskbarCreated:
        rebuild = true
        return 0
    case UINT(WM_SETTINGCHANGE) where wp == WPARAM(SPI_SETWORKAREA):
        rebuild = true
        return 0
    case UINT(WM_CLOSE):
        running = false
        return 0
    case UINT(WM_ENDSESSION):
        running = false
        return 0
    default: return DefWindowProcW(hwnd, msg, wp, lp)
    }
}
mainClass.withUnsafeBufferPointer { mc.lpszClassName = $0.baseAddress; _ = RegisterClassExW(&mc) }
// a top-level window that is never shown, not a message-only one: those miss the broadcasts
let mainWindow = CreateWindowExW(DWORD(WS_EX_TOOLWINDOW), mainClass, "ASCII Reef".wide, DWORD(WS_OVERLAPPED),
                                 0, 0, 0, 0, nil, nil, instance, nil)

func build() {
    for s in screens { s.close() }
    screens = []
    guard let (parent, below) = desktop() else { return }
    var found: [RECT] = []
    withUnsafeMutablePointer(to: &found) { out in
        _ = EnumDisplayMonitors(nil, nil, { _, _, rect, out in
            if let m = rect?.pointee { UnsafeMutablePointer<[RECT]>(bitPattern: Int(out))!.pointee.append(m) }
            return true
        }, LPARAM(Int(bitPattern: out)))
    }
    screens = Screen(monitors: found, parent: parent, below: below).map { [$0] } ?? []
}

/// A window that covers every monitor: nothing of the desktop to see. Anything less, a game in full
/// screen on one monitor included, leaves some of it in sight, and the scene goes on.
func covered(_ s: Screen) -> Bool {
    guard let fg = GetForegroundWindow() else { return false }
    if ["Progman", "WorkerW", "Shell_TrayWnd"].contains(className(fg)) { return false }
    var r = RECT()
    GetWindowRect(fg, &r)
    return s.parts.allSatisfy { r.left <= $0.rect.left && r.top <= $0.rect.top && r.right >= $0.rect.right && r.bottom >= $0.rect.bottom }
}

/// Puts the wallpaper back where the scenes were.
func restoreWallpaper() {
    var path = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 1)
    SystemParametersInfoW(UINT(SPI_GETDESKWALLPAPER), UINT(path.count), &path, 0)
    SystemParametersInfoW(UINT(SPI_SETDESKWALLPAPER), 0, &path, UINT(SPIF_SENDCHANGE))
}

// MARK: the loop

timeBeginPeriod(1)
let period = UInt64(1e9) / UInt64(fps)
var next = DispatchTime.now().uptimeNanoseconds
var msg = MSG()
while running {
    while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
        if msg.message == UINT(WM_QUIT) { running = false }
        TranslateMessage(&msg)
        DispatchMessageW(&msg)
    }
    if !running { break }
    // Explorer restarted, and the windows went with it
    if rebuild || screens.contains(where: { $0.parts.contains { !IsWindow($0.hwnd) } }) {
        rebuild = false
        build()
    }
    let now = DispatchTime.now().uptimeNanoseconds
    if now >= next {
        for s in screens {
            if covered(s) { s.last = now } else { s.frame(now: now) }
        }
        next = max(next + period, now)
    }
    let wait = next > now ? (next - now) / 1_000_000 : 0
    MsgWaitForMultipleObjects(0, nil, false, DWORD(wait), DWORD(QS_ALLINPUT))
}
for s in screens { s.close() }
restoreWallpaper()
timeEndPeriod(1)
