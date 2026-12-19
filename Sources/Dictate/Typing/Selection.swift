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

    /// Ordinary words whose edits are usually a change of mind or grammar, never a misheard name.
    private static let commonWords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "so", "to", "too", "two", "of", "in", "on", "at", "for", "with",
        "by", "from", "as", "is", "are", "was", "were", "be", "been", "it", "its", "it's", "this", "that",
        "these", "those", "i", "me", "my", "we", "our", "you", "your", "you're", "he", "him", "his", "she",
        "her", "they", "them", "their", "there", "they're", "then", "than", "here", "hear", "no", "know",
        "not", "yes", "yeah", "ok", "okay", "will", "would", "can", "could", "should", "do", "does", "did",
        "have", "has", "had", "where", "wear", "whether", "weather", "affect", "effect", "accept",
        "except", "right", "write", "one", "won", "four", "a lot",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
        "november", "december", "today", "tomorrow", "yesterday"
    ]

    mutating func observe(original: String, edited: String) -> DictionaryEntry? {
        let originalWords = original.split(whereSeparator: \.isWhitespace)
        var a = originalWords[...]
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
        let sentenceInitial = a.startIndex == originalWords.startIndex
            || originalWords[a.startIndex - 1].last.map { ".?!".contains($0) } == true
        guard Self.looksMisheard(heard, as: replacement, sentenceInitial: sentenceInitial) else { return nil }
        let key = heard.lowercased()
        if pending[key] == replacement {
            pending.removeValue(forKey: key)
            return DictionaryEntry(heardAs: heard, spelling: replacement)
        }
        if pending.count >= 64 { pending.removeAll() }
        pending[key] = replacement
        return nil
    }

    /// True when an edit looks like fixing a misrecognised word (similar spelling, a joined compound,
    /// or the casing of a name) rather than rewording.
    private static func looksMisheard(_ heard: String, as replacement: String, sentenceInitial: Bool) -> Bool {
        let heardLower = heard.lowercased(), replacementLower = replacement.lowercased()
        let heardWords = heardLower.split(separator: " ").map(String.init)
        let replacementWords = replacementLower.split(separator: " ").map(String.init)
        guard !commonWords.contains(heardLower), !commonWords.contains(replacementLower) else { return false }
        if heardLower == replacementLower {
            return !sentenceInitial && heardWords.count == replacementWords.count
                && !heardWords.contains(where: commonWords.contains)
        }
        let squash = { (text: String) in String(text.filter { $0.isLetter || $0.isNumber }) }
        let heardLetters = squash(heardLower), replacementLetters = squash(replacementLower)
        if heardLetters == replacementLetters {
            return heardLower.filter { !$0.isWhitespace && $0 != "-" } == replacementLower.filter { !$0.isWhitespace && $0 != "-" }
        }
        if Set(heardWords).isSubset(of: replacementWords) || Set(replacementWords).isSubset(of: heardWords) {
            return false
        }
        let longest = max(heardLetters.count, replacementLetters.count)
        return editDistance(Array(heardLetters), Array(replacementLetters)) * 3 <= longest
    }

    private static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() {
                let substitution = diagonal + (x == y ? 0 : 1)
                diagonal = row[j + 1]
                row[j + 1] = min(substitution, row[j] + 1, diagonal + 1)
            }
        }
        return row[b.count]
    }
}
