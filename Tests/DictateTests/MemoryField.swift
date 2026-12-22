import ApplicationServices
@testable import Dictate

/// An app with text inputs held in memory. Elements are inert `AXUIElement` tokens: nothing is asked
/// of macOS about them.
@MainActor
final class MemoryField: FieldAccess {
    struct Input {
        var text = ""
        var selection = NSRange(location: 0, length: 0)
        /// Text can be written directly (a native field); otherwise it only takes keystrokes.
        var writable = true
        var secure = false
    }

    static let main = 1
    static let other = 2
    static func element(_ id: Int) -> AXUIElement { AXUIElementCreateApplication(pid_t(900_000 + id)) }

    var inputs: [Int: Input]
    var focus: Int? = MemoryField.main
    /// How the field rewrites inserted text, like smart quotes or autocorrect.
    var autocorrect: (String) -> String = { $0 }
    var refusesWrites = false
    /// Selecting works, but writing the text is refused.
    var refusesText = false
    var keys: [Keystroke] = []

    var bundleIdentifier: String?
    var canAutoPaste = true
    var isFrontmost = true
    var hasOnScreenWindow = true
    var unicodeKeystrokesAvailable = true

    init(_ text: String = "", writable: Bool = true) {
        inputs = [Self.main: Input(text: text, selection: NSRange(location: text.utf16.count, length: 0),
                                   writable: writable)]
    }

    var text: String { inputs[Self.main]!.text }
    var caret: Int? {
        let selection = inputs[Self.main]!.selection
        return selection.length == 0 ? selection.location : nil
    }

    private func id(_ element: AXUIElement) -> Int { inputs.keys.first { CFEqual(Self.element($0), element) }! }
    private func input(_ element: AXUIElement) -> Input { inputs[id(element)]! }

    private func insert(_ text: String, into id: Int) {
        var input = inputs[id]!
        input.text = (input.text as NSString).replacingCharacters(in: input.selection, with: text)
        input.selection = NSRange(location: input.selection.location + text.utf16.count, length: 0)
        inputs[id] = input
    }

    func activate() async -> Bool { isFrontmost = true; return true }
    func focusedElement() -> InputFieldResolver.FocusedElementQuery {
        focus.map { .element(Self.element($0)) } ?? .nothing
    }
    func isFocused(_ element: AXUIElement) -> Bool { focus == id(element) }
    func resolveAndFocus() -> InputFieldFocusResult {
        guard focus == nil else { return .alreadyFocused }
        focus = Self.main
        return .focused(Self.element(Self.main))
    }
    func focusAndVerify(_ element: AXUIElement) async -> Bool { focus = id(element); return true }
    func verifyFocusSettled(_ element: AXUIElement) async -> Bool { isFocused(element) }
    func remember(_ element: AXUIElement) {}
    func window(of element: AXUIElement) -> AXUIElement? { Self.element(0) }
    func isSecure(_ element: AXUIElement) -> Bool { input(element).secure }
    func isSameField(_ a: AXUIElement, _ b: AXUIElement) -> Bool { CFEqual(a, b) }
    func canTypeInto(_ element: AXUIElement) -> Bool { !input(element).secure }
    func editableField(_ element: AXUIElement) -> AXUIElement? { input(element).writable ? element : nil }
    func value(of element: AXUIElement) -> NSString? { input(element).text as NSString }
    func characterCount(of element: AXUIElement) -> Int? { input(element).text.utf16.count }
    func string(in element: AXUIElement, range: CFRange) -> String? {
        let text = input(element).text as NSString
        guard range.location >= 0, range.location + range.length <= text.length else { return nil }
        return text.substring(with: NSRange(location: range.location, length: range.length))
    }
    func selectedRange(of element: AXUIElement) -> CFRange? {
        let selection = input(element).selection
        return CFRange(location: selection.location, length: selection.length)
    }
    func select(_ range: CFRange, in element: AXUIElement) -> Bool {
        guard !refusesWrites else { return false }
        inputs[id(element)]!.selection = NSRange(location: range.location, length: range.length)
        return true
    }
    func replaceSelection(with text: String, in element: AXUIElement) -> Bool {
        guard !refusesWrites, !refusesText else { return false }
        insert(autocorrect(text), into: id(element))
        return true
    }

    func keyboard() -> @MainActor (Keystroke) async -> Void {
        { [self] key in
            keys.append(key)
            guard let focus else { return }
            switch key {
            case .delete:
                let selection = inputs[focus]!.selection
                if selection.length == 0 {
                    guard selection.location > 0 else { return }
                    inputs[focus]!.selection = (inputs[focus]!.text as NSString)
                        .rangeOfComposedCharacterSequence(at: selection.location - 1)
                }
                insert("", into: focus)
            case .shiftReturn: insert("\n", into: focus)
            case .text(let units): insert(autocorrect(String(decoding: units, as: UTF16.self)), into: focus)
            }
        }
    }
}
