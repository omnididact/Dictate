import AppKit
import Carbon
import CoreGraphics

@MainActor
final class UndoKey {
    var onUndo: (() -> Void)?
    /// Called once when another key is pressed while Undo is armed: the user has moved on,
    /// and the chord goes back to being the system's "delete previous word".
    var onInvalidate: (() -> Void)?
    private var armed = false
    private nonisolated(unsafe) var tap: CFMachPort?
    private nonisolated(unsafe) var source: CFRunLoopSource?

    deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
    }

    func start() {
        armed = true
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
            return
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue), callback: { _, type, event, pointer in
                guard let pointer else { return Unmanaged.passUnretained(event) }
                let handler = Unmanaged<UndoKey>.fromOpaque(pointer).takeUnretainedValue()
                nonisolated(unsafe) let mainRunLoopEvent = event
                let swallow = MainActor.assumeIsolated { handler.handle(type, event: mainRunLoopEvent) }
                return swallow ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        armed = false
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }

    private func handle(_ type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if armed, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard armed, type == .keyDown else { return false }
        guard Self.isUndoChord(keyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags) else {
            armed = false
            if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            onInvalidate?()
            return false
        }
        onUndo?()
        return true
    }

    static func isUndoChord(keyCode: Int64, flags: CGEventFlags) -> Bool {
        keyCode == kVK_Delete
            && flags.rawValue & UInt64(NX_DEVICERALTKEYMASK) != 0
            && flags.rawValue & UInt64(NX_DEVICELALTKEYMASK) == 0
            && flags.intersection([.maskCommand, .maskControl, .maskShift]).isEmpty
    }
}
