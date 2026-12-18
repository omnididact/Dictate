import AppKit
import ApplicationServices
import Carbon

@MainActor
enum TextInjector {
    struct Destination {
        let application: NSRunningApplication
        let restoreFromDictate: Bool
        let returnToTarget: Bool
        let preferredElement: AXUIElement?

        init(
            application: NSRunningApplication,
            restoreFromDictate: Bool,
            returnToTarget: Bool = false,
            preferredElement: AXUIElement? = nil
        ) {
            self.application = application
            self.restoreFromDictate = restoreFromDictate
            self.returnToTarget = returnToTarget
            self.preferredElement = preferredElement
        }
    }

    enum Delivery: Equatable {
        case pasted
        case copied
        case needsAccessibility
        case focusChanged
        case clipboardChanged

        var feedback: String? {
            switch self {
            case .pasted, .copied: return nil
            case .needsAccessibility:
                return "Transcript copied. Allow Dictate in Accessibility to paste automatically."
            case .focusChanged:
                return "Transcript copied. Dictate couldn’t return to the app where you started."
            case .clipboardChanged:
                return "Auto-paste skipped because the clipboard changed. Your transcript is in History."
            }
        }
    }

    enum FocusAction: Equatable {
        case paste, restore, copyOnly
    }

    static var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    static var canAutoPaste: Bool {
        isAccessibilityGranted && CGPreflightPostEventAccess()
    }

    static var frontmostExternalApplication: NSRunningApplication? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != NSRunningApplication.current.processIdentifier else { return nil }
        return frontmost
    }

    static func destination(previousApplication: NSRunningApplication?) -> Destination? {
        if let frontmost = frontmostExternalApplication {
            return Destination(application: frontmost, restoreFromDictate: false)
        }
        guard NSRunningApplication.current.isActive, let previousApplication,
              !previousApplication.isTerminated else { return nil }
        return Destination(application: previousApplication, restoreFromDictate: true)
    }

    static func requestAccessibilityPrompt() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: kCFBooleanTrue!] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    static func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    static func focusAction(
        target: pid_t,
        frontmost: pid_t?,
        dictate: pid_t,
        canRestore: Bool,
        returnToTarget: Bool = false
    ) -> FocusAction {
        if target == dictate { return .copyOnly }
        if target == frontmost { return .paste }
        if returnToTarget { return .restore }
        if canRestore && frontmost == dictate { return .restore }
        return .copyOnly
    }

    static func activateApplication(_ app: NSRunningApplication) async -> Bool {
        guard !app.isTerminated else { return false }
        let targetPID = app.processIdentifier
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID { return true }

        let dictate = NSRunningApplication.current
        if dictate.isActive {
            NSApp.yieldActivation(to: app)
            _ = app.activate(from: dictate)
        } else {
            let axApp = AXUIElementCreateApplication(targetPID)
            _ = AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            _ = app.activate()
        }

        for attempt in 0..<14 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID { return true }
            if attempt == 4 {
                let axApp = AXUIElementCreateApplication(targetPID)
                _ = AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                _ = app.activate()
            }
            try? await Task.sleep(for: .milliseconds(25))
            if Task.isCancelled { return false }
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID
    }

    static func deliver(_ text: String, autoPaste: Bool, destination: Destination?,
                        selection: TextSelectionSnapshot? = nil, autoFocus: Bool = true) async -> Delivery {
        if autoPaste, let selection, selection.replaceNatively(with: text) { return .pasted }
        copyToClipboard(text)
        guard autoPaste else { return .copied }
        guard canAutoPaste else { return .needsAccessibility }
        guard let destination, !destination.application.isTerminated else { return .focusChanged }

        let clipboardVersion = NSPasteboard.general.changeCount
        let target = destination.application
        let targetPID = target.processIdentifier
        let dictate = NSRunningApplication.current
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        switch focusAction(target: targetPID, frontmost: frontmostPID, dictate: dictate.processIdentifier,
                           canRestore: destination.restoreFromDictate, returnToTarget: destination.returnToTarget) {
        case .copyOnly:
            return .focusChanged
        case .restore:
            guard await activateApplication(target) else {
                return Task.isCancelled ? .copied : .focusChanged
            }
        case .paste:
            break
        }

        try? await Task.sleep(for: .milliseconds(35))
        guard !Task.isCancelled else { return .copied }
        guard !target.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else {
            return .focusChanged
        }
        guard NSPasteboard.general.changeCount == clipboardVersion else { return .clipboardChanged }
        guard canAutoPaste else { return .needsAccessibility }
        if let selection, !selection.isCurrent { return .focusChanged }

        if selection == nil {
            if let preferred = destination.preferredElement {
                if !InputFieldResolver.isElementFocused(preferred, in: targetPID) {
                    _ = await InputFieldResolver.focusAndVerify(preferred, in: targetPID)
                }
                guard !Task.isCancelled else { return .copied }
                guard !target.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else {
                    return .focusChanged
                }
                guard NSPasteboard.general.changeCount == clipboardVersion else { return .clipboardChanged }
            }
            if autoFocus, case .focused(let element) = InputFieldResolver.resolveAndFocus(in: targetPID) {
                _ = await InputFieldResolver.verifyFocusSettled(element, in: targetPID)
                guard !Task.isCancelled else { return .copied }
                guard !target.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else {
                    return .focusChanged
                }
                guard NSPasteboard.general.changeCount == clipboardVersion else { return .clipboardChanged }
            }
        }
        return postPaste(to: targetPID) ? .pasted : .copied
    }

    private static func postPaste(to pid: pid_t) -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKeyCode = CGKeyCode(kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.postToPid(pid)
        keyUp.postToPid(pid)
        return true
    }
}
