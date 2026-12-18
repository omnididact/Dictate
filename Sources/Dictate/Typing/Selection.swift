import AppKit

@MainActor
struct TextSelectionSnapshot {
    let pid: pid_t
    let element: AXUIElement
    let range: CFRange
    let text: String

    static func capture(in application: NSRunningApplication) -> Self? {
        let pid = application.processIdentifier
        guard TextInjector.isAccessibilityGranted, !application.isTerminated,
              let element = LiveTyper.focusedElement(in: pid) else { return nil }
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard subrole as? String != kAXSecureTextFieldSubrole,
              let range = LiveTyper.selectedRange(of: element), range.length > 0 else { return nil }
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let text = selected as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Self(pid: pid, element: element, range: range, text: text)
    }

    var entry: TranscriptionEntry {
        TranscriptionEntry(text: text, audioDuration: 0, inferenceDuration: 0)
    }

    func replaceNatively(with replacement: String) -> Bool {
        guard isCurrent, LiveTyper.editableField(element) != nil else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString,
                                             replacement as CFString) == .success
    }

    var isCurrent: Bool {
        guard let app = TextInjector.frontmostExternalApplication, app.processIdentifier == pid,
              let now = Self.capture(in: app) else { return false }
        return CFEqual(element, now.element) && now.range.location == range.location &&
            now.range.length == range.length && now.text == text
    }
}

struct VocabularyLearner {
    private var pending: [String: String] = [:]

    mutating func observe(original: String, edited: String) -> DictionaryEntry? {
        var a = original.split(whereSeparator: \.isWhitespace)[...]
        var b = edited.split(whereSeparator: \.isWhitespace)[...]
        while let first = a.first, first == b.first { a = a.dropFirst(); b = b.dropFirst() }
        while let last = a.last, last == b.last { a = a.dropLast(); b = b.dropLast() }
        guard (1...3).contains(a.count), (1...3).contains(b.count) else { return nil }
        let punctuation = CharacterSet(charactersIn: ".,!?:;\"“”")
        let heard = a.joined(separator: " ").trimmingCharacters(in: punctuation)
        let replacement = b.joined(separator: " ").trimmingCharacters(in: punctuation)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._+-#'’"))
        guard heard != replacement, [heard, replacement].allSatisfy({
            (2...40).contains($0.count) && $0.contains(where: \.isLetter) &&
            $0.unicodeScalars.allSatisfy(allowed.contains)
        }) else { return nil }
        let key = heard.lowercased()
        if pending[key] == replacement {
            pending.removeValue(forKey: key)
            return DictionaryEntry(heardAs: heard, spelling: replacement)
        }
        if pending.count >= 64 { pending.removeAll() }
        pending[key] = replacement
        return nil
    }
}
