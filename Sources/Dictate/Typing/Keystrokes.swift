import AppKit
import ApplicationServices
import Carbon

extension TextInjector {
    static func contextualInsertText(_ text: String, preceding: String) -> String {
        guard !text.isEmpty, let lastChar = preceding.last else { return text }

        let trimmedPreceding = preceding.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        let needsLeadingSpace: Bool = {
            if lastChar.isWhitespace || "([{\"'“‘/\n\r".contains(lastChar) { return false }
            guard let first = text.first else { return false }
            if first.isWhitespace || ".,!?;:)]}\"'”’".contains(first) { return false }
            return lastChar.isLetter || lastChar.isNumber || ".,!?;:)]}\"'”’".contains(lastChar)
        }()

        var adjusted = text
        let isMidSentence: Bool = {
            guard let prevSignificant = trimmedPreceding.last else { return false }
            return !".?!\n\r".contains(prevSignificant) && (prevSignificant.isLetter || prevSignificant.isNumber || ",;:".contains(prevSignificant))
        }()
        if isMidSentence, shouldLowercaseFirstWord(in: adjusted) {
            adjusted = adjusted.prefix(1).lowercased() + adjusted.dropFirst()
        }

        return needsLeadingSpace ? " " + adjusted : adjusted
    }

    private static func shouldLowercaseFirstWord(in text: String) -> Bool {
        guard let first = text.first, first.isUppercase else { return false }
        let firstWord = text.prefix(while: { $0.isLetter || $0 == "'" || $0 == "’" })
        if firstWord == "I" || firstWord.hasPrefix("I'") || firstWord.hasPrefix("I’") { return false }
        let rest = firstWord.dropFirst()
        guard !rest.isEmpty, rest.allSatisfy({ !$0.isUppercase }) else { return false }
        return true
    }

    private enum Pacing {
        static let keyDownUpDelay: Duration = .milliseconds(1)
        static let deleteGap: Duration = .milliseconds(5)
        static let settleAfterDelete: Duration = .milliseconds(24)
        static let chunkGap: Duration = .milliseconds(2)
    }

    struct MinimalDiffSpan {
        let oldRange: Range<String.Index>
        let newRange: Range<String.Index>
        let suffixCount: Int
        let suffixContainsNewline: Bool
    }

    static func minimalDiffSpan(from old: String, to new: String) -> MinimalDiffSpan {
        let prefix = commonPrefixEnds(old, new)
        var oldEnd = old.endIndex
        var newEnd = new.endIndex
        var suffixCount = 0
        var suffixHasNewline = false
        while oldEnd > prefix.old && newEnd > prefix.new {
            let prevOld = old.index(before: oldEnd)
            let prevNew = new.index(before: newEnd)
            guard old[prevOld] == new[prevNew] else { break }
            if old[prevOld] == "\n" { suffixHasNewline = true }
            oldEnd = prevOld
            newEnd = prevNew
            suffixCount += 1
        }
        return MinimalDiffSpan(
            oldRange: prefix.old..<oldEnd,
            newRange: prefix.new..<newEnd,
            suffixCount: suffixCount,
            suffixContainsNewline: suffixHasNewline
        )
    }

    struct RetypeOutcome: Equatable, Sendable {
        let completed: Bool
        let resultingText: String
    }

    static func retypeAsync(
        from old: String,
        to new: String,
        in pid: pid_t,
        maxBackspaces: Int? = nil,
        allowShrink: Bool = false
    ) async -> RetypeOutcome {
        guard canAutoPaste, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return RetypeOutcome(completed: false, resultingText: old)
        }
        guard old != new else {
            return RetypeOutcome(completed: true, resultingText: old)
        }

        var effectiveNew = new
        var edit = typingEdit(from: old, to: effectiveNew)
        guard edit.deletions > 0 || !edit.insertion.isEmpty else {
            return RetypeOutcome(completed: true, resultingText: old)
        }

        if let maxBackspaces, edit.deletions > maxBackspaces, !allowShrink {
            if let appended = safeAppendOnlySuffix(old: old, new: new), !appended.isEmpty {
                effectiveNew = old + appended
                edit = typingEdit(from: old, to: effectiveNew)
            } else {
                return RetypeOutcome(completed: true, resultingText: old)
            }
        }

        let source = privateEventSource()
        var current = old

        if edit.deletions > 0 {
            for i in 0..<edit.deletions {
                guard !Task.isCancelled,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    return RetypeOutcome(completed: false, resultingText: current)
                }
                await postKeyAsync(CGKeyCode(kVK_Delete), to: pid, source: source)
                if !current.isEmpty { current.removeLast() }
                if i + 1 < edit.deletions {
                    try? await Task.sleep(for: Pacing.deleteGap)
                }
            }
            if !edit.insertion.isEmpty {
                try? await Task.sleep(for: Pacing.settleAfterDelete)
            }
        }

        if !edit.insertion.isEmpty {
            return await postInsertionAsync(edit.insertion, into: current, pid: pid, source: source)
        }

        return RetypeOutcome(completed: true, resultingText: current)
    }

    static func safeAppendOnlySuffix(old: String, new: String) -> String? {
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

    private static func postInsertionAsync(
        _ insertion: Substring,
        into initial: String,
        pid: pid_t,
        source: CGEventSource?
    ) async -> RetypeOutcome {
        var current = initial
        let lines = insertion.split(separator: "\n", omittingEmptySubsequences: false)
        for (lineIndex, line) in lines.enumerated() {
            if !line.isEmpty {
                let slices = utf16Chunks(of: String(line), maxUnits: 20)
                for (sliceIndex, slice) in slices.enumerated() {
                    guard !Task.isCancelled,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                        return RetypeOutcome(completed: false, resultingText: current)
                    }
                    await postUnicodeSliceAsync(slice, to: pid, source: source)
                    current.append(String(decoding: slice, as: UTF16.self))
                    if sliceIndex + 1 < slices.count {
                        try? await Task.sleep(for: Pacing.chunkGap)
                    }
                }
            }
            if lineIndex + 1 < lines.count {
                guard !Task.isCancelled,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    return RetypeOutcome(completed: false, resultingText: current)
                }
                try? await Task.sleep(for: Pacing.chunkGap)
                await postKeyAsync(CGKeyCode(kVK_Return), flags: .maskShift, to: pid, source: source)
                current.append("\n")
                try? await Task.sleep(for: Pacing.chunkGap)
            }
        }
        return RetypeOutcome(completed: true, resultingText: current)
    }

    static func retype(from old: String, to new: String, in pid: pid_t) -> Bool {
        guard canAutoPaste, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let edit = typingEdit(from: old, to: new)
        let source = privateEventSource()
        if edit.deletions > 0 {
            for i in 0..<edit.deletions {
                postKey(CGKeyCode(kVK_Delete), to: pid, source: source)
                if i + 1 < edit.deletions { usleep(5_000) }
            }
            if !edit.insertion.isEmpty { usleep(25_000) }
        }
        var chunk = ""
        for character in edit.insertion {
            if character == "\n" {
                postText(chunk, to: pid, source: source)
                chunk = ""
                usleep(4_000)
                postKey(CGKeyCode(kVK_Return), flags: .maskShift, to: pid, source: source)
                usleep(4_000)
            } else {
                chunk.append(character)
            }
        }
        postText(chunk, to: pid, source: source)
        return true
    }

    static func fieldEdit(from old: String, to new: String, selection: CFRange) -> (range: CFRange, insertion: String) {
        guard !old.isEmpty else { return (selection, new) }
        let span = minimalDiffSpan(from: old, to: new)
        let prefixUTF16 = old[..<span.oldRange.lowerBound].utf16.count
        let changedUTF16 = old[span.oldRange].utf16.count
        let available = max(0, selection.length - prefixUTF16)
        return (
            CFRange(location: selection.location + prefixUTF16, length: min(changedUTF16, available)),
            String(new[span.newRange])
        )
    }

    static func typingEdit(from old: String, to new: String) -> (deletions: Int, insertion: Substring) {
        let end = commonPrefixEnds(old, new)
        return (old[end.old...].count, new[end.new...])
    }

    private static func commonPrefixEnds(_ old: String, _ new: String) -> (old: String.Index, new: String.Index) {
        var i = old.startIndex
        var j = new.startIndex
        while i < old.endIndex, j < new.endIndex, old[i] == new[j] {
            old.formIndex(after: &i)
            new.formIndex(after: &j)
        }
        return (i, j)
    }

    private static func privateEventSource() -> CGEventSource? {
        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0
        return source
    }

    private static func postKey(_ key: CGKeyCode, flags: CGEventFlags = [], to pid: pid_t, source: CGEventSource?) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { continue }
            event.flags = flags
            event.postToPid(pid)
            if down { usleep(1_500) }
        }
    }

    static func pressReturn(in pid: pid_t) async {
        try? await Task.sleep(for: .milliseconds(120))
        guard canAutoPaste, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        await postKeyAsync(CGKeyCode(kVK_Return), to: pid, source: privateEventSource())
    }

    private static func postKeyAsync(
        _ key: CGKeyCode,
        flags: CGEventFlags = [],
        to pid: pid_t,
        source: CGEventSource?
    ) async {
        if let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true) {
            down.flags = flags
            down.postToPid(pid)
        }
        try? await Task.sleep(for: Pacing.keyDownUpDelay)
        if let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) {
            up.flags = flags
            up.postToPid(pid)
        }
    }

    static func utf16Chunks(of text: String, maxUnits: Int) -> [[UInt16]] {
        let utf16 = Array(text.utf16)
        guard !utf16.isEmpty, maxUnits > 0 else { return [] }
        var chunks: [[UInt16]] = []
        var start = 0
        while start < utf16.count {
            var end = min(start + maxUnits, utf16.count)
            if end < utf16.count && end > start + 1 && UTF16.isLeadSurrogate(utf16[end - 1]) {
                end -= 1
            }
            chunks.append(Array(utf16[start..<end]))
            start = end
        }
        return chunks
    }

    private static func postText(_ text: String, to pid: pid_t, source: CGEventSource?) {
        let slices = utf16Chunks(of: text, maxUnits: 20)
        for (index, slice) in slices.enumerated() {
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
                down.flags = []
                down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: slice)
                down.postToPid(pid)
            }
            usleep(1_500)
            if let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                up.flags = []
                up.postToPid(pid)
            }
            if index + 1 < slices.count { usleep(4_000) }
        }
    }

    private static func postUnicodeSliceAsync(
        _ slice: [UInt16],
        to pid: pid_t,
        source: CGEventSource?
    ) async {
        if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
            down.flags = []
            down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: slice)
            down.postToPid(pid)
        }
        try? await Task.sleep(for: Pacing.keyDownUpDelay)
        if let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
            up.flags = []
            up.postToPid(pid)
        }
    }
}
