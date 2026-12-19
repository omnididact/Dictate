import Foundation

/// Text bookkeeping for live typing that needs no Accessibility or event APIs.
enum LiveTypingText {
    /// Folds smart quotes, dashes, case and whitespace, so a field's autocorrected copy
    /// of what was typed still matches it.
    static func loosened(_ text: String) -> String {
        var out = ""
        for character in text {
            if character.isWhitespace { continue }
            out.append(loosenedCharacter(character))
        }
        return out
    }

    static func looselyEqual(_ a: String, _ b: String) -> Bool {
        loosened(a) == loosened(b)
    }

    /// Character-for-character match that tolerates smart quotes, dashes and case, but not
    /// added or missing characters: used before deleting typed text, where the count must be exact.
    static func sameTypedText(_ field: String, _ typed: String) -> Bool {
        let a = Array(field)
        let b = Array(typed)
        guard a.count == b.count else { return false }
        for (x, y) in zip(a, b) where x != y {
            if x.isWhitespace && y.isWhitespace { continue }
            guard loosenedCharacter(x) == loosenedCharacter(y) else { return false }
        }
        return true
    }

    private static func loosenedCharacter(_ character: Character) -> String {
        switch character {
        case "‘", "’", "‚", "‛", "′": return "'"
        case "“", "”", "„", "‟", "″": return "\""
        case "–", "—", "‒", "―", "−": return "-"
        case "…": return "..."
        default: return character.lowercased()
        }
    }

    /// Terminals run a command on Return, so live typing there turns line breaks into spaces.
    static func flattenNewlines(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        let leading = text.prefix(while: { $0.isWhitespace && !$0.isNewline })
        let pieces = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return String(leading) + pieces.joined(separator: " ")
    }

    /// The part of `source` that `typed` already covers. `target` is what `source` was turned into
    /// before typing (a leading space, a lowercased first letter), and `typed` is what reached the field.
    static func sourcePrefix(source: String, target: String, typed: String) -> String {
        if typed == target { return source }
        let offset = max(0, target.count - source.count)
        let common = commonPrefixCount(typed, target)
        return String(source.prefix(max(0, common - offset)))
    }

    /// How many characters at the start of `text` `typed` accounts for, ignoring whitespace,
    /// case, smart quotes and dashes. `complete` is false when `typed` stops matching early.
    static func consumedLength(of text: String, by typed: String) -> (count: Int, complete: Bool) {
        let a = Array(text)
        let b = Array(typed)
        var i = 0
        var j = 0
        var consumed = 0
        while true {
            while j < b.count, b[j].isWhitespace { j += 1 }
            if j == b.count { return (consumed, true) }
            while i < a.count, a[i].isWhitespace { i += 1 }
            guard i < a.count, loosenedCharacter(a[i]) == loosenedCharacter(b[j]) else { return (consumed, false) }
            i += 1
            j += 1
            consumed = i
        }
    }

    /// The committed text that a live typer has put into its field, so the next field only
    /// gets what follows. `segment` is the part of `fullText` the typer was given.
    static func handoffPrefix(fullText: String, segment: String, typedSource: String) -> String? {
        guard !typedSource.isEmpty, !segment.isEmpty else { return nil }
        let consumed = consumedLength(of: segment, by: typedSource).count
        guard consumed > 0 else { return nil }
        guard let range = fullText.range(of: segment, options: .backwards) else { return nil }
        let end = fullText.index(range.lowerBound, offsetBy: consumed)
        return String(fullText[..<end])
    }

    /// What of `final` still has to reach the field after `typedSource` was typed.
    static func untypedRemainder(final: String, typedSource: String) -> String {
        guard !typedSource.isEmpty else { return final }
        let match = consumedLength(of: final, by: typedSource)
        if match.complete {
            return String(final.dropFirst(match.count)).trimmingLeadingWhitespace()
        }
        if let tail = appendOnlySuffix(old: typedSource, new: final) {
            return tail.trimmingLeadingWhitespace()
        }
        let typedWords = typedSource.split(whereSeparator: \.isWhitespace).count
        return final.split(whereSeparator: \.isWhitespace).dropFirst(typedWords).joined(separator: " ")
    }

    /// Backspaces the final update may use when it only fixes punctuation or case at the end of
    /// what was typed ("think about?" → "think about the plan?"). Zero means append only.
    static func finalCorrectionBackspaces(typed: String, target: String, maxDeletions: Int = 2) -> Int {
        let deletions = typed.count - commonPrefixCount(typed, target)
        guard deletions > 0, deletions <= maxDeletions else { return 0 }
        let typedKey = wordKey(typed)
        guard !typedKey.isEmpty, wordKey(target).hasPrefix(typedKey) else { return 0 }
        return deletions
    }

    private static func wordKey(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    static func commonPrefixCount(_ a: String, _ b: String) -> Int {
        var count = 0
        var i = a.startIndex
        var j = b.startIndex
        while i < a.endIndex, j < b.endIndex, a[i] == b[j] {
            a.formIndex(after: &i)
            b.formIndex(after: &j)
            count += 1
        }
        return count
    }

    /// The words `new` adds after the last words of `old`, when `new` revised something earlier
    /// that keystrokes can't safely go back and fix.
    static func appendOnlySuffix(old: String, new: String) -> String? {
        let oldWords = old.split(whereSeparator: \.isWhitespace)
        let newWords = new.split(whereSeparator: \.isWhitespace)
        guard !oldWords.isEmpty, newWords.count > oldWords.count else { return nil }

        func key(_ w: Substring) -> String {
            w.trimmingCharacters(in: .punctuationCharacters).lowercased()
        }

        let anchorLen = min(oldWords.count, 2)
        let anchor = oldWords.suffix(anchorLen).map(key)
        let expectedEnd = oldWords.count - 1
        let minEnd = max(anchorLen - 1, expectedEnd - 3)
        let maxEnd = min(newWords.count - 1, expectedEnd + 3)
        guard minEnd <= maxEnd else { return nil }

        let candidates = (minEnd...maxEnd).sorted {
            let a = abs($0 - expectedEnd), b = abs($1 - expectedEnd)
            return a != b ? a < b : $0 > $1
        }
        for endIdx in candidates {
            var matched = true
            for offset in 0..<anchorLen {
                if key(newWords[endIdx - (anchorLen - 1 - offset)]) != anchor[offset] {
                    matched = false
                    break
                }
            }
            if matched {
                let tail = String(new[newWords[endIdx].endIndex...])
                return tail.isEmpty ? nil : tail
            }
        }
        return nil
    }
}

private extension String {
    func trimmingLeadingWhitespace() -> String {
        String(drop(while: \.isWhitespace))
    }
}
