import Foundation

struct DictationTrace: Equatable, Sendable {
    var firstCommitLatencyMs: Int?
    var maxCommitGapMs = 0
    var commitCount = 0
    var previewRewrites = 0
    var committedRewrites = 0
    var stalls = 0
    var previewFailures = 0

    var weirdnessScore: Int {
        committedRewrites * 10 + previewRewrites + stalls * 3 + previewFailures * 5
    }

    static func milliseconds(_ duration: Duration) -> Int {
        let components = duration.components
        return Int(components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000)
    }

    static func keys(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() }
            .filter { !$0.isEmpty }
    }
}
