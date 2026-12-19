import AppKit
import ApplicationServices
import Foundation

struct InputFieldCandidate: Equatable, Sendable {
    let id: Int
    let role: String
    let subrole: String
    let frame: CGRect
    let placeholder: String
    let description: String
    let title: String
    let identifier: String
    let isEditable: Bool
    let isSecure: Bool
    let isFocusable: Bool
    let inToolbar: Bool
    let inWebArea: Bool

    init(
        id: Int,
        role: String,
        subrole: String,
        frame: CGRect,
        placeholder: String,
        description: String,
        title: String,
        identifier: String,
        isEditable: Bool,
        isSecure: Bool,
        isFocusable: Bool,
        inToolbar: Bool,
        inWebArea: Bool = false
    ) {
        self.id = id
        self.role = role
        self.subrole = subrole
        self.frame = frame
        self.placeholder = placeholder
        self.description = description
        self.title = title
        self.identifier = identifier
        self.isEditable = isEditable
        self.isSecure = isSecure
        self.isFocusable = isFocusable
        self.inToolbar = inToolbar
        self.inWebArea = inWebArea
    }

    var combinedLabels: String {
        [placeholder, description, title, identifier]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    var displayLabel: String {
        for raw in [placeholder, description, title] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed.count <= 22 ? trimmed : String(trimmed.prefix(21)) + "…"
            }
        }
        return role == "AXTextArea" ? "Text area" : "Text field"
    }
}

enum InputFieldDecision: Equatable, Sendable {
    case select(Int)
    case ambiguous([Int])
    case none
}

enum InputFieldFocusResult: Equatable {
    case alreadyFocused
    case focused(AXUIElement)
    case ambiguous
    case none

    static func == (lhs: InputFieldFocusResult, rhs: InputFieldFocusResult) -> Bool {
        switch (lhs, rhs) {
        case (.alreadyFocused, .alreadyFocused), (.ambiguous, .ambiguous), (.none, .none):
            return true
        case (.focused(let a), .focused(let b)):
            return CFEqual(a, b)
        default:
            return false
        }
    }
}

@MainActor
enum InputFieldResolver {
    private static let virtualizedCollectionRoles: Set<String> = ["AXTable", "AXOutline", "AXList", "AXBrowser"]
    private static let textRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"]
    private static let skippedSubtreeRoles: Set<String> = [
        "AXMenuBar", "AXMenu", "AXMenuItem", "AXMenuBarItem",
        "AXScrollBar", "AXImage", "AXStaticText", "AXLink",
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXDisclosureTriangle", "AXBusyIndicator", "AXProgressIndicator",
        "AXValueIndicator", "AXRuler", "AXSlider", "AXColorWell",
        "AXIncrementor", "AXHelpTag", "AXGrowArea"
    ]

    private static let directKeyboardBundles: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "dev.warp.warp-stable",
        "co.zeit.hyper",
        "com.raphaelamorim.rio",
        "com.cmuxterm.app"
    ]

    private static let addressBarKeywords = [
        "address and search", "address bar", "smart search field",
        "type a url", "search or enter website", "enter url", "omnibox",
        "url bar", "location bar"
    ]

    private static let searchKeywords = [
        "search", "filter", "find", "jump to", "quick open", "go to"
    ]

    private static let composerKeywords = [
        "message", "ask", "reply", "prompt", "comment", "write", "chat",
        "compose", "post", "note", "type here", "say something", "what's on your mind"
    ]

    private static let passwordKeywords = [
        "password", "passcode", "pin code", "secret key", "api key"
    ]

    private static let numericKeywords = [
        "port", "width", "height", "zoom", "opacity", "font size", "percentage"
    ]

    private struct MemoryKey: Hashable {
        let pid: pid_t
        let windowTitle: String
    }

    private struct RememberedField {
        let element: AXUIElement
        let timestamp: ContinuousClock.Instant
    }

    private static var recentFields: [MemoryKey: RememberedField] = [:]
    private static let memoryTTL: Duration = .seconds(300)
    private static var messagingTimeoutConfigured = false
    private static var accessibilityEnabledPIDs: Set<pid_t> = []

    private static let chromiumBundles: Set<String> = [
        "com.google.chrome", "com.google.chrome.canary", "com.google.chrome.beta", "com.google.chrome.dev",
        "org.chromium.chromium", "com.brave.browser", "com.microsoft.edgemac", "com.vivaldi.vivaldi",
        "company.thebrowser.browser", "com.operasoftware.opera"
    ]

    /// Caps every Accessibility call at 0.25 s (the default is 6 s), so an app that stops
    /// responding can't freeze Dictate's main thread.
    static func configureMessagingTimeout() {
        guard !messagingTimeoutConfigured else { return }
        messagingTimeoutConfigured = true
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
    }

    /// Asks Electron (AXManualAccessibility) and Chromium browsers (AXEnhancedUserInterface)
    /// to build their accessibility tree, once per process.
    static func enableAccessibility(for pid: pid_t, bundleIdentifier: String?) {
        configureMessagingTimeout()
        guard TextInjector.isAccessibilityGranted, !accessibilityEnabledPIDs.contains(pid) else { return }
        accessibilityEnabledPIDs.insert(pid)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if let id = bundleIdentifier?.lowercased(), chromiumBundles.contains(id) {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    enum FocusedElementQuery {
        case element(AXUIElement)
        /// The app reported that nothing has keyboard focus.
        case nothing
        /// The app didn't answer (busy, timed out, tree not built yet); try again later.
        case unknown
    }

    static func queryFocusedElement(in pid: pid_t) -> FocusedElementQuery {
        var focused: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute as CFString, &focused
        )
        switch status {
        case .success:
            guard let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .nothing }
            return .element(focused as! AXUIElement)
        case .noValue, .attributeUnsupported:
            return .nothing
        default:
            return .unknown
        }
    }

    static func window(of element: AXUIElement) -> AXUIElement? {
        elementAttribute(element, kAXWindowAttribute)
    }

    /// Whether keystrokes may follow focus to `element`: an editable, non-secure text input.
    static func canTypeInto(_ element: AXUIElement) -> Bool {
        isAlreadyTextInput(element) && !isSecureElement(element)
    }

    static func isDirectKeyboardApp(bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return directKeyboardBundles.contains(id)
    }

    static func rememberFocusedElement(_ element: AXUIElement, in pid: pid_t) {
        guard canTypeInto(element) else { return }
        let app = AXUIElementCreateApplication(pid)
        let title = activeWindow(of: app).flatMap { stringAttribute($0, kAXTitleAttribute) } ?? ""
        let key = MemoryKey(pid: pid, windowTitle: title)
        if recentFields.count >= 24 {
            let now = ContinuousClock.now
            recentFields = recentFields.filter { $0.value.timestamp.duration(to: now) < memoryTTL }
        }
        recentFields[key] = RememberedField(element: element, timestamp: .now)
    }

    static func clearMemory() {
        recentFields.removeAll()
    }

    static func resolveAndFocus(in pid: pid_t) -> InputFieldFocusResult {
        guard TextInjector.isAccessibilityGranted else { return .none }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)

        switch queryFocusedElement(in: pid) {
        case .element(let focused):
            if isSecureElement(focused) { return .none }
            if isAlreadyTextInput(focused) {
                rememberFocusedElement(focused, in: pid)
                return .alreadyFocused
            }
        case .unknown:
            // Without knowing what has focus, picking a field could steal focus into a search box.
            return .none
        case .nothing:
            break
        }

        guard let window = activeWindow(of: app) else { return .none }
        let windowTitle = stringAttribute(window, kAXTitleAttribute) ?? ""
        let scope = activeSheet(in: window) ?? window
        guard let windowFrame = frame(of: scope), windowFrame.width > 0, windowFrame.height > 0 else {
            return .none
        }

        let collected = collectCandidates(in: scope, windowFrame: windowFrame)
        let decision = resolve(candidates: collected.map(\.candidate), windowFrame: windowFrame)

        switch decision {
        case .select(let id):
            guard let target = collected.first(where: { $0.candidate.id == id })?.element else {
                return .none
            }
            if focusElement(target) {
                rememberFocusedElement(target, in: pid)
                return .focused(target)
            }
            return .none

        case .ambiguous(let competingIDs):
            let competing = competingIDs.compactMap { id in
                collected.first(where: { $0.candidate.id == id })
            }
            let key = MemoryKey(pid: pid, windowTitle: windowTitle)
            if let remembered = recentFields[key],
               remembered.timestamp.duration(to: .now) < memoryTTL,
               let match = competing.first(where: { CFEqual($0.element, remembered.element) }) {
                if focusElement(match.element) {
                    rememberFocusedElement(match.element, in: pid)
                    return .focused(match.element)
                }
            }
            return .ambiguous

        case .none:
            return .none
        }
    }

    static func focusAndVerify(_ element: AXUIElement, in pid: pid_t) async -> Bool {
        if isElementFocused(element, in: pid) {
            rememberFocusedElement(element, in: pid)
            return true
        }
        guard focusElement(element) else { return false }
        let settled = await verifyFocusSettled(element, in: pid)
        if settled { rememberFocusedElement(element, in: pid) }
        return settled
    }

    static func isElementFocused(_ element: AXUIElement, in pid: pid_t) -> Bool {
        if boolAttribute(element, kAXFocusedAttribute) == true { return true }
        if let focused = LiveTyper.focusedElement(in: pid), isSameLogicalField(focused, element) { return true }
        return false
    }

    static func isSameLogicalField(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (nil, _), (_, nil): return false
        case let (lhs?, rhs?):
            if CFEqual(lhs, rhs) { return true }
            let containerA = editableContainer(of: lhs)
            let containerB = editableContainer(of: rhs)
            if CFEqual(containerA, containerB) { return true }
            if let idA = stringAttribute(containerA, "AXDOMIdentifier"), !idA.isEmpty,
               let idB = stringAttribute(containerB, "AXDOMIdentifier"), idA == idB {
                return true
            }
            if isAncestor(containerA, of: containerB, maxDepth: 8) || isAncestor(containerB, of: containerA, maxDepth: 8) {
                return true
            }
            if let frameA = frame(of: containerA), let frameB = frame(of: containerB) {
                return framesRepresentSameField(frameA, frameB)
            }
            return false
        }
    }

    private static func editableContainer(of element: AXUIElement) -> AXUIElement {
        var outermost = element
        var current = element
        for _ in 0..<12 {
            guard let parent = elementAttribute(current, kAXParentAttribute) else { break }
            let role = stringAttribute(parent, kAXRoleAttribute) ?? ""
            if role == "AXWindow" || role == "AXWebArea" || role == "AXApplication" {
                break
            }
            if textRoles.contains(role)
                || boolAttribute(parent, "AXEditable") == true
                || isAttributeSettable(parent, kAXSelectedTextAttribute) {
                outermost = parent
            }
            if role == "AXScrollArea" {
                break
            }
            current = parent
        }
        return outermost
    }

    static func framesRepresentSameField(_ a: CGRect, _ b: CGRect) -> Bool {
        guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
        let intersection = a.intersection(b)
        guard !intersection.isNull else { return false }
        let sameHorizontalBand = abs(a.minX - b.minX) <= 28
            && abs(a.width - b.width) <= 56
            && intersection.width >= min(a.width, b.width) * 0.65
        guard sameHorizontalBand else { return false }
        let anchoredBottom = abs(a.maxY - b.maxY) <= 24
        let anchoredTop = abs(a.minY - b.minY) <= 24
        return anchoredBottom || anchoredTop || intersection.height >= min(a.height, b.height) * 0.35
    }

    private static func isAncestor(_ ancestor: AXUIElement, of descendant: AXUIElement, maxDepth: Int) -> Bool {
        var current: AXUIElement? = descendant
        for _ in 0..<maxDepth {
            guard let node = current, let parent = elementAttribute(node, kAXParentAttribute) else { return false }
            if CFEqual(parent, ancestor) { return true }
            current = parent
        }
        return false
    }

    static func appKitRect(fromAX axRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: axRect.origin.x,
            y: primaryScreenHeight - axRect.origin.y - axRect.size.height,
            width: axRect.size.width,
            height: axRect.size.height
        )
    }

    static func avoidanceRect(for element: AXUIElement, in pid: pid_t) -> CGRect? {
        guard TextInjector.isAccessibilityGranted else { return nil }
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height ?? 0
        guard primaryHeight > 0 else { return nil }

        let target = LiveTyper.focusedElement(in: pid) ?? element
        guard let axFieldFrame = frame(of: target), axFieldFrame.width > 0, axFieldFrame.height > 0 else {
            return nil
        }
        let fieldRect = appKitRect(fromAX: axFieldFrame, primaryScreenHeight: primaryHeight)

        if fieldRect.height > 180, let axCaret = caretBounds(of: target), axCaret.height > 0 {
            let caretRect = appKitRect(fromAX: axCaret, primaryScreenHeight: primaryHeight)
            if caretRect.intersects(fieldRect.insetBy(dx: -20, dy: -20)) {
                return CGRect(
                    x: fieldRect.minX,
                    y: caretRect.minY - 24,
                    width: fieldRect.width,
                    height: caretRect.height + 48
                )
            }
        }
        return fieldRect
    }

    private static func caretBounds(of element: AXUIElement) -> CGRect? {
        guard var range = LiveTyper.selectedRange(of: element) else { return nil }
        if range.length == 0, range.location > 0 {
            range = CFRange(location: range.location - 1, length: 1)
        }
        guard let rangeValue = AXValueCreate(.cfRange, &range) else { return nil }
        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeValue,
            &boundsRef
        ) == .success,
              let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(boundsRef as! AXValue, .cgRect, &rect) ? rect : nil
    }

    static func isSecureElement(_ element: AXUIElement) -> Bool {
        let subrole = stringAttribute(element, kAXSubroleAttribute) ?? ""
        if subrole == kAXSecureTextFieldSubrole { return true }
        let labels = combinedElementLabels(element)
        return passwordKeywords.contains { labels.contains($0) }
    }

    static func isAddressBarElement(_ element: AXUIElement) -> Bool {
        let labels = combinedElementLabels(element)
        return addressBarKeywords.contains { labels.contains($0) }
    }

    static func fieldLabel(for element: AXUIElement) -> String? {
        for attr in [kAXPlaceholderValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute] {
            if let raw = stringAttribute(element, attr)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                let firstLine = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? raw
                let cleaned = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    return cleaned.count <= 20 ? cleaned : String(cleaned.prefix(19)) + "…"
                }
            }
        }
        return nil
    }

    static func hasOnScreenWindow(pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else { return false }
        return list.contains { info in
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid else { return false }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            return layer == 0
        }
    }

    private static func combinedElementLabels(_ element: AXUIElement) -> String {
        [
            stringAttribute(element, kAXPlaceholderValueAttribute) ?? "",
            stringAttribute(element, kAXDescriptionAttribute) ?? "",
            stringAttribute(element, kAXTitleAttribute) ?? "",
            stringAttribute(element, kAXIdentifierAttribute) ?? ""
        ]
        .filter { !$0.isEmpty }
        .joined(separator: " ")
        .lowercased()
    }

    static func verifyFocusSettled(_ element: AXUIElement, in pid: pid_t) async -> Bool {
        for attempt in 0..<6 {
            if isElementOrTextInputFocused(element, in: pid) { return true }
            if attempt == 2 {
                _ = pressIfSupported(element)
            }
            try? await Task.sleep(for: .milliseconds(20))
            if Task.isCancelled { return false }
        }
        return isElementOrTextInputFocused(element, in: pid)
    }

    static func isElementOrTextInputFocused(_ element: AXUIElement, in pid: pid_t) -> Bool {
        if boolAttribute(element, kAXFocusedAttribute) == true { return true }
        if let focused = LiveTyper.focusedElement(in: pid) {
            if CFEqual(focused, element) || isAlreadyTextInput(focused) { return true }
        }
        return false
    }

    static func isAlreadyTextInput(_ element: AXUIElement) -> Bool {
        let role = stringAttribute(element, kAXRoleAttribute) ?? ""
        let subrole = stringAttribute(element, kAXSubroleAttribute) ?? ""
        if subrole == kAXSecureTextFieldSubrole || subrole == "AXSearchField" { return true }
        if textRoles.contains(role) {
            if boolAttribute(element, "AXEditable") == false { return false }
            return boolAttribute(element, kAXEnabledAttribute) != false
        }
        if boolAttribute(element, "AXEditable") == true { return true }
        if isAttributeSettable(element, kAXSelectedTextAttribute) { return true }
        return false
    }

    static func hasAcceptingInputOrTerminal(in pid: pid_t) -> Bool {
        if isDirectKeyboardApp(bundleIdentifier: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier) { return true }
        if let focused = LiveTyper.focusedElement(in: pid), isAlreadyTextInput(focused) { return true }
        return false
    }

    private enum Bucket {
        case chrome
        case composer
        case field
    }

    static func resolve(candidates: [InputFieldCandidate], windowFrame: CGRect) -> InputFieldDecision {
        let visible = candidates.filter { isVisibleCandidate($0, in: windowFrame) }
        guard !visible.isEmpty else { return .none }

        let hasSecure = visible.contains { isSecureField($0) }
        let eligible = visible.filter { !$0.isSecure && !isSecureField($0) && $0.isEditable && $0.isFocusable }
        guard !eligible.isEmpty else { return .none }

        if !hasSecure, windowFrame.height <= 170, eligible.count == 1,
           eligible[0].frame.width >= windowFrame.width * 0.5 {
            return .select(eligible[0].id)
        }

        var composers: [InputFieldCandidate] = []
        var fields: [InputFieldCandidate] = []

        for candidate in eligible {
            switch classify(candidate, windowFrame: windowFrame) {
            case .chrome:
                break
            case .composer:
                composers.append(candidate)
            case .field:
                fields.append(candidate)
            }
        }

        if hasSecure {
            return (composers.count + fields.count) > 0 ? .ambiguous([]) : .none
        }

        if composers.count > 1 {
            return .ambiguous(composers.map(\.id))
        }

        if let soleComposer = composers.first {
            return fields.isEmpty ? .select(soleComposer.id) : .ambiguous(([soleComposer] + fields).map(\.id))
        }

        if fields.count > 1 {
            return .ambiguous(fields.map(\.id))
        }
        if let soleField = fields.first, isProminentStandaloneField(soleField) {
            return .select(soleField.id)
        }
        return .none
    }

    private static func isVisibleCandidate(_ candidate: InputFieldCandidate, in windowFrame: CGRect) -> Bool {
        guard candidate.frame.width >= 48, candidate.frame.height >= 16 else { return false }
        let intersection = candidate.frame.intersection(windowFrame)
        return !intersection.isNull && intersection.width >= 32 && intersection.height >= 12
    }

    private static func isSecureField(_ candidate: InputFieldCandidate) -> Bool {
        if candidate.isSecure || candidate.subrole == kAXSecureTextFieldSubrole { return true }
        let labels = candidate.combinedLabels
        return passwordKeywords.contains { labels.contains($0) }
    }

    private static func classify(_ candidate: InputFieldCandidate, windowFrame: CGRect) -> Bucket {
        let labels = candidate.combinedLabels

        if addressBarKeywords.contains(where: { labels.contains($0) }) {
            return .chrome
        }

        if candidate.inToolbar {
            return .chrome
        }

        let isSearch = candidate.role == "AXSearchField"
            || candidate.subrole == "AXSearchField"
            || (candidate.role != "AXTextArea" && isSearchOrFilterLabel(labels))
        if isSearch {
            if candidate.inWebArea && candidate.frame.width >= 280 {
                return .field
            }
            return .chrome
        }

        if candidate.role == "AXComboBox" && candidate.frame.height <= 34 && candidate.frame.width < 260 {
            return .chrome
        }

        if candidate.role == "AXTextArea" && candidate.frame.width >= 160 && candidate.frame.height >= 28 {
            return .composer
        }
        if candidate.role == "AXTextField",
           candidate.frame.width >= 160,
           composerKeywords.contains(where: { labels.contains($0) }) {
            return .composer
        }

        return .field
    }

    private static func isSearchOrFilterLabel(_ labels: String) -> Bool {
        guard !labels.isEmpty else { return false }
        for keyword in searchKeywords {
            if labels == keyword || labels.hasPrefix("\(keyword) ") || labels.contains(" \(keyword) ") || labels.hasSuffix(" \(keyword)") {
                return true
            }
        }
        return false
    }

    private static func isProminentStandaloneField(_ candidate: InputFieldCandidate) -> Bool {
        guard candidate.frame.width >= 120 else { return false }
        let labels = candidate.combinedLabels
        if numericKeywords.contains(where: { labels.contains($0) }) { return false }
        return true
    }

    private struct CollectedElement {
        let candidate: InputFieldCandidate
        let element: AXUIElement
    }

    private static func collectCandidates(in root: AXUIElement, windowFrame: CGRect) -> [CollectedElement] {
        var results: [CollectedElement] = []
        var stack: [(element: AXUIElement, depth: Int, inToolbar: Bool, inWebArea: Bool)] = [(root, 0, false, false)]
        var visited = 0
        var nextID = 0
        let deadline = ContinuousClock.now + .milliseconds(45)

        while let current = stack.popLast(), visited < 2_500 {
            visited += 1
            if visited & 63 == 0, ContinuousClock.now >= deadline { break }

            let role = stringAttribute(current.element, kAXRoleAttribute) ?? ""
            if current.depth > 0, skippedSubtreeRoles.contains(role) { continue }

            let inToolbar = current.inToolbar || role == "AXToolbar"
            let inWebArea = current.inWebArea || role == "AXWebArea"
            let subrole = stringAttribute(current.element, kAXSubroleAttribute) ?? ""

            if textRoles.contains(role) || subrole == "AXSearchField" || subrole == kAXSecureTextFieldSubrole {
                let enabled = boolAttribute(current.element, kAXEnabledAttribute) != false
                if enabled, let elFrame = frame(of: current.element) {
                    let explicitEditable = boolAttribute(current.element, "AXEditable")
                    let isEditable = explicitEditable ?? (
                        isAttributeSettable(current.element, kAXSelectedTextAttribute) ||
                        isAttributeSettable(current.element, kAXValueAttribute)
                    )
                    let isFocusable = isAttributeSettable(current.element, kAXFocusedAttribute)
                    let candidate = InputFieldCandidate(
                        id: nextID,
                        role: role,
                        subrole: subrole,
                        frame: elFrame,
                        placeholder: stringAttribute(current.element, kAXPlaceholderValueAttribute) ?? "",
                        description: stringAttribute(current.element, kAXDescriptionAttribute) ?? "",
                        title: stringAttribute(current.element, kAXTitleAttribute) ?? "",
                        identifier: stringAttribute(current.element, kAXIdentifierAttribute) ?? "",
                        isEditable: isEditable,
                        isSecure: subrole == kAXSecureTextFieldSubrole,
                        isFocusable: isFocusable,
                        inToolbar: inToolbar,
                        inWebArea: inWebArea
                    )
                    results.append(CollectedElement(candidate: candidate, element: current.element))
                    nextID += 1
                }
                continue
            }

            if current.depth < 55, let kids = children(of: current.element, role: role) {
                for child in kids.reversed() {
                    stack.append((child, current.depth + 1, inToolbar, inWebArea))
                }
            }
        }
        return results
    }

    private static func focusElement(_ element: AXUIElement) -> Bool {
        if AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
            return true
        }
        return pressIfSupported(element)
    }

    private static func pressIfSupported(_ element: AXUIElement) -> Bool {
        var actionsRef: CFArray?
        if AXUIElementCopyActionNames(element, &actionsRef) == .success,
           let actions = actionsRef as? [String],
           actions.contains(kAXPressAction as String) {
            return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        }
        return false
    }

    private static func activeWindow(of app: AXUIElement) -> AXUIElement? {
        elementAttribute(app, kAXFocusedWindowAttribute) ?? elementAttribute(app, kAXMainWindowAttribute)
    }

    private static func activeSheet(in window: AXUIElement) -> AXUIElement? {
        guard let kids = children(of: window, role: "AXWindow") else { return nil }
        return kids.first { stringAttribute($0, kAXRoleAttribute) == "AXSheet" }
    }

    private static func children(of element: AXUIElement, role: String) -> [AXUIElement]? {
        var value: CFTypeRef?
        if virtualizedCollectionRoles.contains(role),
           AXUIElementCopyAttributeValue(element, kAXVisibleChildrenAttribute as CFString, &value) == .success,
           let visible = value as? [AXUIElement], !visible.isEmpty {
            return visible
        }
        value = nil
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else {
            return nil
        }
        return value as? [AXUIElement]
    }

    private static func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func boolAttribute(_ element: AXUIElement, _ name: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private static func isAttributeSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
}
