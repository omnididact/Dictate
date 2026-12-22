import AppKit
import ApplicationServices
import Carbon

enum Keystroke {
    case delete
    case shiftReturn
    case text([UInt16])
}

/// What `LiveTyper` needs from one app's text field: reading, writing, focus, keystrokes and whether
/// the app is in front. Elements are opaque handles, compared with `CFEqual`.
@MainActor
protocol FieldAccess: AnyObject {
    var bundleIdentifier: String? { get }
    var canAutoPaste: Bool { get }
    var isFrontmost: Bool { get }
    var hasOnScreenWindow: Bool { get }
    var unicodeKeystrokesAvailable: Bool { get }
    func activate() async -> Bool

    func focusedElement() -> InputFieldResolver.FocusedElementQuery
    func isFocused(_ element: AXUIElement) -> Bool
    func resolveAndFocus() -> InputFieldFocusResult
    func focusAndVerify(_ element: AXUIElement) async -> Bool
    func verifyFocusSettled(_ element: AXUIElement) async -> Bool
    func remember(_ element: AXUIElement)
    func window(of element: AXUIElement) -> AXUIElement?
    func isSecure(_ element: AXUIElement) -> Bool
    func isSameField(_ a: AXUIElement, _ b: AXUIElement) -> Bool
    func canTypeInto(_ element: AXUIElement) -> Bool

    /// The element, if its text can be written directly.
    func editableField(_ element: AXUIElement) -> AXUIElement?
    func value(of element: AXUIElement) -> NSString?
    func characterCount(of element: AXUIElement) -> Int?
    func string(in element: AXUIElement, range: CFRange) -> String?
    func selectedRange(of element: AXUIElement) -> CFRange?
    func select(_ range: CFRange, in element: AXUIElement) -> Bool
    func replaceSelection(with text: String, in element: AXUIElement) -> Bool

    /// A key presser for one typing pass.
    func keyboard() -> @MainActor (Keystroke) async -> Void
}

/// The real field: Accessibility and CGEvent, addressed to one process.
final class MacFieldAccess: FieldAccess {
    private let pid: pid_t
    let bundleIdentifier: String?

    init(pid: pid_t) {
        self.pid = pid
        bundleIdentifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        InputFieldResolver.enableAccessibility(for: pid, bundleIdentifier: bundleIdentifier)
    }

    var canAutoPaste: Bool { TextInjector.canAutoPaste }
    var isFrontmost: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
    var hasOnScreenWindow: Bool { InputFieldResolver.hasOnScreenWindow(pid: pid) }
    var unicodeKeystrokesAvailable: Bool { TextInjector.unicodeKeystrokesAvailable }

    func activate() async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return await TextInjector.activateApplication(app)
    }

    func focusedElement() -> InputFieldResolver.FocusedElementQuery { InputFieldResolver.queryFocusedElement(in: pid) }
    func isFocused(_ element: AXUIElement) -> Bool { InputFieldResolver.isElementFocused(element, in: pid) }
    func resolveAndFocus() -> InputFieldFocusResult { InputFieldResolver.resolveAndFocus(in: pid) }
    func focusAndVerify(_ element: AXUIElement) async -> Bool { await InputFieldResolver.focusAndVerify(element, in: pid) }
    func verifyFocusSettled(_ element: AXUIElement) async -> Bool { await InputFieldResolver.verifyFocusSettled(element, in: pid) }
    func remember(_ element: AXUIElement) { InputFieldResolver.rememberFocusedElement(element, in: pid) }
    func window(of element: AXUIElement) -> AXUIElement? { InputFieldResolver.window(of: element) }
    func isSecure(_ element: AXUIElement) -> Bool { InputFieldResolver.isSecureElement(element) }
    func isSameField(_ a: AXUIElement, _ b: AXUIElement) -> Bool { InputFieldResolver.isSameLogicalField(a, b) }
    func canTypeInto(_ element: AXUIElement) -> Bool { InputFieldResolver.canTypeInto(element) }

    func editableField(_ element: AXUIElement) -> AXUIElement? { LiveTyper.editableField(element) }
    func value(of element: AXUIElement) -> NSString? { LiveTyper.value(of: element) }
    func characterCount(of element: AXUIElement) -> Int? { LiveTyper.characterCount(of: element) }
    func string(in element: AXUIElement, range: CFRange) -> String? { LiveTyper.string(in: element, range: range) }
    func selectedRange(of element: AXUIElement) -> CFRange? { LiveTyper.selectedRange(of: element) }

    func select(_ range: CFRange, in element: AXUIElement) -> Bool {
        var range = range
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    func replaceSelection(with text: String, in element: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    func keyboard() -> @MainActor (Keystroke) async -> Void {
        let pid = pid
        let source = TextInjector.privateEventSource()
        return { key in
            switch key {
            case .delete: await TextInjector.postKeyAsync(CGKeyCode(kVK_Delete), to: pid, source: source)
            case .shiftReturn:
                await TextInjector.postKeyAsync(CGKeyCode(kVK_Return), flags: .maskShift, to: pid, source: source)
            case .text(let slice): await TextInjector.postUnicodeSliceAsync(slice, to: pid, source: source)
            }
        }
    }
}

/// Accessibility reads, also used outside live typing.
extension LiveTyper {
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

    fileprivate static func value(of element: AXUIElement) -> NSString? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? NSString
    }

    fileprivate static func characterCount(of element: AXUIElement) -> Int? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &value) == .success
        else { return nil }
        return (value as? NSNumber)?.intValue
    }

    /// The text in `range`, read with AXStringForRange where supported, else cut from the full value.
    static func string(in element: AXUIElement, range: CFRange) -> String? {
        guard range.location >= 0, range.length >= 0 else { return nil }
        if range.length == 0 { return "" }
        var cfRange = range
        if let rangeValue = AXValueCreate(.cfRange, &cfRange) {
            var result: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, rangeValue, &result
            ) == .success, let string = result as? String, (string as NSString).length == range.length {
                return string
            }
        }
        guard let full = value(of: element), range.location + range.length <= full.length else { return nil }
        return full.substring(with: NSRange(location: range.location, length: range.length))
    }

    static func selectedRange(of element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
    }
}
