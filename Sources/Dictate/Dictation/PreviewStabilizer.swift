import Foundation

enum StreamingCommitMode: String, CaseIterable, Identifiable, Sendable {
    case wordByWord
    case bySentence

    var id: String { rawValue }

    var label: String {
        switch self {
        case .wordByWord: "Word-by-word"
        case .bySentence: "By sentence"
        }
    }

    var description: String {
        switch self {
        case .wordByWord:
            "Places words as you speak (2-word stability buffer, zero backspaces)."
        case .bySentence:
            "Holds each sentence until punctuation or a pause for maximum context."
        }
    }
}

struct PreviewStabilizer {
    struct Update: Equatable {
        let confirmed: String?
        let committed: String?
        let isVoiceCorrection: Bool

        init(confirmed: String?, committed: String?, isVoiceCorrection: Bool = false) {
            self.confirmed = confirmed
            self.committed = committed
            self.isVoiceCorrection = isVoiceCorrection
        }
    }

    static let sentenceLookaheadWords = 2
    static let wordLookaheadWords = 2

    static let longRunOnWordThreshold = 18

    var commitMode: StreamingCommitMode

    init(commitMode: StreamingCommitMode = .bySentence) {
        self.commitMode = commitMode
    }

    private static let nonTerminalAbbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "vs", "etc",
        "st", "inc", "ltd", "co", "corp", "fig", "no", "vol", "rev", "approx"
    ]

    private(set) var candidate = ""
    private(set) var confirmed = ""
    private(set) var committed = ""
    private var confirmedWordCount = 0
    private var committedWordCount = 0
    private var committedKeys: [String] = []

    var hasUnconfirmedCandidate: Bool {
        guard !candidate.isEmpty else { return false }
        let anchored = applyCommittedPrefix(to: candidate)
        return anchored != confirmed || anchored != committed
    }

    var inProgress: String {
        guard !confirmed.isEmpty else { return "" }
        guard !committed.isEmpty else { return confirmed }
        guard confirmed.hasPrefix(committed) else { return confirmed }
        return String(confirmed.dropFirst(committed.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    mutating func observe(_ hypothesis: String, settled: Bool = false, appliedVoiceCorrection: Bool = false) -> String? {
        observeStep(hypothesis, settled: settled, appliedVoiceCorrection: appliedVoiceCorrection).confirmed
    }

    mutating func observeStep(
        _ hypothesis: String,
        settled: Bool = false,
        appliedVoiceCorrection: Bool = false
    ) -> Update {
        let previousRaw = candidate
        defer { candidate = hypothesis }
        guard !previousRaw.isEmpty, !hypothesis.isEmpty else {
            return Update(confirmed: nil, committed: nil)
        }

        let rawWords = hypothesis.split(whereSeparator: \.isWhitespace)
        let exactRawMatch = (hypothesis == previousRaw)
        let isVoiceCorrectionShrink = appliedVoiceCorrection && exactRawMatch && rawWords.count < confirmedWordCount
        let canShrinkUncommittedDraft = exactRawMatch && rawWords.count < confirmedWordCount && committedWordCount == 0
        let allowShrink = isVoiceCorrectionShrink || canShrinkUncommittedDraft

        let effectiveHypothesis: String
        let effectivePrevious: String
        if isVoiceCorrectionShrink && rawWords.count <= committedWordCount {
            effectiveHypothesis = hypothesis
            effectivePrevious = previousRaw
        } else {
            effectiveHypothesis = applyCommittedPrefix(to: hypothesis)
            effectivePrevious = applyCommittedPrefix(to: previousRaw)
        }

        let words = effectiveHypothesis.split(whereSeparator: \.isWhitespace)
        let previous = effectivePrevious.split(whereSeparator: \.isWhitespace)

        var agreedCount = 0
        while agreedCount < min(previous.count, words.count) {
            let old = previous[agreedCount], new = words[agreedCount]
            guard old == new || Self.key(old) == Self.key(new) else { break }
            agreedCount += 1
        }
        guard agreedCount > 0 else { return Update(confirmed: nil, committed: nil) }

        let exactFullMatch = (effectiveHypothesis == effectivePrevious)
        let safeCount: Int
        if settled || exactFullMatch {
            safeCount = agreedCount
        } else if agreedCount == words.count && agreedCount > 1 {
            safeCount = agreedCount - 1
        } else {
            safeCount = agreedCount
        }
        guard safeCount > 0 else { return Update(confirmed: nil, committed: nil) }

        if safeCount < confirmedWordCount && !allowShrink {
            return Update(confirmed: nil, committed: nil)
        }

        var end = words[safeCount - 1].endIndex
        if !settled && (safeCount == words.count || safeCount == previous.count || words[safeCount - 1] != previous[safeCount - 1]) {
            while end > words[safeCount - 1].startIndex,
                  ".,!?;:".contains(effectiveHypothesis[effectiveHypothesis.index(before: end)]) {
                end = effectiveHypothesis.index(before: end)
            }
        }
        guard end > words[safeCount - 1].startIndex else {
            return Update(confirmed: nil, committed: nil)
        }

        let next = String(effectiveHypothesis[..<end])

        var committedUpdate: String?
        var committedViaVoiceCorrection = false
        if isVoiceCorrectionShrink && rawWords.count <= committedWordCount {
            committed = next
            let nextWords = next.split(whereSeparator: \.isWhitespace)
            committedWordCount = nextWords.count
            committedKeys = nextWords.map(Self.key)
            committedUpdate = committed
            committedViaVoiceCorrection = true
        }

        let safeNext: String
        if !committedViaVoiceCorrection, !committed.isEmpty, !next.hasPrefix(committed) {
            safeNext = confirmed.hasPrefix(committed) ? confirmed : committed
        } else {
            safeNext = next
        }

        let confirmedChanged = (safeNext != confirmed)
        if confirmedChanged {
            confirmed = safeNext
            confirmedWordCount = safeNext.split(whereSeparator: \.isWhitespace).count
        }

        if committedUpdate == nil {
            if settled && exactFullMatch && confirmedWordCount >= 2 {
                let withoutTentativePeriod = Self.stripTentativeTrailingPeriod(confirmed)
                if promoteToCommitted(withoutTentativePeriod) {
                    committedUpdate = committed
                }
            } else if promoteAvailableCommit() {
                committedUpdate = committed
            }
        }

        return Update(
            confirmed: confirmedChanged ? confirmed : nil,
            committed: committedUpdate,
            isVoiceCorrection: committedViaVoiceCorrection
        )
    }

    mutating func settleStep(commitTrailingPeriod: Bool = true) -> Update {
        guard !candidate.isEmpty else { return Update(confirmed: nil, committed: nil) }
        let anchored = applyCommittedPrefix(to: candidate)
        let target = commitTrailingPeriod ? anchored : Self.stripTentativeTrailingPeriod(anchored)
        let words = target.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return Update(confirmed: nil, committed: nil) }
        guard committed.isEmpty || target.hasPrefix(committed) else {
            return Update(confirmed: nil, committed: nil)
        }

        let confirmedChanged = (target != confirmed)
        confirmed = target
        confirmedWordCount = words.count

        let committedChanged = promoteToCommitted(target)
        return Update(
            confirmed: confirmedChanged ? confirmed : nil,
            committed: committedChanged ? committed : nil
        )
    }

    func reconcileFinalWithMetadata(_ finalText: String) -> (text: String, replacedSingleWordOnset: Bool) {
        if committedWordCount == 1, let committedKey = committedKeys.first {
            let finalWords = finalText.split(whereSeparator: \.isWhitespace)
            if let firstFinal = finalWords.first, Self.key(firstFinal) != committedKey {
                return (finalText, true)
            }
        }
        return (applyCommittedPrefix(to: finalText), false)
    }

    private mutating func promoteToCommitted(_ target: String) -> Bool {
        guard !target.isEmpty, target != committed else { return false }
        guard committed.isEmpty || target.hasPrefix(committed) else { return false }
        let words = target.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return false }
        committed = target
        committedWordCount = words.count
        committedKeys = words.map(Self.key)
        return true
    }

    static func stripTentativeTrailingPeriod(_ text: String) -> String {
        guard text.hasSuffix("."),
              let lastWord = text.split(whereSeparator: \.isWhitespace).last,
              endsWithSentencePeriod(lastWord) else { return text }
        return String(text.dropLast())
    }

    private static func endsWithSentencePeriod(_ word: Substring) -> Bool {
        guard word.hasSuffix("."), !word.hasSuffix("..") else { return false }
        let stripped = word.dropLast()
        return stripped.count > 1 && !stripped.contains(".") && !nonTerminalAbbreviations.contains(stripped.lowercased())
    }

    private static func startsLowercase(_ word: Substring) -> Bool {
        word.first(where: \.isLetter)?.isLowercase ?? false
    }

    private mutating func promoteAvailableCommit() -> Bool {
        switch commitMode {
        case .bySentence:
            return promoteCompletedSentences()
        case .wordByWord:
            return promoteStableWords()
        }
    }

    private mutating func promoteStableWords() -> Bool {
        let words = confirmed.split(whereSeparator: \.isWhitespace)
        let maxCommitIndex = words.count - 1 - Self.wordLookaheadWords
        guard maxCommitIndex >= committedWordCount else { return false }

        let endIndex = words[maxCommitIndex].endIndex
        var nextCommitted = String(confirmed[..<endIndex])

        if Self.isFalsePeriodBeforeLowercase(words: words, index: maxCommitIndex), nextCommitted.hasSuffix(".") {
            nextCommitted = String(nextCommitted.dropLast())
        }
        if committedWordCount < maxCommitIndex,
           let cleanSpan = Self.stripFalseMidSentencePeriods(in: confirmed, words: words, from: committedWordCount, through: maxCommitIndex) {
            nextCommitted = cleanSpan
        }

        guard nextCommitted != committed, nextCommitted.hasPrefix(committed) else { return false }
        committed = nextCommitted
        committedWordCount = maxCommitIndex + 1
        committedKeys = words.prefix(committedWordCount).map(Self.key)
        let remainder = String(confirmed[endIndex...])
        let syncedConfirmed = committed + remainder
        if syncedConfirmed != confirmed {
            confirmed = syncedConfirmed
            confirmedWordCount = syncedConfirmed.split(whereSeparator: \.isWhitespace).count
        }
        return true
    }

    private static func isFalsePeriodBeforeLowercase(words: [Substring], index: Int) -> Bool {
        index + 1 < words.count && endsWithSentencePeriod(words[index]) && startsLowercase(words[index + 1])
    }

    private static func stripFalseMidSentencePeriods(
        in text: String,
        words: [Substring],
        from startWord: Int,
        through endWord: Int
    ) -> String? {
        var falseIndices: [Int] = []
        for i in startWord...endWord where isFalsePeriodBeforeLowercase(words: words, index: i) {
            falseIndices.append(i)
        }
        guard !falseIndices.isEmpty else { return nil }
        var result = ""
        var cursor = text.startIndex
        for i in falseIndices {
            let periodIdx = text.index(before: words[i].endIndex)
            result += text[cursor..<periodIdx]
            cursor = words[i].endIndex
        }
        result += text[cursor..<words[endWord].endIndex]
        return result
    }

    private mutating func promoteCompletedSentences() -> Bool {
        let words = confirmed.split(whereSeparator: \.isWhitespace)
        guard words.count > committedWordCount else { return false }
        guard let commitEndWordIndex = Self.sentenceCommitBoundary(
            in: confirmed,
            words: words,
            after: committedWordCount
        ) else {
            return false
        }
        let endIndex = words[commitEndWordIndex].endIndex
        let nextCommitted = String(confirmed[..<endIndex])
        guard nextCommitted != committed, nextCommitted.hasPrefix(committed) else { return false }
        committed = nextCommitted
        committedWordCount = commitEndWordIndex + 1
        committedKeys = words.prefix(committedWordCount).map(Self.key)
        return true
    }

    static func sentenceCommitBoundary(
        in text: String,
        words: [Substring],
        after committedWordCount: Int
    ) -> Int? {
        let maxSentenceIndex = words.count - 1 - sentenceLookaheadWords
        if committedWordCount <= maxSentenceIndex {
            var latestSentenceEnd: Int?
            for i in committedWordCount...maxSentenceIndex {
                if isSentenceBoundary(in: text, words: words, index: i) {
                    latestSentenceEnd = i
                }
            }
            if let latestSentenceEnd {
                return latestSentenceEnd
            }
        }

        if words.count - committedWordCount >= longRunOnWordThreshold {
            let maxClauseIndex = words.count - 1 - 4
            if committedWordCount <= maxClauseIndex {
                for i in stride(from: maxClauseIndex, through: committedWordCount, by: -1) {
                    if let last = words[i].last, ",;:—".contains(last) {
                        return i
                    }
                }
            }
        }
        return nil
    }

    private static func isSentenceBoundary(in text: String, words: [Substring], index: Int) -> Bool {
        if index + 1 < words.count {
            let gap = text[words[index].endIndex..<words[index + 1].startIndex]
            if gap.contains("\n") { return true }
        }

        let word = words[index]
        if word.last == "?" || word.last == "!" { return true }
        return endsWithSentencePeriod(word) && !isFalsePeriodBeforeLowercase(words: words, index: index)
    }

    private func applyCommittedPrefix(to text: String) -> String {
        guard committedWordCount > 0, !committed.isEmpty, !committedKeys.isEmpty else { return text }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return committed }

        func join(at endIdx: Int) -> String {
            let trailing = String(text[words[endIdx].endIndex...])
            if let committedLast = committed.last,
               !".?!,;:".contains(committedLast),
               let boundaryLast = words[endIdx].last,
               ".?!,;:".contains(boundaryLast),
               !words[endIdx].hasSuffix("..") {
                let isFalsePeriodBeforeLowercase = boundaryLast == "." && endIdx + 1 < words.count
                    && Self.startsLowercase(words[endIdx + 1])
                if !isFalsePeriodBeforeLowercase {
                    return committed + String(boundaryLast) + trailing
                }
            }
            return committed + trailing
        }

        if words.count >= committedWordCount {
            var allMatch = true
            for i in 0..<committedWordCount {
                if Self.key(words[i]) != committedKeys[i] {
                    allMatch = false
                    break
                }
            }
            if allMatch {
                return join(at: committedWordCount - 1)
            }
        }

        let anchorLen = min(committedKeys.count, 2)
        let anchor = Array(committedKeys.suffix(anchorLen))
        let expectedEnd = committedWordCount - 1
        let minEnd = max(anchorLen - 1, expectedEnd - 6)
        let maxEnd = min(words.count - 1, expectedEnd + 6)

        if minEnd <= maxEnd {
            var bestEnd: Int?
            var bestDistance = Int.max
            for endIdx in minEnd...maxEnd {
                var matched = true
                for offset in 0..<anchorLen {
                    if Self.key(words[endIdx - (anchorLen - 1 - offset)]) != anchor[offset] {
                        matched = false
                        break
                    }
                }
                if matched {
                    let dist = abs(endIdx - expectedEnd)
                    if dist < bestDistance {
                        bestDistance = dist
                        bestEnd = endIdx
                    }
                }
            }
            if let bestEnd {
                return join(at: bestEnd)
            }
        }

        if let lastKey = committedKeys.last, !lastKey.isEmpty {
            let minSingle = max(0, expectedEnd - 4)
            let maxSingle = min(words.count - 1, expectedEnd + 4)
            if minSingle <= maxSingle {
                var bestEnd: Int?
                var bestDistance = Int.max
                for endIdx in minSingle...maxSingle where Self.key(words[endIdx]) == lastKey {
                    let dist = abs(endIdx - expectedEnd)
                    if dist < bestDistance {
                        bestDistance = dist
                        bestEnd = endIdx
                    }
                }
                if let bestEnd {
                    return join(at: bestEnd)
                }
            }
        }

        if words.count >= committedWordCount {
            return join(at: committedWordCount - 1)
        }
        return committed
    }

    private static func key(_ word: Substring) -> String {
        word.trimmingCharacters(in: .punctuationCharacters).lowercased()
    }
}
