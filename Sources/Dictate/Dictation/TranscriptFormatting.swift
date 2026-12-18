import Foundation

struct DictionaryEntry: Identifiable, Codable {
    var id = UUID()
    var heardAs = ""
    var spelling = ""
}

struct TranscriptFormatting {
    struct Command {
        let phrase: String
        let output: String
        var isWhitespace: Bool { output.allSatisfy(\.isWhitespace) }
    }

    enum CasingStyle: String, CaseIterable {
        case camel, pascal, snake, kebab, caps

        func format(_ words: [String]) -> String {
            let cleaned = words.map { $0.lowercased() }.filter { !$0.isEmpty }
            guard !cleaned.isEmpty else { return "" }
            switch self {
            case .camel:
                return cleaned[0] + cleaned.dropFirst().map(\.capitalized).joined()
            case .pascal:
                return cleaned.map(\.capitalized).joined()
            case .snake:
                return cleaned.joined(separator: "_")
            case .kebab:
                return cleaned.joined(separator: "-")
            case .caps:
                return cleaned.map { $0.uppercased() }.joined(separator: "_")
            }
        }
    }

    static let commands: [Command] = [
        .init(phrase: "new paragraph", output: "\n\n"), .init(phrase: "new line", output: "\n"),
        .init(phrase: "tab", output: "\t"), .init(phrase: "space", output: " "),
        .init(phrase: "period", output: "."), .init(phrase: "comma", output: ","),
        .init(phrase: "question mark", output: "?"), .init(phrase: "exclamation mark", output: "!"),
        .init(phrase: "colon", output: ":"), .init(phrase: "semicolon", output: ";"),
        .init(phrase: "open parenthesis", output: "("), .init(phrase: "close parenthesis", output: ")")
    ]

    private let corrections: Bool
    private let stripShortTrailingPeriod: Bool
    private let replacements: [String: String]
    private let formatting: [String: Command]
    private let casingCommands: [String: CasingStyle]
    private let regex: NSRegularExpression?

    init(
        dictionary: [DictionaryEntry],
        spokenPrefix: String?,
        corrections: Bool = true,
        stripShortTrailingPeriod: Bool = false,
        now: Date = Date(),
        clipboard: String? = nil
    ) {
        self.corrections = corrections
        self.stripShortTrailingPeriod = stripShortTrailingPeriod
        var replacements: [String: String] = [:]
        for entry in dictionary {
            let heard = Self.normalized(entry.heardAs)
            let rawSpelling = entry.spelling.trimmingCharacters(in: .whitespacesAndNewlines)
            if !heard.isEmpty, !rawSpelling.isEmpty {
                replacements[heard] = Self.expandTemplate(rawSpelling, now: now, clipboard: clipboard)
            }
        }

        self.replacements = replacements
        let prefix = spokenPrefix.map(Self.normalized) ?? ""
        formatting = prefix.isEmpty ? [:] : Dictionary(uniqueKeysWithValues: Self.commands.map { ("\(prefix) \($0.phrase)", $0) })
        var casings: [String: CasingStyle] = [:]
        if !prefix.isEmpty {
            for style in CasingStyle.allCases {
                casings["\(prefix) \(style.rawValue)"] = style
                casings["\(prefix) \(style.rawValue) case"] = style
            }
        }
        casingCommands = casings

        let keys = Set(replacements.keys)
            .union(formatting.keys)
            .union(casingCommands.keys)
            .sorted { $0.count == $1.count ? $0 < $1 : $0.count > $1.count }
        guard !keys.isEmpty else { regex = nil; return }
        let options = keys.map { phrase in
            phrase.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[ \\t]+")
        }.joined(separator: "|")
        regex = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{M}\\p{N}_])(?:\(options))(?![\\p{L}\\p{M}\\p{N}_])", options: [.caseInsensitive])
    }

    static func expandTemplate(_ template: String, now: Date = Date(), clipboard: String? = nil) -> String {
        guard template.contains("{") || template.contains("\\n") else { return template }
        let isoDate = now.formatted(.iso8601.year().month().day())
        let shortTime = now.formatted(date: .omitted, time: .shortened)
        let clip = clipboard?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4_000).description ?? ""
        return template
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "{date}", with: isoDate)
            .replacingOccurrences(of: "{time}", with: shortTime)
            .replacingOccurrences(of: "{datetime}", with: "\(isoDate) \(shortTime)")
            .replacingOccurrences(of: "{clipboard}", with: clip)
    }

    typealias Result = SpeechCleanup.Result

    func apply(to raw: String) -> String {
        applyWithMetadata(to: raw).text
    }

    func applyWithMetadata(to raw: String) -> Result {
        let cleaned = SpeechCleanup.cleanWithMetadata(raw, corrections: corrections)
        var output = regex.map { applyRules(to: cleaned.text, regex: $0) } ?? cleaned.text
        if stripShortTrailingPeriod {
            output = Self.stripCodeCommandPeriod(output)
        }
        return Result(text: output, appliedVoiceCorrection: cleaned.appliedVoiceCorrection)
    }

    private func applyRules(to text: String, regex: NSRegularExpression) -> String {
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var output = ""
        var cursor = text.startIndex

        for (idx, match) in matches.enumerated() {
            guard let range = Range(match.range, in: text), range.lowerBound >= cursor else { continue }
            let gap = text[cursor..<range.lowerBound]
            cursor = range.upperBound
            let key = Self.normalized(String(text[range]))

            if let style = casingCommands[key] {
                output += gap
                while cursor < text.endIndex && (text[cursor] == " " || text[cursor] == "\t" || text[cursor] == ":" || text[cursor] == ",") {
                    cursor = text.index(after: cursor)
                }
                let nextMatchStart = (idx + 1 < matches.count)
                    ? (Range(matches[idx + 1].range, in: text)?.lowerBound ?? text.endIndex)
                    : text.endIndex
                let (formatted, consumedEnd) = consumeCasedSpan(in: text, from: cursor, limit: nextMatchStart, style: style)
                if !formatted.isEmpty {
                    output += formatted
                    cursor = consumedEnd
                }
            } else if let command = formatting[key] {
                if command.output == "(" {
                    output += gap
                } else if let last = gap.lastIndex(where: { $0 != " " && $0 != "\t" }) {
                    output += gap[...last]
                }
                if cursor < text.endIndex, text[cursor] == "." || text[cursor] == "," ||
                    text[cursor] == "?" || text[cursor] == "!" || text[cursor] == ":" || text[cursor] == ";" {
                    cursor = text.index(after: cursor)
                }
                output += command.output
                if command.isWhitespace || command.output == "(" {
                    while cursor < text.endIndex && (text[cursor] == " " || text[cursor] == "\t") {
                        cursor = text.index(after: cursor)
                    }
                }
            } else {
                output += gap
                output += replacements[key] ?? String(text[range])
            }
        }
        output += text[cursor...]
        return output
    }

    private func consumeCasedSpan(
        in text: String,
        from start: String.Index,
        limit: String.Index,
        style: CasingStyle
    ) -> (String, String.Index) {
        var end = start
        while end < limit {
            let ch = text[end]
            if ".,!?;:\n\r()[]{}".contains(ch) { break }
            end = text.index(after: end)
        }
        var trimmedEnd = end
        while trimmedEnd > start, text[text.index(before: trimmedEnd)] == " " || text[text.index(before: trimmedEnd)] == "\t" {
            trimmedEnd = text.index(before: trimmedEnd)
        }
        let words = text[start..<trimmedEnd].split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" }).map(String.init)
        return (style.format(words), trimmedEnd)
    }

    static func stripCodeCommandPeriod(_ text: String) -> String {
        guard text.hasSuffix("."), !text.hasSuffix(".."), !text.contains("\n") else { return text }
        let body = text.dropLast()
        guard !body.isEmpty,
              !body.contains(where: { ".?!;".contains($0) }),
              body.split(whereSeparator: \.isWhitespace).count <= 8 else { return text }
        return String(body)
    }

    private static func normalized(_ phrase: String) -> String {
        phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}
