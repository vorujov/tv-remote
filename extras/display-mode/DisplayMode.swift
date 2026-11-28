// Lists or sets the TV's display mode (the first external display, else the main one).
//   display-mode list
//   display-mode set <width> <height> <hz> [hidpi]
// <width>x<height> is the "looks like" size. Changes are saved, so they survive restarts.
// Build: swiftc -O DisplayMode.swift -o display-mode
// Example: many 2014-era Macs send 4K TVs 3840x2160 at 30 Hz; `display-mode set 1920 1080 60`
// gives smoother motion and less work for an old graphics chip.
import CoreGraphics
import Foundation

func mainExternalDisplay() -> CGDirectDisplayID {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var n: UInt32 = 0
    CGGetOnlineDisplayList(16, &ids, &n)
    let all = Array(ids.prefix(Int(n)))
    return all.first { CGDisplayIsBuiltin($0) == 0 } ?? CGMainDisplayID()
}

func modes(_ d: CGDirectDisplayID) -> [CGDisplayMode] {
    let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
    return (CGDisplayCopyAllDisplayModes(d, opts) as? [CGDisplayMode]) ?? []
}

func describe(_ m: CGDisplayMode) -> String {
    let hidpi = m.pixelWidth > m.width ? " hidpi" : ""
    return "\(m.width)x\(m.height) @ \(Int(m.refreshRate.rounded()))Hz (pixels \(m.pixelWidth)x\(m.pixelHeight))\(hidpi)"
}

let d = mainExternalDisplay()
let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: display-mode list | set W H HZ [hidpi]"); exit(2) }

switch args[1] {
case "list":
    if let cur = CGDisplayCopyDisplayMode(d) { print("current: \(describe(cur))  builtin=\(CGDisplayIsBuiltin(d))") }
    var seen = Set<String>()
    for m in modes(d) where m.isUsableForDesktopGUI() {
        let s = describe(m)
        if seen.insert(s).inserted { print(s) }
    }
case "set" where args.count >= 5:
    guard let w = Int(args[2]), let h = Int(args[3]), let hz = Int(args[4]) else { exit(2) }
    let wantHiDPI = args.count >= 6 && args[5] == "hidpi"
    let match = modes(d).filter {
        $0.width == w && $0.height == h && Int($0.refreshRate.rounded()) == hz
            && ($0.pixelWidth > $0.width) == wantHiDPI && $0.isUsableForDesktopGUI()
    }.max { $0.pixelWidth < $1.pixelWidth }
    guard let mode = match else { print("no such mode"); exit(1) }
    var cfg: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&cfg) == .success else { print("begin failed"); exit(1) }
    CGConfigureDisplayWithDisplayMode(cfg, d, mode, nil)
    let err = CGCompleteDisplayConfiguration(cfg, .permanently)
    guard err == .success else { print("set failed: \(err.rawValue)"); exit(1) }
    if let cur = CGDisplayCopyDisplayMode(d) { print("now: \(describe(cur))") }
default:
    print("usage: display-mode list | set W H HZ [hidpi]"); exit(2)
}
