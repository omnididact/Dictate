import AppKit
import ApplicationServices

@MainActor
final class LiveTyper {
    let pid: pid_t
    let autoFocus: Bool
    private let access: any FieldAccess
    private(set) var typed = ""
    /// The part of the dictated text (before spacing and casing adjustments) that `typed` covers.
    private(set) var typedSource = ""
    private(set) var abandoned = false
    /// The focused element is a password field, so nothing is typed.
    private(set) var refusedSecureField = false
    /// The keyboard input source (an IME or a non-Latin layout) can't take Unicode keystrokes.
    private(set) var keystrokesUnavailable = false
    /// The last keystroke update couldn't tell where the typed text ends in the new transcript.
    private(set) var appendStalled = false
    private(set) var consecutiveRefusals = 0
    /// Keystrokes followed focus to a different text input in the same window.
    private(set) var reanchored = false
    private var originalSelection = ""
    private var precedingChars = ""
    private var field: AXUIElement?
    private var initialFocus: AXUIElement?
    private var anchorWindow: AXUIElement?
    private let preferredElement: AXUIElement?
    private let flattensNewlines: Bool
    private var range = CFRange(location: 0, length: 0)
    private var attached = false
    private var attachAttempts = 0
    private var pendingText: String?
    private var pendingAllowShrink = false
    private var typingTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var latestSource: String?
    private var unchangedStreak = 0
    /// The unadjusted target text that `typed` stands for; differs from `typed` once the field autocorrected it.
    private var typedTarget = ""
    /// How the field rewrote what was typed (smart quotes, autocorrect), so later writes only append.
    private var fieldOverride: (intended: String, actual: String)?
    private var fieldLength: Int?
    private var rangeReadsVerified = false

    private static let maxUnchangedRetries = 3

    /// Called after typing work that finishes outside `syncLive`, so status can be refreshed.
    var onStateChange: (() -> Void)?

    var targetElement: AXUIElement? { initialFocus ?? preferredElement }

    /// Text is being held back instead of reaching the field.
    var isStalled: Bool {
        abandoned || keystrokesUnavailable || appendStalled || consecutiveRefusals >= 2
    }

    init(pid: pid_t, autoFocus: Bool = true, preferredElement: AXUIElement? = nil, access: (any FieldAccess)? = nil) {
        let access = access ?? MacFieldAccess(pid: pid)
        self.access = access
        self.pid = pid
        self.autoFocus = autoFocus
        self.preferredElement = preferredElement
        flattensNewlines = InputFieldResolver.isDirectKeyboardApp(bundleIdentifier: access.bundleIdentifier)
    }

    @discardableResult
    func prepareFocus() -> InputFieldFocusResult {
        guard !attached, access.canAutoPaste, isFrontmost else { return .none }
        if let preferredElement, access.isFocused(preferredElement) {
            return .alreadyFocused
        }
        guard autoFocus else { return .none }
        return access.resolveAndFocus()
    }

    func flush() async {
        pendingText = nil
        retryTask?.cancel()
        retryTask = nil
        await typingTask?.value
        typingTask = nil
    }

    func ensureFocusBeforeFinalUpdate(activateApp: Bool = false) async {
        await flush()
        guard !abandoned, access.canAutoPaste else { return }

        if !isFrontmost {
            guard activateApp, await access.activate() else { return }
            try? await Task.sleep(for: .milliseconds(35))
        }

        guard isFrontmost else { return }

        // If focusing the original element fails (it re-rendered), the final update follows
        // focus to another text input in the same window rather than giving up.
        if attached {
            if let initialFocus, field == nil, !access.isFocused(initialFocus) {
                _ = await access.focusAndVerify(initialFocus)
            }
            return
        }

        if let preferredElement {
            _ = await access.focusAndVerify(preferredElement)
            return
        }

        guard autoFocus else { return }
        if case .focused(let element) = access.resolveAndFocus() {
            _ = await access.verifyFocusSettled(element)
        }
    }

    @discardableResult
    func revertInBackgroundIfNative() -> Bool {
        guard !typed.isEmpty, let field else { return false }
        fieldOverride = nil
        if case .done = replace(in: field, with: originalSelection) {
            typed = originalSelection
            typedTarget = originalSelection
            typedSource = ""
            return true
        }
        return false
    }

    /// Removes what was typed. With `requireVerification`, Deletes are only sent once Accessibility
    /// confirms the typed text sits right before the caret; otherwise only a contradicting read stops it.
    @discardableResult
    func revertAsync(allowAppSwitch: Bool = false, requireVerification: Bool = false) async -> Bool {
        await flush()
        guard !typed.isEmpty else { return true }
        if revertInBackgroundIfNative() { return true }
        guard access.canAutoPaste else { return false }

        if !isFrontmost {
            guard allowAppSwitch, access.hasOnScreenWindow, await access.activate() else {
                return false
            }
            try? await Task.sleep(for: .milliseconds(35))
        }
        guard isFrontmost else { return false }
        if let initialFocus, !access.isFocused(initialFocus) {
            guard await access.focusAndVerify(initialFocus) else { return false }
        }
        switch checkTypedBeforeCaret() {
        case .verified:
            break
        case .unknown where !requireVerification:
            break
        default:
            return false
        }
        let outcome = await TextInjector.retypeAsync(from: typed, to: originalSelection, in: access, allowShrink: true)
        typed = outcome.resultingText
        typedTarget = typed
        typedSource = ""
        return outcome.completed
    }

    private enum CaretCheck { case verified, mismatch, unknown }

    private func checkTypedBeforeCaret() -> CaretCheck {
        guard case .element(let element) = access.focusedElement() else { return .unknown }
        if access.isSecure(element) { return .mismatch }
        guard let caret = access.selectedRange(of: element) else { return .unknown }
        guard caret.length == 0 else { return .mismatch }
        let length = (typed as NSString).length
        guard caret.location >= length else { return .mismatch }
        guard let before = access.string(in: element, range: CFRange(location: caret.location - length, length: length)) else {
            return .unknown
        }
        return LiveTypingText.sameTypedText(before, typed) ? .verified : .mismatch
    }

    func syncLive(_ text: String, allowShrink: Bool = false) {
        guard !abandoned else { return }
        latestSource = text
        guard target(for: text) != typed else { return }

        if attached, field != nil, let wrote = finishWithoutKeys(text) {
            if !wrote { scheduleRetry() }
            onStateChange?()
            return
        }

        guard isFrontmost else { return }
        enqueueKeystrokes(text, allowShrink: allowShrink)
    }

    private func enqueueKeystrokes(_ text: String, allowShrink: Bool) {
        pendingText = text
        if allowShrink { pendingAllowShrink = true }
        guard typingTask == nil else { return }
        typingTask = Task { @MainActor [weak self] in
            await self?.drainPendingKeystrokes()
        }
    }

    /// A field write that didn't take is retried a few times before falling back to keystrokes.
    private func scheduleRetry() {
        guard retryTask == nil, !abandoned, unchangedStreak > 0, unchangedStreak < Self.maxUnchangedRetries else { return }
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            if let text = self.latestSource { self.syncLive(text) }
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
        onStateChange?()
    }

    private func normalizedSource(_ text: String) -> String {
        flattensNewlines ? LiveTypingText.flattenNewlines(text) : text
    }

    private func target(for text: String) -> String {
        TextInjector.contextualInsertText(normalizedSource(text), preceding: precedingChars)
    }

    private func attachIfNeeded() -> Bool {
        if attached { return true }
        guard isFrontmost else { return false }

        var resolvedElement: AXUIElement?
        if let preferredElement, access.isFocused(preferredElement) {
            resolvedElement = preferredElement
        } else if autoFocus, case .focused(let element) = access.resolveAndFocus() {
            resolvedElement = element
        }

        var focusedNow: AXUIElement?
        switch access.focusedElement() {
        case .element(let element):
            focusedNow = element
        case .unknown:
            // The app didn't answer; ask again on the next update before typing blind.
            attachAttempts += 1
            if resolvedElement == nil, attachAttempts < 3 { return false }
        case .nothing:
            break
        }

        let candidate = focusedNow ?? resolvedElement
        if let candidate, access.isSecure(candidate) {
            refusedSecureField = true
            return false
        }
        refusedSecureField = false
        attached = true
        initialFocus = candidate
        anchorWindow = candidate.flatMap(access.window(of:))
        if let initialFocus {
            access.remember(initialFocus)
        }
        field = initialFocus.flatMap(access.editableField)
        if let field {
            range = access.selectedRange(of: field) ?? range
            if let before = access.value(of: field), range.location >= 0, range.length >= 0,
               range.location + range.length <= before.length {
                fieldLength = before.length
                rangeReadsVerified = access.characterCount(of: field) == before.length
                if range.length > 0 {
                    originalSelection = before.substring(with: NSRange(location: range.location, length: range.length))
                } else if range.location > 0 {
                    let start = max(0, range.location - 2)
                    precedingChars = before.substring(with: NSRange(location: start, length: range.location - start))
                }
            }
        } else if let initialFocus, let caret = access.selectedRange(of: initialFocus), caret.location >= 0, caret.length >= 0 {
            // Web and Electron fields take keystrokes, but their text can often still be read
            // for spacing and casing ("Thanks" + "see you" → "Thanks. See you" stays right).
            if caret.length > 0 {
                originalSelection = access.string(in: initialFocus, range: caret) ?? ""
            } else if caret.location > 0 {
                let start = max(0, caret.location - 2)
                precedingChars = access.string(
                    in: initialFocus, range: CFRange(location: start, length: caret.location - start)
                ) ?? ""
            }
        }
        return true
    }

    /// Types `text`. Field writes happen right away; keystrokes are typed asynchronously.
    @discardableResult
    func update(to text: String) -> Bool {
        if let result = finishWithoutKeys(text) { return result }
        guard isFrontmost else { return false }
        enqueueKeystrokes(text, allowShrink: false)
        return true
    }

    @discardableResult
    func updateAsync(
        to text: String,
        maxBackspaces: Int? = nil,
        allowShrink: Bool = false
    ) async -> Bool {
        if let result = finishWithoutKeys(text) { return result }
        let source = normalizedSource(text)
        let targetText = target(for: text)
        let previous = typed
        let outcome = await TextInjector.retypeAsync(
            from: typed,
            to: targetText,
            in: access,
            maxBackspaces: maxBackspaces,
            allowShrink: allowShrink
        )
        typed = outcome.resultingText
        typedTarget = typed
        if outcome.completed {
            typedSource = source
            consecutiveRefusals = 0
            appendStalled = false
        } else if typed == previous {
            appendStalled = isFrontmost && maxBackspaces != nil && !allowShrink
        } else {
            typedSource = LiveTypingText.sourcePrefix(source: source, target: targetText, typed: typed)
        }
        return outcome.completed
    }

    /// Backspaces the final update may use: none, unless it only fixes punctuation or case
    /// right at the end of what was typed.
    func finalBackspaceLimit(for text: String, allowShrink: Bool) -> Int? {
        if typed.isEmpty || allowShrink { return nil }
        guard !reanchored else { return 0 }
        return LiveTypingText.finalCorrectionBackspaces(typed: typed, target: target(for: text))
    }

    /// What of `text` hasn't reached the field yet, spaced to follow what was typed.
    func untypedRemainder(of text: String) -> String {
        let remainder = LiveTypingText.untypedRemainder(final: normalizedSource(text), typedSource: typedSource)
        guard !remainder.isEmpty else { return "" }
        return TextInjector.contextualInsertText(remainder, preceding: String((precedingChars + typed).suffix(2)))
    }

    private func finishWithoutKeys(_ text: String) -> Bool? {
        guard !abandoned else { return false }
        guard access.canAutoPaste else { return give(up: !typed.isEmpty) }

        if attached, let field, !isFrontmost {
            return writeField(field, source: normalizedSource(text), target: target(for: text)) ?? false
        }

        guard isFrontmost else { return false }
        guard attachIfNeeded() else { return false }

        let targetText = target(for: text)
        guard targetText != typed else {
            typedSource = normalizedSource(text)
            return true
        }

        if let field, let result = writeField(field, source: normalizedSource(text), target: targetText) {
            return result
        }

        guard focusAllowsKeystrokes() else {
            consecutiveRefusals += 1
            return false
        }
        guard access.unicodeKeystrokesAvailable else {
            keystrokesUnavailable = true
            return false
        }
        keystrokesUnavailable = false
        return nil
    }

    /// Writes through Accessibility. `nil` means keystrokes should take over.
    private func writeField(_ field: AXUIElement, source: String, target targetText: String) -> Bool? {
        let mapped = mapThroughOverride(targetText)
        if mapped == typed {
            recordFieldWrite(target: targetText, written: mapped, source: source)
            return true
        }
        switch replace(in: field, with: mapped) {
        case .done:
            recordFieldWrite(target: targetText, written: mapped, source: source)
            return true
        case .unchanged:
            if typed.isEmpty, isFrontmost {
                fallBackToKeystrokes()
                return nil
            }
            unchangedStreak += 1
            if unchangedStreak >= Self.maxUnchangedRetries, isFrontmost {
                fallBackToKeystrokes()
                return nil
            }
            return false
        case .conflict:
            switch resyncFromField(field, attempted: mapped) {
            case .attemptLanded(let actual):
                fieldOverride = (intended: targetText, actual: actual)
                recordFieldWrite(target: targetText, written: actual, source: source)
                return true
            case .previousIntact:
                let remapped = mapThroughOverride(targetText)
                if remapped == typed {
                    recordFieldWrite(target: targetText, written: remapped, source: source)
                    return true
                }
                if case .done = replace(in: field, with: remapped) {
                    recordFieldWrite(target: targetText, written: remapped, source: source)
                    return true
                }
            case .lost:
                break
            }
            fallBackToKeystrokes()
            return isFrontmost ? nil : false
        }
    }

    private func mapThroughOverride(_ targetText: String) -> String {
        guard let fieldOverride, targetText.hasPrefix(fieldOverride.intended) else { return targetText }
        return fieldOverride.actual + targetText.dropFirst(fieldOverride.intended.count)
    }

    private func recordFieldWrite(target targetText: String, written: String, source: String) {
        if fieldOverride != nil {
            fieldOverride = written == targetText ? nil : (intended: targetText, actual: written)
        }
        typed = written
        typedTarget = targetText
        typedSource = source
        unchangedStreak = 0
        consecutiveRefusals = 0
        appendStalled = false
    }

    private enum Resync {
        /// The write went in, and the field reformatted it.
        case attemptLanded(String)
        /// What was typed before is still there, reformatted; `typed` now matches the field.
        case previousIntact
        case lost
    }

    /// The field doesn't hold exactly what was typed. If it holds it in a normalized form (smart
    /// quotes, autocorrected case, a dropped line break), adopt the field's version instead of stopping.
    private func resyncFromField(_ field: AXUIElement, attempted: String) -> Resync {
        rangeReadsVerified = false
        guard range.location >= 0, let known = fieldLength, let value = access.value(of: field) else { return .lost }
        let length = range.length + value.length - known
        guard length > 0, range.location + length <= value.length else { return .lost }
        let actual = value.substring(with: NSRange(location: range.location, length: length))
        if LiveTypingText.looselyEqual(actual, attempted) {
            range.length = length
            fieldLength = value.length
            placeCaretAfterTypedText(in: field)
            return .attemptLanded(actual)
        }
        guard !typed.isEmpty, LiveTypingText.looselyEqual(actual, typed) else { return .lost }
        fieldOverride = (intended: typedTarget, actual: actual)
        typed = actual
        range.length = length
        fieldLength = value.length
        return .previousIntact
    }

    /// Keeps typing at the caret with keystrokes when field writes stop working.
    private func fallBackToKeystrokes() {
        field = nil
        fieldOverride = nil
        rangeReadsVerified = false
        typedTarget = typed
        unchangedStreak = 0
    }

    /// Keystrokes go to whatever has focus, so they only follow the original field, or another
    /// editable text input in the same window (web and Electron apps re-create the element as you type).
    private func focusAllowsKeystrokes() -> Bool {
        switch access.focusedElement() {
        case .element(let current):
            if let initialFocus, CFEqual(current, initialFocus) {
                refusedSecureField = false
                return true
            }
            if access.isSecure(current) {
                refusedSecureField = true
                return false
            }
            refusedSecureField = false
            guard let initialFocus else { return true }
            if CFEqual(current, initialFocus) || access.isSameField(current, initialFocus) {
                self.initialFocus = current
                return true
            }
            guard access.canTypeInto(current), isInAnchorWindow(current) else { return false }
            self.initialFocus = current
            reanchored = true
            return true
        case .nothing, .unknown:
            guard let initialFocus else { return true }
            return access.isFocused(initialFocus)
        }
    }

    private func isInAnchorWindow(_ element: AXUIElement) -> Bool {
        guard let anchorWindow else { return true }
        guard let window = access.window(of: element) else { return false }
        return CFEqual(window, anchorWindow)
    }

    private var isFrontmost: Bool { access.isFrontmost }

    private func give(up: Bool) -> Bool {
        if up { abandoned = true }
        return false
    }

    private enum Replacement { case done, unchanged, conflict }

    private func readSlice(of field: AXUIElement, _ slice: NSRange, fullValue: NSString?) -> String? {
        if slice.length == 0 { return "" }
        if let fullValue {
            guard NSMaxRange(slice) <= fullValue.length else { return nil }
            return fullValue.substring(with: slice)
        }
        return access.string(in: field, range: CFRange(location: slice.location, length: slice.length))
    }

    private func replace(in field: AXUIElement, with text: String) -> Replacement {
        let result = write(text, over: field)
        // A refused write can leave part of our text selected, and a keystroke Delete would take
        // all of it at once. With nothing typed yet, the selection is the user's and typing replaces it.
        if result == .unchanged, !typed.isEmpty { placeCaretAfterTypedText(in: field) }
        return result
    }

    /// Replaces our range in the field and checks it took. When the field reports its length
    /// reliably, only the affected range is read back instead of the whole value.
    private func write(_ text: String, over field: AXUIElement) -> Replacement {
        guard range.location >= 0, range.length >= 0 else { return .conflict }
        let ours = NSRange(location: range.location, length: range.length)
        var fullBefore: NSString?
        let beforeLength: Int
        if rangeReadsVerified, let count = access.characterCount(of: field) {
            beforeLength = count
        } else {
            guard let before = access.value(of: field) else { return .conflict }
            fullBefore = before
            beforeLength = before.length
        }
        guard NSMaxRange(ours) <= beforeLength,
              let current = readSlice(of: field, ours, fullValue: fullBefore) else { return .conflict }
        if !typed.isEmpty, current != typed { return .conflict }

        let edit = TextInjector.fieldEdit(from: typed, to: text, selection: range)
        let target = edit.range
        let selection = access.selectedRange(of: field)
        if selection?.location != target.location || selection?.length != target.length {
            guard access.select(target, in: field) else { return .unchanged }
        }
        guard access.replaceSelection(with: edit.insertion, in: field) else { return .unchanged }

        let inserted = NSRange(location: range.location, length: (text as NSString).length)
        var fullAfter: NSString?
        let afterLength: Int
        if fullBefore == nil, let count = access.characterCount(of: field) {
            afterLength = count
        } else {
            guard let after = access.value(of: field) else { return .conflict }
            fullAfter = after
            afterLength = after.length
        }
        if afterLength == beforeLength - ours.length + inserted.length,
           NSMaxRange(inserted) <= afterLength,
           readSlice(of: field, inserted, fullValue: fullAfter) == text {
            range.length = inserted.length
            fieldLength = afterLength
            placeCaretAfterTypedText(in: field)
            return .done
        }
        if let fullBefore, let fullAfter {
            return fullAfter.isEqual(to: fullBefore as String) ? .unchanged : .conflict
        }
        let unchanged = afterLength == beforeLength && readSlice(of: field, ours, fullValue: fullAfter) == current
        return unchanged ? .unchanged : .conflict
    }

    /// Leaves the caret right after the dictated text. Some apps keep it where the write started,
    /// or where a kept suffix begins, so after a final "." it would sit one character back.
    private func placeCaretAfterTypedText(in field: AXUIElement) {
        let end = range.location + range.length
        if let caret = access.selectedRange(of: field), caret.location == end, caret.length == 0 { return }
        _ = access.select(CFRange(location: end, length: 0), in: field)
    }
}

extension LiveTyper {
    struct EditAnchor {
        let prefix: Int
        let suffix: Int
        let length: Int
    }

    func editAnchor() -> EditAnchor? {
        guard !typed.isEmpty, range.location >= 0, range.length >= 0, let field, let text = access.value(of: field),
              range.location + range.length <= text.length,
              text.substring(with: NSRange(location: range.location, length: range.length)) == typed else { return nil }
        return .init(prefix: text.substring(to: range.location).hashValue,
                     suffix: text.substring(from: range.location + range.length).hashValue, length: text.length)
    }

    func correction(since anchor: EditAnchor) -> String? {
        guard !abandoned, range.location >= 0, range.length >= 0, let field, let text = access.value(of: field) else { return nil }
        let size = range.length + text.length - anchor.length
        guard size > 0, range.location + size <= text.length,
              text.substring(to: range.location).hashValue == anchor.prefix,
              text.substring(from: range.location + size).hashValue == anchor.suffix else { return nil }
        let edited = text.substring(with: NSRange(location: range.location, length: size))
        return edited == typed ? nil : edited
    }
}
