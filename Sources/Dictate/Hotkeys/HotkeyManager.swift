import AppKit
import Carbon
import Foundation
import os

struct DictationShortcut: Codable, Equatable, Sendable {
    static let rightOption = DictationShortcut(
        keyCode: UInt32(kVK_RightOption),
        modifiers: 0,
        keyLabel: "Right ⌥"
    )

    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String

    var displayLabel: String { keyLabel }
}

enum ActivationMode: String, CaseIterable, Identifiable, Sendable {
    case toggle
    case hold

    var id: String { rawValue }

    var label: String {
        switch self {
        case .toggle: return "Toggle"
        case .hold: return "Hold to Talk"
        }
    }
}

struct RightOptionKeyTracker {
    enum Transition: Equatable {
        case none
        case pressed
        case promptChord
        case chordUsed
        case released(clean: Bool)
    }

    private(set) var isRightOptionDown = false
    private(set) var chordUsed = false
    private var promptChord = false

    mutating func reset() {
        isRightOptionDown = false
        chordUsed = false
        promptChord = false
    }

    mutating func handleFlagsChanged(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Transition {
        let raw = modifierFlags.rawValue
        let hasRightAlt = (raw & UInt(NX_DEVICERALTKEYMASK)) != 0
        let hasLeftAlt = (raw & UInt(NX_DEVICELALTKEYMASK)) != 0
        let rightCommand = raw & UInt(NX_DEVICERCMDKEYMASK) != 0
        let leftCommand = raw & UInt(NX_DEVICELCMDKEYMASK) != 0
        let incompatible = hasLeftAlt || leftCommand || (modifierFlags.contains(.command) && !rightCommand)
            || !modifierFlags.intersection([.control, .shift, .function]).isEmpty
        let rightOption = hasRightAlt || (!hasLeftAlt && modifierFlags.contains(.option))

        if !isRightOptionDown {
            guard keyCode == kVK_RightOption, rightOption, !incompatible else { return .none }
            isRightOptionDown = true
            promptChord = rightCommand
            return rightCommand ? .promptChord : .pressed
        }
        if !rightOption {
            let clean = keyCode == kVK_RightOption && !chordUsed && !incompatible
            reset()
            return .released(clean: clean)
        }
        if incompatible { return handleKeyDown() }
        if rightCommand, !promptChord, !chordUsed {
            promptChord = true
            return .promptChord
        }
        return .none
    }

    mutating func handleKeyDown() -> Transition {
        guard isRightOptionDown, !chordUsed else { return .none }
        chordUsed = true
        return .chordUsed
    }
}

@MainActor
final class HotkeyManager {
    private nonisolated(unsafe) var promptHotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var escapeHotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var returnHotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?

    private nonisolated(unsafe) var globalFlagsMonitor: Any?
    private nonisolated(unsafe) var localFlagsMonitor: Any?
    private nonisolated(unsafe) var globalKeyDownMonitor: Any?
    private nonisolated(unsafe) var localKeyDownMonitor: Any?
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []

    private var tracker = RightOptionKeyTracker()
    private let rightOptionDownFlag = OSAllocatedUnfairLock(initialState: false)

    var onMainKeyDown: (() -> Void)?
    var onMainKeyChordUsed: (() -> Void)?
    var onMainKeyUp: (() -> Void)?
    var onPromptChordDown: (() -> Void)?
    var onPromptPressed: (() -> Void)?
    var onEscapePressed: (() -> Void)?
    var onReturnPressed: (() -> Void)?
    var onSystemSuspend: (() -> Void)?

    private static let signature: OSType = 0x44494354
    private static let escapeHotKeyID: UInt32 = 2
    private static let promptHotKeyID: UInt32 = 3
    private static let returnHotKeyID: UInt32 = 4

    init() {
        installHotKeyHandler()
        let center = NSWorkspace.shared.notificationCenter
        let suspending: [Notification.Name] = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification]
        for name in suspending + [NSWorkspace.didWakeNotification] {
            let suspends = suspending.contains(name)
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.tracker.reset()
                    self?.rightOptionDownFlag.withLock { $0 = false }
                    if suspends { self?.onSystemSuspend?() }
                }
            }
            workspaceObservers.append(observer)
        }
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { center.removeObserver(observer) }
        if let monitor = globalFlagsMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localFlagsMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = globalKeyDownMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localKeyDownMonitor { NSEvent.removeMonitor(monitor) }
        if let ref = promptHotKeyRef { UnregisterEventHotKey(ref) }
        if let ref = escapeHotKeyRef { UnregisterEventHotKey(ref) }
        if let ref = returnHotKeyRef { UnregisterEventHotKey(ref) }
        if let handler = eventHandlerRef { RemoveEventHandler(handler) }
    }

    private func installHotKeyHandler() {
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.signature == HotkeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }

                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                let kind = GetEventKind(event)
                let id = hotKeyID.id
                if id == HotkeyManager.promptHotKeyID, kind == kEventHotKeyReleased {
                    Task { @MainActor in manager.onPromptPressed?() }
                } else if id == HotkeyManager.escapeHotKeyID, kind == kEventHotKeyPressed {
                    Task { @MainActor in manager.onEscapePressed?() }
                } else if id == HotkeyManager.returnHotKeyID, kind == kEventHotKeyPressed {
                    Task { @MainActor in manager.onReturnPressed?() }
                }
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            selfPtr,
            &eventHandlerRef
        )
    }

    func suspend() {
        tracker.reset()
        rightOptionDownFlag.withLock { $0 = false }
        if let ref = promptHotKeyRef {
            UnregisterEventHotKey(ref)
            promptHotKeyRef = nil
        }
        if let monitor = globalFlagsMonitor {
            NSEvent.removeMonitor(monitor)
            globalFlagsMonitor = nil
        }
        if let monitor = localFlagsMonitor {
            NSEvent.removeMonitor(monitor)
            localFlagsMonitor = nil
        }
        if let monitor = globalKeyDownMonitor {
            NSEvent.removeMonitor(monitor)
            globalKeyDownMonitor = nil
        }
        if let monitor = localKeyDownMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyDownMonitor = nil
        }
    }

    func register(shortcut: DictationShortcut = .rightOption) -> Bool {
        suspend()
        guard shortcut == .rightOption else { return false }

        let promptID = EventHotKeyID(signature: Self.signature, id: Self.promptHotKeyID)
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | shiftKey), promptID,
                            GetApplicationEventTarget(), 0, &promptHotKeyRef)

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            Task { @MainActor [weak self] in
                self?.processFlagsChanged(keyCode: keyCode, modifierFlags: flags)
            }
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            MainActor.assumeIsolated {
                self?.processFlagsChanged(keyCode: keyCode, modifierFlags: flags)
            }
            return event
        }

        let heldFlag = rightOptionDownFlag
        globalKeyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard heldFlag.withLock({ $0 }) || event.modifierFlags.contains(.option) else { return }
            Task { @MainActor [weak self] in
                self?.processKeyDown()
            }
        }

        localKeyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if heldFlag.withLock({ $0 }) || event.modifierFlags.contains(.option) {
                MainActor.assumeIsolated {
                    self?.processKeyDown()
                }
            }
            return event
        }

        return globalFlagsMonitor != nil && localFlagsMonitor != nil
    }

    private func processFlagsChanged(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) {
        let transition = tracker.handleFlagsChanged(keyCode: keyCode, modifierFlags: modifierFlags)
        let isDown = tracker.isRightOptionDown
        rightOptionDownFlag.withLock { $0 = isDown }
        apply(transition)
    }

    private func processKeyDown() {
        apply(tracker.handleKeyDown())
    }

    private func apply(_ transition: RightOptionKeyTracker.Transition) {
        switch transition {
        case .none:
            break
        case .pressed:
            onMainKeyDown?()
        case .promptChord:
            onPromptChordDown?()
        case .chordUsed:
            onMainKeyChordUsed?()
        case .released(let clean):
            if !clean { onMainKeyChordUsed?() }
            onMainKeyUp?()
        }
    }

    func setEscapeCaptureEnabled(_ enabled: Bool) {
        setCapture(enabled, keyCode: kVK_Escape, id: Self.escapeHotKeyID, ref: &escapeHotKeyRef)
    }

    func setReturnCaptureEnabled(_ enabled: Bool) {
        setCapture(enabled, keyCode: kVK_Return, id: Self.returnHotKeyID, ref: &returnHotKeyRef)
    }

    private func setCapture(_ enabled: Bool, keyCode: Int, id: UInt32, ref: inout EventHotKeyRef?) {
        if enabled {
            guard ref == nil else { return }
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
            RegisterEventHotKey(UInt32(keyCode), 0, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        } else if let existing = ref {
            UnregisterEventHotKey(existing)
            ref = nil
        }
    }
}
