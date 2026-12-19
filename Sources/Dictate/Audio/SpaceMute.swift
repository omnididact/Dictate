import Carbon
import CoreGraphics
import Foundation

@MainActor
final class SpaceMute {
    var onMuteChanged: ((Bool) -> Void)?
    private nonisolated(unsafe) var tap: CFMachPort?
    private nonisolated(unsafe) var source: CFRunLoopSource?
    private var downEvent: CGEvent?
    private nonisolated(unsafe) var holdTask: Task<Void, Never>?
    private var muted = false
    private static let replayMarker: Int64 = 0x44494354

    deinit {
        holdTask?.cancel()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
    }

    func start() -> Bool {
        stop()
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask), callback: { _, type, event, pointer in
                guard let pointer else { return Unmanaged.passUnretained(event) }
                let handler = Unmanaged<SpaceMute>.fromOpaque(pointer).takeUnretainedValue()
                nonisolated(unsafe) let mainRunLoopEvent = event
                let passThrough = MainActor.assumeIsolated {
                    handler.shouldPass(type, event: mainRunLoopEvent)
                }
                return passThrough ? Unmanaged.passUnretained(event) : nil
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        resetKey()
    }

    private func resetKey() {
        holdTask?.cancel()
        holdTask = nil
        downEvent = nil
        if muted {
            muted = false
            onMuteChanged?(false)
        }
    }

    /// Another key went down while Space is held but before it became a mute: the user is typing,
    /// so send the held Space first and then this key, keeping their order ("hello world", not "hellow orld").
    private func releaseHeldSpace(before event: CGEvent) -> Bool {
        guard let held = downEvent, !muted, let key = event.copy() else { return true }
        holdTask?.cancel()
        holdTask = nil
        downEvent = nil
        for keyEvent in [held, key] {
            keyEvent.setIntegerValueField(.eventSourceUserData, value: Self.replayMarker)
            keyEvent.post(tap: .cgSessionEventTap)
        }
        return false
    }

    private func shouldPass(_ type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resetKey()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.replayMarker else { return true }
        guard event.getIntegerValueField(.keyboardEventKeycode) == kVK_Space else {
            if type == .keyDown { return releaseHeldSpace(before: event) }
            return true
        }

        if type == .keyDown {
            if downEvent != nil { return false }
            guard event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty,
                  event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
                  let copy = event.copy() else { return true }
            downEvent = copy
            holdTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let self else { return }
                muted = true
                onMuteChanged?(true)
            }
            return false
        }

        guard let downEvent else { return true }
        if !muted, let upEvent = event.copy() {
            for keyEvent in [downEvent, upEvent] {
                keyEvent.setIntegerValueField(.eventSourceUserData, value: Self.replayMarker)
                keyEvent.post(tap: .cgSessionEventTap)
            }
        }
        resetKey()
        return false
    }
}
