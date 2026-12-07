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

final class Screen {
    let rect: RECT
    let hwnd: HWND
    let dc: HDC
    let bitmap: HBITMAP
    let pixels: UnsafeMutablePointer<UInt32>
    let renderer = CPURenderer(makeAtlas: gdiAtlas)
    let kind: SceneKind
    var scene: ReefScene?
    var last: UInt64 = 0

    init?(rect: RECT, parent: HWND, below: HWND?) {
        self.rect = rect
        let w = rect.right - rect.left, h = rect.bottom - rect.top
        var tl = POINT(x: rect.left, y: rect.top)
        ScreenToClient(parent, &tl)
        guard let hwnd = CreateWindowExW(DWORD(WS_EX_LAYERED | WS_EX_NOACTIVATE), screenClass, nil,
                                         DWORD(WS_CHILD | WS_VISIBLE), tl.x, tl.y, w, h, parent, nil, instance, nil)
        else { return nil }
        self.hwnd = hwnd
        SetLayeredWindowAttributes(hwnd, 0, 255, DWORD(LWA_ALPHA))
        if let below = below {
            SetWindowPos(hwnd, below, 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE))
        }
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
        else { DestroyWindow(hwnd); return nil }
        self.dc = dc
        bitmap = bmp
        pixels = bits.assumingMemoryBound(to: UInt32.self)
        SelectObject(dc, bmp)
        let kinds: [SceneKind] = [.reef, .aquarium, .forest]
        kind = SceneKind(rawValue: choice).flatMap { kinds.contains($0) ? $0 : nil } ?? kinds.randomElement()!
        renderer.layout(width: Int(w), height: Int(h))
    }

    func close() {
        DestroyWindow(hwnd)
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
        let w = rect.right - rect.left, h = rect.bottom - rect.top
        let screen = GetDC(hwnd)
        BitBlt(screen, 0, 0, w, h, dc, 0, 0, DWORD(SRCCOPY))
        ReleaseDC(hwnd, screen)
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
        if let s = screens.first(where: { $0.hwnd == hwnd }) {
            BitBlt(dc, 0, 0, s.rect.right - s.rect.left, s.rect.bottom - s.rect.top, s.dc, 0, 0, DWORD(SRCCOPY))
        }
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
    // one scene over every monitor: the rectangle round all of them
    var all = RECT(left: Int32.max, top: Int32.max, right: Int32.min, bottom: Int32.min)
    withUnsafeMutablePointer(to: &all) { out in
        _ = EnumDisplayMonitors(nil, nil, { _, _, rect, out in
            if let m = rect?.pointee, let all = UnsafeMutablePointer<RECT>(bitPattern: Int(out)) {
                all.pointee = RECT(left: min(all.pointee.left, m.left), top: min(all.pointee.top, m.top),
                                   right: max(all.pointee.right, m.right), bottom: max(all.pointee.bottom, m.bottom))
            }
            return true
        }, LPARAM(Int(bitPattern: out)))
    }
    guard all.right > all.left, all.bottom > all.top else { return }
    screens = Screen(rect: all, parent: parent, below: below).map { [$0] } ?? []
}

/// A game or a presentation in full screen, or a window that covers every monitor: nothing to see there.
func covered(_ s: Screen, busy: Bool) -> Bool {
    if busy { return true }
    guard let fg = GetForegroundWindow() else { return false }
    if ["Progman", "WorkerW", "Shell_TrayWnd"].contains(className(fg)) { return false }
    var r = RECT()
    GetWindowRect(fg, &r)
    return r.left <= s.rect.left && r.top <= s.rect.top && r.right >= s.rect.right && r.bottom >= s.rect.bottom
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
    if rebuild || screens.contains(where: { !IsWindow($0.hwnd) }) {
        rebuild = false
        build()
    }
    let now = DispatchTime.now().uptimeNanoseconds
    if now >= next {
        var state = QUERY_USER_NOTIFICATION_STATE(0)
        SHQueryUserNotificationState(&state)
        let busy = state == QUNS_BUSY || state == QUNS_RUNNING_D3D_FULL_SCREEN || state == QUNS_PRESENTATION_MODE
        for s in screens {
            if covered(s, busy: busy) { s.last = now } else { s.frame(now: now) }
        }
        next = max(next + period, now)
    }
    let wait = next > now ? (next - now) / 1_000_000 : 0
    MsgWaitForMultipleObjects(0, nil, false, DWORD(wait), DWORD(QS_ALLINPUT))
}
for s in screens { s.close() }
restoreWallpaper()
timeEndPeriod(1)
