import AppKit
import ApplicationServices
import Foundation

let arg = CommandLine.arguments.dropFirst().first ?? ""
let src = CGEventSource(stateID: .hidSystemState)
let rightOptionMask: UInt64 = 0x40, rightCommandMask: UInt64 = 0x10

func flags(_ key: CGKeyCode, _ bits: UInt64) {
    let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true)!
    e.type = .flagsChanged
    e.flags = CGEventFlags(rawValue: bits)
    e.post(tap: .cghidEventTap)
    usleep(60_000)
}
func tap(_ key: CGKeyCode) {
    for down in [true, false] {
        CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)!.post(tap: .cghidEventTap)
        usleep(40_000)
    }
}

switch arg {
case "trusted":
    print(AXIsProcessTrusted()); exit(AXIsProcessTrusted() ? 0 : 1)
case "right-option":
    flags(61, CGEventFlags.maskAlternate.rawValue | rightOptionMask)
    flags(61, 0)
case "option-down":
    flags(61, CGEventFlags.maskAlternate.rawValue | rightOptionMask)
case "option-up":
    flags(61, 0)
case "chord":
    flags(61, CGEventFlags.maskAlternate.rawValue | rightOptionMask)
    flags(54, CGEventFlags.maskAlternate.rawValue | rightOptionMask | CGEventFlags.maskCommand.rawValue | rightCommandMask)
    flags(54, CGEventFlags.maskAlternate.rawValue | rightOptionMask)
    flags(61, 0)
case "focused-text":
    let bundle = CommandLine.arguments.dropFirst(2).first
    guard let app = bundle.map({ NSRunningApplication.runningApplications(withBundleIdentifier: $0).first })
            ?? NSWorkspace.shared.frontmostApplication else {
        FileHandle.standardError.write("app not running\n".data(using: .utf8)!); exit(1)
    }
    let pid = app.processIdentifier
    var focused: CFTypeRef?, value: CFTypeRef?
    let e1 = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute as CFString, &focused)
    let e2 = e1 == .success ? AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXValueAttribute as CFString, &value) : e1
    guard e2 == .success, let text = value as? String else {
        FileHandle.standardError.write("no focused text field (AX \(e1.rawValue)/\(e2.rawValue))\n".data(using: .utf8)!); exit(1)
    }
    print(text)
case "frontmost":
    let app = NSWorkspace.shared.frontmostApplication!
    print(app.bundleIdentifier ?? "?", app.processIdentifier)
case "escape": tap(53)
case "return": tap(36)
default:
    FileHandle.standardError.write("usage: keys <trusted|right-option|option-down|option-up|chord|escape|return|focused-text [bundle-id]|frontmost>\n".data(using: .utf8)!); exit(64)
}
