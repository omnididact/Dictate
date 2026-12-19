import Foundation

enum SpeechCleanup {
    struct Result: Equatable, Sendable {
        let text: String
        let appliedVoiceCorrection: Bool
    }

    private static var fillers: Regex<Substring> { #/(?i)\b(?:uh+-?huh|uh+-?uh|mm+-?hm+|m-?hm+|uh+|um+|erm+|hm+|mhm+|mm+|ah+)(?![\p{L}\p{N}_'’\-])[,;:]?[ \t]*/# }
    private static var emptyPhrase: Regex<Substring> { #/(?i)^(?:(?:okay|ok|uh+-?huh|uh+-?uh|mm+-?hm+|m-?hm+|uh+|um+|hm+|erm+|ah+|mhm+|mm+)\b|[\s\p{P}])+$/# }
    private static let restartRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)\b(i|the|we|to|a|an|and|can|please|let's|let’s|it|you|this)(?:,?[ \t]+\1\b(?!['’]))+"#
    )
    private static var command: Regex<(Substring, Substring)> { #/(?i)\b(scratch that|replace that with|actually,\s*make it|actually make it)\b[.,:;!?]?\s*/# }
    private static let clauseMarks = ".,;:!?\n"
    /// Words a comma never follows in speech, so a comma before a removed filler is the filler's.
    private static let noCommaAfter: Set<String> = [
        "i", "we", "they", "he", "she", "is", "are", "was", "were", "am", "be", "been", "the", "a", "an",
        "to", "of", "in", "on", "at", "for", "with", "from", "by", "my", "your", "our", "their", "his", "its",
        "will", "would", "can", "could", "should", "have", "has", "had", "do", "does", "did", "want", "wanted",
        "think", "thought", "need", "needed", "just", "really", "very", "about", "into", "than", "going", "gonna"
    ]
    private static let functionWords: Set<String> = [
        "the", "a", "an", "to", "at", "on", "in", "for", "with", "of", "by", "from", "and", "or", "it", "is",
        "be", "me", "you", "him", "her", "them", "us", "my", "your", "our", "his", "their", "this", "that"
    ]
    private static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty",
        "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "million", "half",
        "quarter", "o'clock", "o’clock", "am", "pm", "a.m", "p.m", "noon", "midnight"
    ]

    static func clean(_ text: String, corrections: Bool) -> String {
        cleanWithMetadata(text, corrections: corrections).text
    }

    static func cleanWithMetadata(_ text: String, corrections: Bool) -> Result {
        guard !text.isEmpty, text.wholeMatch(of: emptyPhrase) == nil else {
            return Result(text: "", appliedVoiceCorrection: false)
        }
        var result = removeFillers(from: text)
        if result != text {
            result = result
                .replacing(#/[ \t]+([.,!?])/#, with: { String($0.1) })
                .replacing(#/[,;:][ \t]*([.!?])/#, with: { String($0.1) })
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacing(#/^[.,!?;:\s]+/#, with: "")
        } else {
            result = result
                .replacing(#/[ \t]+([.,!?])/#, with: { String($0.1) })
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !result.isEmpty, result.wholeMatch(of: emptyPhrase) == nil else {
            return Result(text: "", appliedVoiceCorrection: false)
        }
        guard corrections else {
            return Result(text: result, appliedVoiceCorrection: false)
        }
        if let restartRegex {
            result = restartRegex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: "$1"
            )
        }
        let matches = result.matches(of: command).filter { isAnchoredCommand($0, in: result) }
        guard !matches.isEmpty else {
            return Result(text: result, appliedVoiceCorrection: false)
        }
        var output = ""
        var start = result.startIndex
        for match in matches {
            output += result[start..<match.range.lowerBound]
            start = match.range.upperBound
            let prior = output.trimmingCharacters(in: .whitespacesAndNewlines)
            let clause = prior.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!? "))
            if match.1.lowercased().hasPrefix("actually"), clause.contains(where: \.isWhitespace) {
                let replacement = result[match.range.upperBound...].prefix { !clauseMarks.contains($0) }
                output = String(clause[..<replacedSpanStart(in: clause, replacement: replacement)])
            } else if let split = clause.lastIndex(where: { ".?!;\n".contains($0) }) {
                output = String(clause[...split]) + " "
            } else {
                output = ""
            }
        }
        output += result[start...]
        return Result(
            text: output.trimmingCharacters(in: .whitespacesAndNewlines),
            appliedVoiceCorrection: true
        )
    }

    /// A voice command only counts at the start of a clause, and "scratch that" only when nothing follows it.
    private static func isAnchoredCommand(_ match: Regex<(Substring, Substring)>.Match, in text: String) -> Bool {
        let before = text[..<match.range.lowerBound].last { $0 != " " && $0 != "\t" }
        guard before.map({ clauseMarks.contains($0) }) ?? true else { return false }
        guard match.1.lowercased() == "scratch that" else { return true }
        let after = match.1.endIndex
        return after == text.endIndex || clauseMarks.contains(text[after])
    }

    /// Where "actually make it X" starts replacing the clause before it: a number replaces the last
    /// number (with what follows it), a phrase starting with a function word replaces from that word's
    /// last use, and anything else replaces as many trailing content words as it has.
    private static func replacedSpanStart(in clause: String, replacement: Substring) -> String.Index {
        let words = clause.split(whereSeparator: \.isWhitespace)
        var segmentStart = 0
        for i in words.indices.dropFirst() {
            let gap = clause[words[i - 1].endIndex..<words[i].startIndex]
            if gap.contains("\n") || words[i - 1].last.map({ clauseMarks.contains($0) }) == true {
                segmentStart = i
            }
        }
        let segment = Array(words[segmentStart...])
        let keys = segment.map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() }
        let newKeys = replacement.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() }
        guard let firstNew = newKeys.first, !segment.isEmpty else { return clause.endIndex }
        let recent = max(0, keys.count - 5)..<keys.count

        func isNumber(_ key: String) -> Bool { key.contains(where: \.isNumber) || numberWords.contains(key) }
        if isNumber(firstNew), var start = recent.last(where: { isNumber(keys[$0]) }) {
            while start > recent.lowerBound, isNumber(keys[start - 1]) { start -= 1 }
            return segment[start].startIndex
        }
        if functionWords.contains(firstNew), let start = recent.last(where: { keys[$0] == firstNew }) {
            return segment[start].startIndex
        }
        var start = keys.count - 1
        while start > 0, keys.count - start < newKeys.count, !functionWords.contains(keys[start - 1]) {
            start -= 1
        }
        return segment[start].startIndex
    }

    private static func removeFillers(from text: String) -> String {
        let matches = text.matches(of: fillers)
        guard !matches.isEmpty else { return text }

        var output = ""
        var cursor = text.startIndex
        var capitalizeNext = false

        func appendSlice(_ slice: Substring) {
            guard !slice.isEmpty else { return }
            if capitalizeNext, let firstLetter = slice.firstIndex(where: \.isLetter) {
                output += slice[..<firstLetter]
                output += String(slice[firstLetter]).uppercased()
                output += slice[slice.index(after: firstLetter)...]
                capitalizeNext = false
            } else {
                output += slice
            }
        }

        for match in matches {
            let start = match.range.lowerBound
            guard start >= cursor else { continue }
            let token = text[match.range].prefix(while: \.isLetter).lowercased()
            if token == "mm" {
                var prev = start
                while prev > text.startIndex {
                    let before = text.index(before: prev)
                    if text[before] == " " || text[before] == "\t" {
                        prev = before
                    } else {
                        break
                    }
                }
                if prev > text.startIndex, text[text.index(before: prev)].isNumber {
                    continue
                }
            }
            appendSlice(text[cursor..<start])

            var end = match.range.upperBound
            let isCapitalized = text[start].isUppercase
            let prior = output.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            let startsSentence = prior.isEmpty || (prior.last.map { ".?!\n".contains($0) } ?? false)
            if !startsSentence, prior.hasSuffix(","),
               let word = prior.dropLast().split(whereSeparator: \.isWhitespace).last,
               noCommaAfter.contains(word.lowercased()) {
                while let last = output.last, last == " " || last == "\t" { output.removeLast() }
                output.removeLast()
                output += " "
            }
            if isCapitalized && startsSentence {
                if end < text.endIndex && text[end] == "." {
                    let afterDot = text.index(after: end)
                    if afterDot == text.endIndex || text[afterDot] != "." {
                        end = afterDot
                        while end < text.endIndex && (text[end] == " " || text[end] == "\t") {
                            end = text.index(after: end)
                        }
                    }
                }
                capitalizeNext = true
            }
            cursor = end
        }
        appendSlice(text[cursor...])
        return output
    }
}
