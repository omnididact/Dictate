import AppKit
import Carbon
import CoreGraphics
import Foundation

@MainActor
final class ReviewKeyHandler {
    enum Action: Equatable {
        case confirm
        case toggleOriginal
        case copy
        case retry
    }

    var onAction: ((Action) -> Void)?
    private nonisolated(unsafe) var tap: CFMachPort?
    private nonisolated(unsafe) var source: CFRunLoopSource?
    private var isDraft = false
    private var hasRevision = false
    /// The app that was frontmost when the review opened; keys typed in any other app pass through.
    private var ownerPID: pid_t?

    deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
    }

    func start(isDraft: Bool, hasRevision: Bool) {
        self.isDraft = isDraft
        self.hasRevision = hasRevision
        guard tap == nil else { return }
        ownerPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
            callback: { _, type, event, pointer in
                guard let pointer else { return Unmanaged.passUnretained(event) }
                let handler = Unmanaged<ReviewKeyHandler>.fromOpaque(pointer).takeUnretainedValue()
                nonisolated(unsafe) let mainRunLoopEvent = event
                let swallow = MainActor.assumeIsolated { handler.handle(type, event: mainRunLoopEvent) }
                return swallow ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        ownerPID = nil
    }

    private func handle(_ type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return false }
        guard Self.appliesToFrontmost(
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            ownerPID: ownerPID,
            selfPID: ProcessInfo.processInfo.processIdentifier
        ) else { return false }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard let action = Self.action(keyCode: keyCode, flags: event.flags, isDraft: isDraft, hasRevision: hasRevision) else {
            return false
        }
        onAction?(action)
        return true
    }

    /// Review keys only act in the app the review belongs to, or in Dictate itself.
    static func appliesToFrontmost(frontmostPID: pid_t?, ownerPID: pid_t?, selfPID: pid_t) -> Bool {
        guard let frontmostPID else { return true }
        return frontmostPID == selfPID || frontmostPID == ownerPID
    }

    static func action(keyCode: Int64, flags: CGEventFlags, isDraft: Bool, hasRevision: Bool) -> Action? {
        let mods = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        if mods.isEmpty {
            if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
                return .confirm
            }
            if keyCode == kVK_Tab && hasRevision {
                return .toggleOriginal
            }
            return nil
        }
        if mods == .maskCommand {
            if keyCode == kVK_ANSI_C && !isDraft { return .copy }
            if keyCode == kVK_ANSI_R && !isDraft { return .retry }
        }
        return nil
    }
}
