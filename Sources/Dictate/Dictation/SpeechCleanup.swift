import Foundation

enum SpeechCleanup {
    struct Result: Equatable, Sendable {
        let text: String
        let appliedVoiceCorrection: Bool
    }

    private static var fillers: Regex<Substring> { #/(?i)\b(?:uh+-?huh|uh+-?uh|mm+-?hm+|m-?hm+|uh+|um+|erm+|hm+|mhm+|mm+|ah+)(?![\p{L}\p{N}_'’\-])[,;:]?[ \t]*/# }
    private static var emptyPhrase: Regex<Substring> { #/(?i)^(?:(?:okay|ok|uh+-?huh|uh+-?uh|mm+-?hm+|m-?hm+|uh+|um+|hm+|erm+|ah+|mhm+|mm+)\b|[\s\p{P}])+$/# }
    private static let restartRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)\b(i|the|we|to|a|an|and|can|please|let's|let’s|it|you|this|that|is)(?:,?[ \t]+\1\b)+"#
    )
    private static var command: Regex<(Substring, Substring)> { #/(?i)\b(scratch that|replace that with|actually,\s*make it|actually make it)\b[.,:;!?]?\s*/# }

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
        let matches = result.matches(of: command)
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
            if match.1.lowercased().hasPrefix("actually"), let split = clause.lastIndex(where: \.isWhitespace) {
                output = String(clause[...split])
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
