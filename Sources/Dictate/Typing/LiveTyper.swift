import AppKit
import ApplicationServices

@MainActor
final class LiveTyper {
    let pid: pid_t
    let autoFocus: Bool
    private(set) var typed = ""
    private(set) var abandoned = false
    private var originalSelection = ""
    private var precedingChars = ""
    private var field: AXUIElement?
    private var initialFocus: AXUIElement?
    private let preferredElement: AXUIElement?
    private var range = CFRange(location: 0, length: 0)
    private var attached = false
    private var pendingText: String?
    private var pendingAllowShrink = false
    private var typingTask: Task<Void, Never>?

    var targetElement: AXUIElement? { initialFocus ?? preferredElement }

    init(pid: pid_t, autoFocus: Bool = true, preferredElement: AXUIElement? = nil) {
        self.pid = pid
        self.autoFocus = autoFocus
        self.preferredElement = preferredElement
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    @discardableResult
    func prepareFocus() -> InputFieldFocusResult {
        guard !attached, TextInjector.canAutoPaste, isFrontmost else { return .none }
        if let preferredElement, InputFieldResolver.isElementFocused(preferredElement, in: pid) {
            return .alreadyFocused
        }
        guard autoFocus else { return .none }
        return InputFieldResolver.resolveAndFocus(in: pid)
    }

    func flush() async {
        pendingText = nil
        await typingTask?.value
        typingTask = nil
    }

    func ensureFocusBeforeFinalUpdate(activateApp: Bool = false) async {
        await flush()
        guard !abandoned, TextInjector.canAutoPaste else { return }

        if !isFrontmost {
            guard activateApp, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
            guard await TextInjector.activateApplication(app) else { return }
            try? await Task.sleep(for: .milliseconds(35))
        }

        guard isFrontmost else { return }

        if attached {
            if let initialFocus, field == nil, !InputFieldResolver.isElementFocused(initialFocus, in: pid) {
                _ = await InputFieldResolver.focusAndVerify(initialFocus, in: pid)
            }
            return
        }

        if let preferredElement {
            _ = await InputFieldResolver.focusAndVerify(preferredElement, in: pid)
            return
        }

        guard autoFocus else { return }
        if case .focused(let element) = InputFieldResolver.resolveAndFocus(in: pid) {
            _ = await InputFieldResolver.verifyFocusSettled(element, in: pid)
        }
    }

    @discardableResult
    func revertInBackgroundIfNative() -> Bool {
        guard !typed.isEmpty, let field else { return false }
        if case .done = replace(in: field, with: originalSelection) {
            typed = originalSelection
            return true
        }
        return false
    }

    @discardableResult
    func revertAsync(allowAppSwitch: Bool = false) async -> Bool {
        await flush()
        guard !typed.isEmpty else { return true }
        if revertInBackgroundIfNative() { return true }
        guard TextInjector.canAutoPaste else { return false }

        if !isFrontmost {
            guard allowAppSwitch,
                  InputFieldResolver.hasOnScreenWindow(pid: pid),
                  let app = NSRunningApplication(processIdentifier: pid),
                  await TextInjector.activateApplication(app) else {
                return false
            }
            try? await Task.sleep(for: .milliseconds(35))
        }
        guard isFrontmost else { return false }
        if let initialFocus, !InputFieldResolver.isElementFocused(initialFocus, in: pid) {
            guard await InputFieldResolver.focusAndVerify(initialFocus, in: pid) else { return false }
        }
        let outcome = await TextInjector.retypeAsync(from: typed, to: originalSelection, in: pid, allowShrink: true)
        typed = outcome.resultingText
        return outcome.completed
    }

    func syncLive(_ text: String, allowShrink: Bool = false) {
        guard !abandoned else { return }
        let adjusted = TextInjector.contextualInsertText(text, preceding: precedingChars)
        guard adjusted != typed else { return }

        if attached, field != nil {
            _ = update(to: text)
            return
        }

        guard isFrontmost else { return }
        pendingText = text
        if allowShrink { pendingAllowShrink = true }
        guard typingTask == nil else { return }
        typingTask = Task { @MainActor [weak self] in
            await self?.drainPendingKeystrokes()
        }
    }

    private func drainPendingKeystrokes() async {
        defer { typingTask = nil }
        while let next = pendingText {
            let allowShrink = pendingAllowShrink
            pendingText = nil
            pendingAllowShrink = false
            guard !abandoned, isFrontmost else { break }
            _ = await updateAsync(
                to: next,
                maxBackspaces: allowShrink ? nil : 0,
                allowShrink: allowShrink
            )
        }
    }

    private func attachIfNeeded() -> Bool {
        if attached { return true }
        guard isFrontmost else { return false }

        var resolvedElement: AXUIElement?
        if let preferredElement, InputFieldResolver.isElementFocused(preferredElement, in: pid) {
            resolvedElement = preferredElement
        } else if autoFocus, case .focused(let element) = InputFieldResolver.resolveAndFocus(in: pid) {
            resolvedElement = element
        }

        let focusedNow = Self.focusedElement(in: pid)
        attached = true
        initialFocus = focusedNow ?? resolvedElement
        if let initialFocus {
            InputFieldResolver.rememberFocusedElement(initialFocus, in: pid)
        }
        field = initialFocus.flatMap(Self.editableField)
        if let field {
            range = Self.selectedRange(of: field) ?? range
            if let before = Self.value(of: field), range.location >= 0, range.length >= 0,
               range.location + range.length <= before.length {
                if range.length > 0 {
                    originalSelection = before.substring(with: NSRange(location: range.location, length: range.length))
                } else if range.location > 0 {
                    let start = max(0, range.location - 2)
                    precedingChars = before.substring(with: NSRange(location: start, length: range.location - start))
                }
            }
        }
        return true
    }

    @discardableResult
    func update(to text: String) -> Bool {
        if let result = finishWithoutKeys(text) { return result }
        let targetText = TextInjector.contextualInsertText(text, preceding: precedingChars)
        guard isFrontmost, TextInjector.retype(from: typed, to: targetText, in: pid) else { return false }
        typed = targetText
        return true
    }

    @discardableResult
    func updateAsync(
        to text: String,
        maxBackspaces: Int? = nil,
        allowShrink: Bool = false
    ) async -> Bool {
        if let result = finishWithoutKeys(text) { return result }
        let outcome = await TextInjector.retypeAsync(
            from: typed,
            to: TextInjector.contextualInsertText(text, preceding: precedingChars),
            in: pid,
            maxBackspaces: maxBackspaces,
            allowShrink: allowShrink
        )
        typed = outcome.resultingText
        return outcome.completed
    }

    private func finishWithoutKeys(_ text: String) -> Bool? {
        guard !abandoned else { return false }
        guard TextInjector.canAutoPaste else { return give(up: !typed.isEmpty) }

        if attached, let field, !isFrontmost {
            let targetText = TextInjector.contextualInsertText(text, preceding: precedingChars)
            guard targetText != typed else { return true }
            switch replace(in: field, with: targetText) {
            case .done:
                typed = targetText
                return true
            case .unchanged:
                return false
            case .conflict:
                return give(up: true)
            }
        }

        guard isFrontmost else { return false }
        guard attachIfNeeded() else { return false }

        if let initialFocus, field == nil {
            if let current = Self.focusedElement(in: pid) {
                if CFEqual(current, initialFocus) || InputFieldResolver.isSameLogicalField(current, initialFocus) {
                    self.initialFocus = current
                } else {
                    return false
                }
            } else if !InputFieldResolver.isElementFocused(initialFocus, in: pid) {
                return false
            }
        }

        let targetText = TextInjector.contextualInsertText(text, preceding: precedingChars)
        guard targetText != typed else { return true }

        if let field {
            switch replace(in: field, with: targetText) {
            case .done:
                typed = targetText
                return true
            case .unchanged where typed.isEmpty:
                self.field = nil
            default:
                return give(up: true)
            }
        }
        return nil
    }

    private var isFrontmost: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }

    private func give(up: Bool) -> Bool {
        if up { abandoned = true }
        return false
    }

    private enum Replacement { case done, unchanged, conflict }

    private func replace(in field: AXUIElement, with text: String) -> Replacement {
        guard range.location >= 0, range.length >= 0,
              let before = Self.value(of: field), range.location + range.length <= before.length else { return .conflict }
        let ours = NSRange(location: range.location, length: range.length)
        if !typed.isEmpty, before.substring(with: ours) != typed { return .conflict }
        let edit = TextInjector.fieldEdit(from: typed, to: text, selection: range)
        var target = edit.range
        let selection = Self.selectedRange(of: field)
        if selection?.location != target.location || selection?.length != target.length {
            guard let value = AXValueCreate(.cfRange, &target),
                  AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success
            else { return .unchanged }
        }
        guard AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, edit.insertion as CFString) == .success
        else { return .unchanged }
        guard let after = Self.value(of: field) else { return .conflict }
        let inserted = NSRange(location: range.location, length: (text as NSString).length)
        if after.length == before.length - ours.length + inserted.length,
           NSMaxRange(inserted) <= after.length, after.substring(with: inserted) == text {
            range.length = inserted.length
            if target.location + target.length < range.location + ours.length {
                var caret = CFRange(location: range.location + inserted.length, length: 0)
                if let value = AXValueCreate(.cfRange, &caret) {
                    _ = AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value)
                }
            }
            return .done
        }
        return after.isEqual(to: before as String) ? .unchanged : .conflict
    }

    static func focusedElement(in pid: pid_t) -> AXUIElement? {
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute as CFString,
                                            &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return (focused as! AXUIElement)
    }

    static func editableField(_ element: AXUIElement) -> AXUIElement? {
        var names: CFArray?
        AXUIElementCopyAttributeNames(element, &names)
        if let names = names as? [String], names.contains("AXDOMIdentifier") || names.contains("AXDOMClassList") {
            return nil
        }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue, value(of: element) != nil, selectedRange(of: element) != nil else { return nil }
        return element
    }

    private static func value(of element: AXUIElement) -> NSString? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? NSString
    }

    static func selectedRange(of element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
    }
}

extension LiveTyper {
    struct EditAnchor {
        let prefix: Int
        let suffix: Int
        let length: Int
    }

    func editAnchor() -> EditAnchor? {
        guard !typed.isEmpty, range.location >= 0, range.length >= 0, let field, let text = Self.value(of: field),
              range.location + range.length <= text.length,
              text.substring(with: NSRange(location: range.location, length: range.length)) == typed else { return nil }
        return .init(prefix: text.substring(to: range.location).hashValue,
                     suffix: text.substring(from: range.location + range.length).hashValue, length: text.length)
    }

    func correction(since anchor: EditAnchor) -> String? {
        guard !abandoned, range.location >= 0, range.length >= 0, let field, let text = Self.value(of: field) else { return nil }
        let size = range.length + text.length - anchor.length
        guard size > 0, range.location + size <= text.length,
              text.substring(to: range.location).hashValue == anchor.prefix,
              text.substring(from: range.location + size).hashValue == anchor.suffix else { return nil }
        let edited = text.substring(with: NSRange(location: range.location, length: size))
        return edited == typed ? nil : edited
    }
}
