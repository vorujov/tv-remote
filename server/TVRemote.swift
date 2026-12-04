// TVRemote — serves a phone remote-control page and turns its actions into
// mouse/keyboard input on this Mac. Apple frameworks only.
//
// Files (all in ~/tv-remote):
//   config.json  {"port": 8765, "browser": "/Applications/Firefox.app", "tv": {...}} — all optional
//   secret       random token; every URL must be /r/<secret>/...
//   sites.json   [{"name": "...", "url": "https://..."}] shown as tiles
//   remote.html  the page (read on each request, so it can change without a rebuild)

import Foundation
import Network
import CoreGraphics
import ApplicationServices
import IOKit.pwr_mgt
import ImageIO

let baseDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("tv-remote")
let secretURL = baseDir.appendingPathComponent("secret")
let sitesURL = baseDir.appendingPathComponent("sites.json")
let pageURL = baseDir.appendingPathComponent("remote.html")

// MARK: - Config

/// An Android TV this Mac is plugged into, controlled over ADB (optional).
struct TVConfig: Codable {
    let adb: String       // "192.168.1.50:5555"
    let input: String     // the TV's input id for the Mac's HDMI port, e.g. "com.mediatek.tvinput/.hdmi.HDMIInputService/HW4"
    let adbPath: String?  // defaults to ~/tv-remote/adb, then Homebrew's adb
    /// Optional, for instant volume: the TV's binder transaction number for
    /// IAudioService.adjustSuggestedStreamVolume (8 on many Android 10 TVs). Without it, volume
    /// goes through `input keyevent`, which works everywhere but takes about a second a step.
    let volumeTransaction: Int?
}

struct Config: Codable {
    var port: UInt16?
    var browser: String?  // app bundle path; the remote drives this browser
    var tv: TVConfig?
}

let config: Config = {
    guard let data = try? Data(contentsOf: baseDir.appendingPathComponent("config.json")) else { return Config() }
    do { return try JSONDecoder().decode(Config.self, from: data) } catch {
        print("config.json is invalid, using defaults: \(error)"); return Config()
    }
}()

let port: UInt16 = config.port ?? 8765

func log(_ msg: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    print("\(ts) \(msg)")
    fflush(stdout)
}

// MARK: - Secret

func loadOrCreateSecret() -> String {
    if let s = try? String(contentsOf: secretURL, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines), s.count >= 32 {
        return s
    }
    var bytes = [UInt8](repeating: 0, count: 16)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
        fatalError("could not generate secret")
    }
    let s = bytes.map { String(format: "%02x", $0) }.joined()
    try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: secretURL.path, contents: Data(s.utf8),
                                   attributes: [.posixPermissions: 0o600])
    return s
}

let secret = Array(loadOrCreateSecret().utf8)

func constantTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<a.count { diff |= a[i] ^ b[i] }
    return diff == 0
}

// MARK: - Sites

struct Site: Codable { var name: String; var url: String }

func loadSites() -> [Site] {
    guard let data = try? Data(contentsOf: sitesURL),
          let sites = try? JSONDecoder().decode([Site].self, from: data) else { return [] }
    return sites
}

func saveSites(_ sites: [Site]) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted]
    if let data = try? enc.encode(sites) { try? data.write(to: sitesURL, options: .atomic) }
}

/// Turns what the user typed ("example.com", "https://example.com/movies") into a
/// web address, or nil if it isn't a plain http(s) address with a real host name.
func normalizeSiteURL(_ input: String) -> String? {
    var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty, s.count < 2000 else { return nil }
    if !s.contains("://") { s = "https://" + s }
    guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          c.user == nil, c.password == nil,
          let host = c.host?.lowercased(), host.contains("."),
          host.range(of: "^[a-z0-9.-]+$", options: .regularExpression) != nil,
          !host.hasPrefix("."), !host.hasSuffix("."),
          c.port.map({ (1...65535).contains($0) }) ?? true,
          let url = c.url else { return nil }
    return url.absoluteString
}

/// The browser the remote drives: config.json's "browser", else Firefox if installed, else Safari.
let browserPath: String = {
    if let b = config.browser, FileManager.default.fileExists(atPath: b) { return b }
    let firefox = "/Applications/Firefox.app"
    return FileManager.default.fileExists(atPath: firefox) ? firefox : "/Applications/Safari.app"
}()
/// The browser's process name as it owns windows ("Firefox", "Google Chrome", "Safari").
let browserName = URL(fileURLWithPath: browserPath).deletingPathExtension().lastPathComponent

func openInBrowser(_ url: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-a", browserPath, url]
    try? p.run()
}

// MARK: - Input

let eventSource = CGEventSource(stateID: .hidSystemState)
var activityAssertion: IOPMAssertionID = 0

func wakeDisplay() {
    _ = IOPMAssertionDeclareUserActivity("TVRemote" as CFString, kIOPMUserActiveLocal, &activityAssertion)
}

func displaysUnion() -> CGRect {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &ids, &count)
    return ids.reduce(CGRect.null) { $0.union(CGDisplayBounds($1)) }
}

func cursorLocation() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

func moveMouse(dx: Double, dy: Double) {
    let bounds = displaysUnion()
    var p = cursorLocation()
    p.x = min(max(p.x + CGFloat(dx), bounds.minX), bounds.maxX - 1)
    p.y = min(max(p.y + CGFloat(dy), bounds.minY), bounds.maxY - 1)
    let e = CGEvent(mouseEventSource: eventSource, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)
    e?.flags = []
    e?.post(tap: .cghidEventTap)
}

func click(count: Int, right: Bool = false) {
    let p = cursorLocation()
    let (down, up, button): (CGEventType, CGEventType, CGMouseButton) =
        right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
    for type in [down, up] {
        let e = CGEvent(mouseEventSource: eventSource, mouseType: type,
                        mouseCursorPosition: p, mouseButton: button)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, min(count, 3))))
        e?.flags = []   // a plain click, never Cmd-click (which would open links in new tabs)
        e?.post(tap: .cghidEventTap)
    }
}

func scroll(dy: Double) {
    let v = Int32(max(-2000, min(2000, dy)))
    let e = CGEvent(scrollWheelEvent2Source: eventSource, units: .pixel, wheelCount: 1,
                    wheel1: v, wheel2: 0, wheel3: 0)
    e?.flags = []
    e?.post(tap: .cghidEventTap)
}

enum Key: CGKeyCode {
    case space = 49, escape = 53, left = 123, right = 124, enter = 36,
         f = 3, w = 13, r = 15, leftBracket = 33, rightBracket = 30, tab = 48, delete = 51, l = 37, t = 17
}

/// The modifier keys, with their own key codes: a shortcut presses them down and lets them up
/// like a person would. Setting only the flags on the letter key left macOS believing Cmd was
/// still held, so later clicks became Cmd-clicks.
let modifierKeys: [(flag: CGEventFlags, code: CGKeyCode)] =
    [(.maskCommand, 55), (.maskShift, 56), (.maskAlternate, 58), (.maskControl, 59)]

func postKey(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, modifier: Bool = false) {
    let e = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down)
    if modifier { e?.type = .flagsChanged }
    e?.flags = flags
    e?.post(tap: .cghidEventTap)
}

func press(_ key: Key, _ flags: CGEventFlags = []) {
    let mods = modifierKeys.filter { flags.contains($0.flag) }
    var held: CGEventFlags = []
    for m in mods { held.insert(m.flag); postKey(m.code, down: true, flags: held, modifier: true) }
    postKey(key.rawValue, down: true, flags: held)
    postKey(key.rawValue, down: false, flags: held)
    for m in mods.reversed() { held.remove(m.flag); postKey(m.code, down: false, flags: held, modifier: true) }
}

/// Lets go of every modifier key, in case something left one held down.
func releaseModifiers() {
    for m in modifierKeys { postKey(m.code, down: false, flags: [], modifier: true) }
}

func typeText(_ text: String) {
    let units = Array(text.utf16)
    var i = 0
    while i < units.count {
        let chunk = Array(units[i..<min(i + 16, units.count)])
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: down)
            e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            e?.flags = []
            e?.post(tap: .cghidEventTap)
        }
        i += 16
        usleep(8000)
    }
}

// MARK: - Now Playing (macOS's media session: what the browser reports it is playing)

/// MediaRemote is a private framework, loaded at run time: if it's missing or refuses us
/// (macOS 15.4+ limits it to Apple's own apps), these return nil and callers fall back.
let mediaRemote = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
let mrSendCommand: (@convention(c) (UInt32, CFDictionary?) -> Bool)? = {
    guard let h = mediaRemote, let s = dlsym(h, "MRMediaRemoteSendCommand") else { return nil }
    return unsafeBitCast(s, to: (@convention(c) (UInt32, CFDictionary?) -> Bool).self)
}()
let mrIsPlaying: (@convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void)? = {
    guard let h = mediaRemote, let s = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") else { return nil }
    return unsafeBitCast(s, to: (@convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void).self)
}()
let mediaQueue = DispatchQueue(label: "tvremote.media")

var mediaSilentUntil = Date.distantPast   // after an unanswered question, stop asking for a while

/// Whether something is playing right now, or nil if macOS won't say.
func mediaIsPlaying() -> Bool? {
    guard let ask = mrIsPlaying, Date() >= mediaSilentUntil else { return nil }
    let done = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var answer: Bool?
    ask(mediaQueue) { playing in lock.lock(); answer = playing; lock.unlock(); done.signal() }
    guard done.wait(timeout: .now() + 0.4) == .success else {
        mediaSilentUntil = Date().addingTimeInterval(60)
        return nil
    }
    lock.lock(); defer { lock.unlock() }
    return answer
}

/// Pauses whatever is playing (never starts anything). Returns false if it can't tell.
func pauseMedia() -> Bool {
    switch mediaIsPlaying() {
    case false?: return true                                   // nothing to pause
    case true?: if let send = mrSendCommand, send(1, nil) { return true }   // 1 = pause
    case nil: break
    }
    // Fallback: a full-screen video is almost certainly playing, and Space pauses it.
    if frontWindowIsFullScreen() { ensureBrowserFront(); press(.space); return true }
    return false
}

/// True when the frontmost normal window covers a whole display (browser/video full screen).
func frontWindowIsFullScreen() -> Bool {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                kCGNullWindowID) as? [[String: Any]] else { return false }
    guard let front = list.first(where: { ($0[kCGWindowLayer as String] as? Int) == 0 }),
          let b = front[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: b) else { return false }
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &ids, &count)
    return ids.contains { id in
        let d = CGDisplayBounds(id)
        return abs(d.minX - rect.minX) < 2 && abs(d.minY - rect.minY) < 2
            && abs(d.width - rect.width) < 2 && abs(d.height - rect.height) < 2
    }
}

// MARK: - Screen picture + absolute pointing

func activeDisplays() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &ids, &count)
    return Array(ids.prefix(Int(count)))
}

/// The display the pointer is on — that's the one the user is looking at.
func displayUnderCursor() -> CGDirectDisplayID {
    let p = cursorLocation()
    return activeDisplays().first { CGDisplayBounds($0).contains(p) } ?? CGMainDisplayID()
}

/// Moves the pointer to a spot given as fractions (0…1) of a display.
func moveTo(display: CGDirectDisplayID, fx: Double, fy: Double) {
    let d = activeDisplays().contains(display) ? display : displayUnderCursor()
    let b = CGDisplayBounds(d)
    let p = CGPoint(x: b.minX + CGFloat(min(max(fx, 0), 0.999)) * b.width,
                    y: b.minY + CGFloat(min(max(fy, 0), 0.999)) * b.height)
    CGEvent(mouseEventSource: eventSource, mouseType: .mouseMoved,
            mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}

func screenCaptureAllowed() -> Bool { CGPreflightScreenCaptureAccess() }

struct ScreenShot { let jpeg: Data; let display: CGDirectDisplayID; let cursor: CGPoint? }

/// CGDisplayCreateImage, looked up at run time: the macOS 15 SDK no longer lets code call it
/// directly, so this keeps the file compiling there. Untested on macOS 15+.
let displayCreateImage: (@convention(c) (CGDirectDisplayID) -> Unmanaged<CGImage>?)? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGDisplayCreateImage") else { return nil }
    return unsafeBitCast(sym, to: (@convention(c) (CGDirectDisplayID) -> Unmanaged<CGImage>?).self)
}()

/// A small JPEG of the display under the pointer, plus where the pointer is on it (0…1).
func captureScreen(maxWidth: Int) -> ScreenShot? {
    let d = displayUnderCursor()
    guard let img = displayCreateImage?(d)?.takeRetainedValue() else { return nil }
    let b = CGDisplayBounds(d)
    let w = max(200, min(maxWidth, 1600, img.width))
    let h = Int((Double(w) * Double(img.height) / Double(img.width)).rounded())
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                  | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
    ctx.interpolationQuality = .medium
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let small = ctx.makeImage() else { return nil }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, small, [kCGImageDestinationLossyCompressionQuality: 0.55] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    let p = cursorLocation()
    let cursor = b.contains(p) ? CGPoint(x: (p.x - b.minX) / b.width, y: (p.y - b.minY) / b.height) : nil
    return ScreenShot(jpeg: out as Data, display: d, cursor: cursor)
}

/// Home-screen icon for the iPhone, drawn once.
let appIconPNG: Data = {
    let size = 180
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return Data() }
    ctx.setFillColor(CGColor(srgbRed: 0.043, green: 0.043, blue: 0.059, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    // TV body
    ctx.setStrokeColor(CGColor(srgbRed: 0.357, green: 0.549, blue: 1, alpha: 1))
    ctx.setLineWidth(9)
    let body = CGRect(x: 32, y: 52, width: 116, height: 80)
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: 14, cornerHeight: 14, transform: nil))
    ctx.strokePath()
    // stand
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: 70, y: 36)); ctx.addLine(to: CGPoint(x: 110, y: 36))
    ctx.strokePath()
    // play triangle
    ctx.setFillColor(CGColor(srgbRed: 0.949, green: 0.949, blue: 0.961, alpha: 1))
    ctx.move(to: CGPoint(x: 80, y: 74)); ctx.addLine(to: CGPoint(x: 80, y: 110))
    ctx.addLine(to: CGPoint(x: 108, y: 92)); ctx.closePath(); ctx.fillPath()
    guard let img = ctx.makeImage() else { return Data() }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return Data() }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}()

// MARK: - Context (what the TV is showing right now)

struct FrontApp { let name: String; let pid: pid_t }

/// Owner of the frontmost normal window.
func frontApp() -> FrontApp? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                kCGNullWindowID) as? [[String: Any]],
          let w = list.first(where: { ($0[kCGWindowLayer as String] as? Int) == 0 }),
          let pid = w[kCGWindowOwnerPID as String] as? Int else { return nil }
    return FrontApp(name: w[kCGWindowOwnerName as String] as? String ?? "", pid: pid_t(pid))
}

/// Browser keys (Space, F, Cmd+W …) must land in the browser, never in some other app.
func ensureBrowserFront() {
    guard FileManager.default.fileExists(atPath: browserPath), frontApp()?.name != browserName else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-a", browserPath]
    try? p.run()
    p.waitUntilExit()
    usleep(250_000)
}

// Only touched on captureQueue.
var accessibilityEnabledPids = Set<pid_t>()
let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

/// True when the keyboard focus on the Mac is in a text box (web search field, address bar, …).
func textFieldFocused() -> Bool {
    guard AXIsProcessTrusted(), let app = frontApp() else { return false }
    let appEl = AXUIElementCreateApplication(app.pid)
    AXUIElementSetMessagingTimeout(appEl, 0.25)
    if !accessibilityEnabledPids.contains(app.pid) {
        // Browsers only build the web-page accessibility tree once a client asks for it.
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        accessibilityEnabledPids.insert(app.pid)
    }
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else { return false }
    let el = f as! AXUIElement
    var role: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role)
    return textRoles.contains(role as? String ?? "")
}

// MARK: - Browser window via accessibility (tabs, address)

func axAttr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
}
func axString(_ el: AXUIElement, _ name: String) -> String? { axAttr(el, name) as? String }
func axChildren(_ el: AXUIElement) -> [AXUIElement] {
    guard let v = axAttr(el, kAXChildrenAttribute), CFGetTypeID(v) == CFArrayGetTypeID() else { return [] }
    return (v as! [AnyObject]).compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
}

/// Breadth-first search of the browser's own UI, never descending into web pages.
func axFind(_ root: AXUIElement, limit: Int = 600, _ match: (AXUIElement, String) -> Bool) -> AXUIElement? {
    var queue = [root], seen = 0
    while !queue.isEmpty, seen < limit {
        let el = queue.removeFirst(); seen += 1
        let role = axString(el, kAXRoleAttribute) ?? ""
        if match(el, role) { return el }
        if role != "AXWebArea" { queue.append(contentsOf: axChildren(el)) }
    }
    return nil
}

/// The browser's main window, or nil if the browser isn't running.
func browserWindow() -> AXUIElement? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                kCGNullWindowID) as? [[String: Any]],
          let w = list.first(where: { ($0[kCGWindowLayer as String] as? Int) == 0
                                      && ($0[kCGWindowOwnerName as String] as? String) == browserName }),
          let pid = w[kCGWindowOwnerPID as String] as? Int else { return nil }
    let app = AXUIElementCreateApplication(pid_t(pid))
    AXUIElementSetMessagingTimeout(app, 0.4)
    if !accessibilityEnabledPids.contains(pid_t(pid)) {
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        accessibilityEnabledPids.insert(pid_t(pid))
    }
    if let v = axAttr(app, kAXMainWindowAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() { return (v as! AXUIElement) }
    if let v = axAttr(app, kAXFocusedWindowAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() { return (v as! AXUIElement) }
    return nil
}

func browserTabs(_ win: AXUIElement) -> [AXUIElement] {
    guard let group = axFind(win, { _, role in role == "AXTabGroup" }) else { return [] }
    return axChildren(group).filter { axString($0, kAXSubroleAttribute) == "AXTabButton" }
}

func browserAddressBar(_ win: AXUIElement) -> AXUIElement? {
    axFind(win) { el, role in
        role == "AXComboBox" && (axString(el, kAXDescriptionAttribute) ?? "").lowercased().contains("address")
    }
}

/// What the browser is showing: its tabs, the active page's title and address.
func browserInfo() -> [String: Any] {
    guard let win = browserWindow() else { return ["running": false, "tabs": []] }
    var tabs: [[String: Any]] = []
    var title = ""
    for t in browserTabs(win).prefix(60) {
        let name = axString(t, kAXTitleAttribute) ?? ""
        let selected = (axAttr(t, kAXValueAttribute) as? NSNumber)?.intValue == 1
        if selected { title = name }
        tabs.append(["title": name, "selected": selected])
    }
    let url = browserAddressBar(win).flatMap { axString($0, kAXValueAttribute) } ?? ""
    return ["running": true, "tabs": tabs, "title": title, "url": url]
}

/// Puts a search or address in the browser's address bar and opens it. Runs on captureQueue.
func browserGo(_ text: String) -> Bool {
    ensureBrowserFront()
    press(.l, .maskCommand)            // focus the address bar (selects what's there)
    usleep(150_000)
    var done = false
    if let win = browserWindow(), let bar = browserAddressBar(win) {
        AXUIElementSetAttributeValue(bar, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, text as CFString) == .success {
            usleep(80_000)
            done = (axString(bar, kAXValueAttribute) ?? "") == text
        }
    }
    if !done { typeText(text); usleep(80_000) }   // fallback: type it
    press(.enter)
    return true
}

/// Switch to or close the i-th browser tab. Runs on captureQueue.
func browserTabAction(_ action: String, index: Int) -> Bool {
    guard let win = browserWindow() else { return false }
    let tabs = browserTabs(win)
    guard tabs.indices.contains(index) else { return false }
    let tab = tabs[index]
    if action == "selecttab" {
        return AXUIElementPerformAction(tab, kAXPressAction as CFString) == .success
    }
    guard let close = axChildren(tab).first(where: { axString($0, kAXRoleAttribute) == "AXButton" }) else { return false }
    return AXUIElementPerformAction(close, kAXPressAction as CFString) == .success
}

/// "typing" when a text box has focus, "player" when a window is full screen, else "browse".
func currentContext() -> [String: Any] {
    let text = textFieldFocused()
    let full = frontWindowIsFullScreen()
    return ["mode": text ? "typing" : (full ? "player" : "browse"), "text": text, "full": full]
}

// MARK: - TV (Android TV over ADB)

/// The adb binary to use, if one is installed.
let adbURL: URL? = {
    let candidates = [config.tv?.adbPath, baseDir.appendingPathComponent("adb").path,
                      "/opt/homebrew/bin/adb", "/usr/local/bin/adb"].compactMap { $0 }
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
}()

/// The TV settings from config.json, when they are complete and safe to pass to adb.
let tvConfig: TVConfig? = {
    guard let c = config.tv, adbURL != nil,
          c.adb.range(of: "^[A-Za-z0-9.-]+:[0-9]{1,5}$", options: .regularExpression) != nil,
          c.input.range(of: "^[A-Za-z0-9._/]+$", options: .regularExpression) != nil
    else { return nil }
    return c
}()

/// Runs adb, giving up after `timeout` seconds.
func runADB(_ args: [String], timeout: TimeInterval = 8) -> (ok: Bool, out: String) {
    guard let adb = adbURL else { return (false, "adb not found") }
    let p = Process()
    p.executableURL = adb
    p.arguments = args
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("tvremote-adb-\(UUID().uuidString)")
    FileManager.default.createFile(atPath: out.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: out) }
    // A file, not a pipe: the adb server it may start keeps a pipe open forever.
    guard let fh = try? FileHandle(forWritingTo: out) else { return (false, "no temp file") }
    p.standardOutput = fh; p.standardError = fh; p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (false, "\(error)") }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { usleep(50_000) }
    if p.isRunning { p.terminate(); return (false, "timed out") }
    try? fh.close()
    let text = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
    return (p.terminationStatus == 0, text.trimmingCharacters(in: .whitespacesAndNewlines))
}

let tvQueue = DispatchQueue(label: "tvremote.tv")

/// Runs a shell command on the TV. Tries the existing link first (fast, for volume taps),
/// then reconnects once. Returns an error to show on the phone, or nil.
func tvShell(_ args: [String]) -> String? {
    guard let c = tvConfig else { return "The TV isn't set up" }
    let quick = runADB(["-s", c.adb, "shell"] + args, timeout: 4)
    if quick.ok { return nil }
    if let err = tvConnect() { return err }
    let r = runADB(["-s", c.adb, "shell"] + args, timeout: 5)
    if !r.ok { log("tv shell \(args.joined(separator: " ")): \(r.out)"); return "The TV isn't answering" }
    return nil
}

/// Android key codes the remote sends to the TV.
enum TVKey: Int { case volumeUp = 24, volumeDown = 25, mute = 164, sleep = 223, wakeUp = 224 }

/// Raises (1), lowers (-1) or toggles mute (101) on the TV, showing its volume bar.
func tvVolume(_ direction: Int) -> String? {
    if let code = tvConfig?.volumeTransaction, (1...200).contains(code) {
        // A direct call to the audio service: ~0.1 s, where `input keyevent` starts a whole Java
        // process each time. Args: direction, USE_DEFAULT_STREAM_TYPE, FLAG_SHOW_UI, caller.
        return tvShell(["service", "call", "audio", String(code), "i32", String(direction),
                        "i32", "-2147483648", "i32", "1", "s16", "com.android.shell", "s16", "tvremote"])
    }
    let key: TVKey = direction == 1 ? .volumeUp : direction == -1 ? .volumeDown : .mute
    return tvShell(["input", "keyevent", String(key.rawValue)])
}

/// TV power button: on → pause what's playing, then turn the TV off.
/// Asleep but still reachable → wake it on the Mac's input. Unreachable → it's off: most TVs
/// drop off the network when off, so it can't be woken from here.
func tvPower() -> (on: Bool?, error: String?) {
    guard let c = tvConfig else { return (nil, "The TV isn't set up") }
    if let err = tvConnect() {
        return (nil, err.hasPrefix("Can't reach")
            ? "The TV is off. Turn it on with its own remote; it can't be woken over the network." : err)
    }
    let power = runADB(["-s", c.adb, "shell", "dumpsys", "power"], timeout: 5)
    guard power.ok else { return (nil, "The TV isn't answering") }
    switch power.out.contains("mWakefulness=Awake") {
    case true:
        let paused = pauseMedia()
        log("tv off: paused=\(paused)")
        if let err = tvShell(["input", "keyevent", String(TVKey.sleep.rawValue)]) { return (true, err) }
        return (false, nil)
    case false:
        if let err = tvShell(["input", "keyevent", String(TVKey.wakeUp.rawValue)]) { return (false, err) }
        usleep(800_000)
        return (true, tvSwitchToMac())
    }
}

/// Connects to the TV's ADB if it isn't already. Returns an error to show on the phone, or nil.
func tvConnect() -> String? {
    guard let c = tvConfig else { return "The TV isn't set up" }
    var conn = runADB(["connect", c.adb], timeout: 6)
    var state = runADB(["-s", c.adb, "get-state"], timeout: 4)
    // After the TV has been off the old link can be stale ("offline"): reconnect once.
    if state.out != "device" && !state.out.contains("unauthorized") && !conn.out.contains("authenticate") {
        _ = runADB(["disconnect", c.adb], timeout: 3)
        conn = runADB(["connect", c.adb], timeout: 6)
        state = runADB(["-s", c.adb, "get-state"], timeout: 4)
    }
    if conn.out.contains("authenticate") { return "Allow debugging on the TV first" }
    if !conn.out.contains("connected to") { log("tv connect: \(conn.out)"); return "Can't reach the TV. Is it on?" }
    if state.out != "device" {
        log("tv state: \(state.out)")
        return state.out.contains("unauthorized") ? "Allow debugging on the TV first" : "The TV isn't answering"
    }
    return nil
}

/// Switches the TV to the Mac's HDMI input. Returns an error to show on the phone, or nil.
func tvSwitchToMac() -> String? {
    guard let c = tvConfig else { return "The TV isn't set up" }
    if let err = tvConnect() { return err }
    let uri = "content://android.media.tv/passthrough/" + c.input.replacingOccurrences(of: "/", with: "%2F")
    let r = runADB(["-s", c.adb, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", uri], timeout: 6)
    if !r.ok || r.out.contains("Error") { log("tv switch: \(r.out)"); return "The TV didn't switch" }
    return nil
}

// MARK: - Actions

let browserActions: Set<String> = ["playpause", "fullscreen", "seekback", "seekfwd", "back", "forward",
                                   "closetab", "reopentab", "nexttab", "reload", "esc", "go", "newtab"]

func handleAction(_ body: [String: Any]) -> (Int, [String: Any]) {
    guard let a = body["a"] as? String else { return (400, ["error": "missing action"]) }
    wakeDisplay()
    func num(_ k: String) -> Double { (body[k] as? NSNumber)?.doubleValue ?? 0 }
    if browserActions.contains(a) { ensureBrowserFront() }

    switch a {
    case "move": moveMouse(dx: num("dx"), dy: num("dy")); return (200, [:])
    case "scroll": scroll(dy: num("dy")); return (200, [:])
    case "click": click(count: Int(num("n")))
    case "aim":   // pointer follows a finger held on the screen picture
        moveTo(display: CGDirectDisplayID(num("d")), fx: num("x"), fy: num("y"))
        return (200, [:])
    case "tap":   // click at a spot on the screen picture
        moveTo(display: CGDirectDisplayID(num("d")), fx: num("x"), fy: num("y"))
        usleep(15000)
        click(count: Int(num("n")))
    case "rclick": click(count: 1, right: true)
    case "playpause": press(.space)
    case "fullscreen": press(.f)
    case "seekback": press(.left)
    case "seekfwd": press(.right)
    case "back":
        if frontWindowIsFullScreen() { press(.escape) } else { press(.leftBracket, .maskCommand) }
    case "forward": press(.rightBracket, .maskCommand)
    case "google": openInBrowser("https://www.google.com/")   // browsers open it in a new tab
    case "esc": press(.escape)
    case "newtab": press(.t, .maskCommand)
    case "closetab": press(.w, .maskCommand)
    case "reopentab": press(.t, [.maskCommand, .maskShift])   // the browser's "reopen closed tab"
    case "nexttab": press(.tab, .maskControl)
    case "reload": press(.r, .maskCommand)
    case "enter": press(.enter)
    case "backspace": press(.delete)
    case "type":
        let t = String((body["text"] as? String ?? "").prefix(500))
        typeText(t)
        log("action type (\(t.count) chars)")
        return (200, [:])
    case "open":
        let sites = loadSites()
        let i = Int(num("i"))
        guard sites.indices.contains(i) else { return (400, ["error": "no such site"]) }
        openInBrowser(sites[i].url)
        log("action open \(sites[i].name)")
        return (200, [:])
    case "addsite":
        let name = String((body["name"] as? String ?? "").trimmingCharacters(in: .whitespaces).prefix(40))
        guard !name.isEmpty, let url = normalizeSiteURL(body["url"] as? String ?? "") else {
            return (400, ["error": "invalid site"])
        }
        var sites = loadSites(); sites.append(Site(name: name, url: url)); saveSites(sites)
        log("action addsite \(name)")
        return (200, [:])
    case "removesite":
        var sites = loadSites()
        let i = Int(num("i"))
        guard sites.indices.contains(i) else { return (400, ["error": "no such site"]) }
        let removed = sites.remove(at: i); saveSites(sites)
        log("action removesite \(removed.name)")
        return (200, [:])
    default: return (400, ["error": "unknown action"])
    }
    log("action \(a)")
    return (200, [:])
}

// MARK: - HTTP

func isPrivate(_ endpoint: NWEndpoint) -> Bool {
    guard case let .hostPort(host, _) = endpoint else { return false }
    func v4(_ b: [UInt8]) -> Bool {
        b[0] == 10 || b[0] == 127 || (b[0] == 172 && (16...31).contains(b[1]))
            || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254)
    }
    switch host {
    case .ipv4(let a): return v4(Array(a.rawValue))
    case .ipv6(let a):
        let b = Array(a.rawValue)
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff { return v4(Array(b[12..<16])) }
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }       // ::1
        if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return true }                  // fe80::/10
        if (b[0] & 0xfe) == 0xfc { return true }                                   // fc00::/7
        return false
    default: return false
    }
}

struct Request { let method: String; let path: String; let body: Data }

func response(_ status: Int, _ contentType: String, _ body: Data) -> Data {
    let reason = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found",
                  405: "Method Not Allowed", 413: "Payload Too Large", 502: "Bad Gateway"][status] ?? "OK"
    var head = "HTTP/1.1 \(status) \(reason)\r\n"
    head += "Content-Type: \(contentType)\r\nContent-Length: \(body.count)\r\n"
    head += "Cache-Control: no-store\r\nConnection: keep-alive\r\n\r\n"
    return Data(head.utf8) + body
}

func json(_ status: Int, _ obj: Any) -> Data {
    response(status, "application/json", (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8))
}

let captureQueue = DispatchQueue(label: "tvremote.capture", qos: .userInitiated)

/// Answers a request. Screen pictures and context checks run off the main queue so input stays snappy.
func route(_ req: Request, reply: @escaping (Data) -> Void) {
    let path = req.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"

    // What the browser is showing (tabs, title, address) — accessibility calls, so off the main queue.
    if req.method == "GET", path.hasSuffix("/tv"), authorized(path) {
        captureQueue.async {
            var info = browserInfo()
            info.merge(currentContext()) { a, _ in a }
            if let playing = mediaIsPlaying() { info["playing"] = playing }
            DispatchQueue.main.async { reply(json(200, info)) }
        }
        return
    }
    if req.method == "POST", path.hasSuffix("/api"), authorized(path),
       let body = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
       let a = body["a"] as? String, a == "go" {
        let text = String((body["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        guard !text.isEmpty else { reply(json(400, ["error": "empty"])); return }
        wakeDisplay()
        captureQueue.async {
            _ = browserGo(text)
            DispatchQueue.main.async { log("action go (\(text.count) chars)"); reply(json(200, [:])) }
        }
        return
    }
    if req.method == "POST", path.hasSuffix("/api"), authorized(path),
       let body = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
       let a = body["a"] as? String, a == "selecttab" || a == "closetabat" {
        let i = (body["i"] as? NSNumber)?.intValue ?? -1
        wakeDisplay()
        captureQueue.async {
            let ok = browserTabAction(a == "selecttab" ? "selecttab" : "close", index: i)
            usleep(150_000)
            let info = browserInfo()
            DispatchQueue.main.async {
                log("action \(a) \(i) ok=\(ok)")
                reply(json(ok ? 200 : 400, info))
            }
        }
        return
    }

    // The TV itself (input, power, volume) — adb can take seconds, so it gets its own queue.
    if req.method == "POST", path.hasSuffix("/api"), authorized(path),
       let body = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
       let a = body["a"] as? String, ["tvinput", "tvpower", "tvvolup", "tvvoldown", "tvmute"].contains(a) {
        if a != "tvpower" { wakeDisplay() }
        tvQueue.async {
            var out: [String: Any] = [:]
            var err: String?
            switch a {
            case "tvinput": err = tvSwitchToMac()
            case "tvpower":
                let r = tvPower()
                err = r.error
                if let on = r.on { out["on"] = on }
            case "tvvolup": err = tvVolume(1)
            case "tvvoldown": err = tvVolume(-1)
            default: err = tvVolume(101)
            }
            if let err = err { out["error"] = err }
            DispatchQueue.main.async {
                log("action \(a) ok=\(err == nil)")
                reply(json(err == nil ? 200 : 502, out))
            }
        }
        return
    }

    // A click that wants to know what it landed on (so the phone can open its keyboard at once).
    if req.method == "POST", path.hasSuffix("/api"), authorized(path),
       let body = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
       body["ctx"] as? Bool == true {
        let (status, out) = handleAction(body)
        captureQueue.asyncAfter(deadline: .now() + 0.18) {
            let ctx = currentContext()
            DispatchQueue.main.async { reply(json(status, out.merging(ctx) { a, _ in a })) }
        }
        return
    }

    guard req.method == "GET", path.hasSuffix("/screen.jpg"), authorized(path) else {
        reply(route(req)); return
    }
    var width = 640
    if let q = req.path.split(separator: "?", maxSplits: 1).last,
       let w = URLComponents(string: "?" + q)?.queryItems?.first(where: { $0.name == "w" })?.value,
       let n = Int(w) { width = n }
    captureQueue.async {
        let shot = screenCaptureAllowed() ? captureScreen(maxWidth: width) : nil
        let ctx = currentContext()
        let playing = mediaIsPlaying()
        DispatchQueue.main.async {
            guard let shot = shot else {
                reply(json(403, ["error": "screen recording not allowed"])); return
            }
            var head = "HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: \(shot.jpeg.count)\r\n"
            head += "Cache-Control: no-store\r\nConnection: keep-alive\r\nX-Display: \(shot.display)\r\n"
            head += "X-Mode: \(ctx["mode"] ?? "browse")\r\n"
            if let p = playing { head += "X-Playing: \(p ? "1" : "0")\r\n" }
            if let c = shot.cursor { head += String(format: "X-Cursor: %.4f,%.4f\r\n", c.x, c.y) }
            reply(Data((head + "\r\n").utf8) + shot.jpeg)
        }
    }
}

func authorized(_ path: String) -> Bool {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    return parts.count >= 3 && parts[1] == "r" && constantTimeEquals(Array(parts[2].utf8), secret)
}

func route(_ req: Request) -> Data {
    let path = req.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
    let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    // Expect ["", "r", secret, rest...]
    guard parts.count >= 3, parts[1] == "r", constantTimeEquals(Array(parts[2].utf8), secret) else {
        return response(403, "text/plain", Data("Forbidden\n".utf8))
    }
    let rest = parts.count > 3 ? parts[3...].joined(separator: "/") : nil

    switch (req.method, rest) {
    case ("GET", nil):
        // Redirect /r/<secret> to /r/<secret>/ so relative URLs resolve.
        var head = "HTTP/1.1 301 Moved Permanently\r\nLocation: \(path)/\r\n"
        head += "Content-Length: 0\r\nConnection: keep-alive\r\n\r\n"
        return Data(head.utf8)
    case ("GET", ""):
        let page = (try? Data(contentsOf: pageURL)) ?? Data("remote.html missing".utf8)
        return response(200, "text/html; charset=utf-8", page)
    case ("GET", "state"):
        let sites = loadSites().map { ["name": $0.name, "url": $0.url] }
        return json(200, ["sites": sites, "accessibility": AXIsProcessTrusted(),
                          "screen": screenCaptureAllowed(), "tv": tvConfig != nil, "browser": browserName])
    case ("GET", "icon.png"):
        let custom = try? Data(contentsOf: baseDir.appendingPathComponent("icon.png"))
        return response(200, "image/png", custom ?? appIconPNG)
    case ("POST", "api"):
        guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
            return json(400, ["error": "bad json"])
        }
        let (status, out) = handleAction(obj)
        return json(status, out)
    default:
        return response(404, "text/plain", Data("Not found\n".utf8))
    }
}

final class Client {
    let conn: NWConnection
    var buffer = Data()
    init(_ conn: NWConnection) { self.conn = conn }

    func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, done, error in
            if let data = data { buffer.append(data) }
            while let req = parseOne() {
                route(req) { [conn] data in conn.send(content: data, completion: .contentProcessed { _ in }) }
            }
            if buffer.count > 64 * 1024 {
                conn.send(content: response(413, "text/plain", Data()), completion: .contentProcessed { [self] _ in conn.cancel() })
                return
            }
            if done || error != nil { conn.cancel(); return }
            receive()
        }
    }

    /// Pops one complete request off the buffer, or nil if it is not all here yet.
    func parseOne() -> Request? {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerText = String(decoding: buffer[buffer.startIndex..<headerEnd.lowerBound], as: UTF8.self)
        var lines = headerText.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { buffer.removeAll(); return nil }
        var length = 0
        for line in lines {
            let kv = line.split(separator: ":", maxSplits: 1)
            if kv.count == 2, kv[0].lowercased() == "content-length" {
                length = Int(kv[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        guard length <= 16 * 1024 else { buffer.removeAll(); return nil }
        let bodyStart = headerEnd.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { return nil }
        let bodyEnd = buffer.index(bodyStart, offsetBy: length)
        let body = Data(buffer[bodyStart..<bodyEnd])
        buffer = Data(buffer[bodyEnd...])
        return Request(method: String(requestLine[0]), path: String(requestLine[1]), body: body)
    }
}

// MARK: - Main

var clients: [ObjectIdentifier: Client] = [:]

let trusted = AXIsProcessTrustedWithOptions(
    [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
releaseModifiers()   // in case an older version left a modifier key held
log("starting on port \(port); browser: \(browserName); TV control: \(tvConfig != nil); "
    + "accessibility granted: \(trusted); screen picture allowed: \(CGPreflightScreenCaptureAccess())")

let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
listener.newConnectionHandler = { conn in
    guard isPrivate(conn.endpoint) else {
        log("refused non-private client \(conn.endpoint)")
        conn.cancel()
        return
    }
    let client = Client(conn)
    let id = ObjectIdentifier(client)
    clients[id] = client
    conn.stateUpdateHandler = { state in
        switch state {
        case .failed, .cancelled: clients[id] = nil
        default: break
        }
    }
    conn.start(queue: .main)
    client.receive()
}
listener.stateUpdateHandler = { state in
    if case let .failed(err) = state { log("listener failed: \(err)"); exit(1) }
}
listener.start(queue: .main)
RunLoop.main.run()
