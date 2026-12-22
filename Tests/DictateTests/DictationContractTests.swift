import Foundation
import Testing
@testable import Dictate
@testable import ParakeetCore

@Suite(.timeLimit(.minutes(2)))
struct DictationContractTests {
    @Test func stabilizerFuzzKeepsCommittedTextMonotonicAndWellPunctuated() {
        for mode in StreamingCommitMode.allCases {
            for seed in UInt64(1)...60 {
                var rng = SplitMix64(seed: seed)
                var preview = PreviewStabilizer(commitMode: mode)
                var words: [String] = []
                var previousCommitted = ""
                let target = 10 + Int.random(in: 0..<25, using: &rng)
                for step in 0..<target {
                    let roll = Int.random(in: 0..<100, using: &rng)
                    if roll < 65 || words.isEmpty {
                        words.append(randomWord(using: &rng))
                    } else if roll < 80 {
                        words[words.count - 1] = randomWord(using: &rng)
                    } else if roll < 88, words.count > 1 {
                        words[words.count - 2] = randomWord(using: &rng)
                    } else if roll < 95, let last = words.last, !last.contains(where: { ".?!,;:".contains($0) }) {
                        let marks = [".", ",", "?", "!", ";", ":", "..."]
                        words[words.count - 1] = last + marks[Int.random(in: 0..<marks.count, using: &rng)]
                    } else if let last = words.last, last.hasSuffix("?") || last.hasSuffix("!") || last.hasSuffix(",") {
                        words[words.count - 1] = String(last.dropLast())
                    }
                    let hypothesis = words.joined(separator: " ")
                    let settled = Int.random(in: 0..<100, using: &rng) < 15
                    let update = preview.observeStep(hypothesis, settled: settled)
                    let committed = preview.committed

                    #expect(committed.hasPrefix(previousCommitted), "seed \(seed) step \(step) mode \(mode): committed rewound \(previousCommitted) -> \(committed)")
                    #expect(preview.confirmed.hasPrefix(committed), "seed \(seed) step \(step) mode \(mode): confirmed \(preview.confirmed) does not start with committed \(committed)")
                    #expect(falseTerminatorCount(committed) == 0, "seed \(seed) step \(step) mode \(mode): false terminator in committed \(committed)")
                    if let updateCommitted = update.committed {
                        #expect(updateCommitted == committed)
                    }
                    previousCommitted = committed
                }

                let beforeSettle = preview.committed
                _ = preview.settleStep(commitTrailingPeriod: false)
                #expect(preview.committed.hasPrefix(beforeSettle))
                #expect(preview.confirmed.hasPrefix(preview.committed))
                #expect(falseTerminatorCount(preview.committed) == 0)
                if preview.committed != beforeSettle, let last = preview.committed.split(whereSeparator: \.isWhitespace).last {
                    let trailing = String(last.reversed().prefix { "?!,;:".contains($0) })
                    #expect(trailing.isEmpty, "seed \(seed) mode \(mode): settle(false) committed tentative mark in \(preview.committed)")
                }
                let settled = preview.settleStep(commitTrailingPeriod: true)
                #expect(preview.committed.hasPrefix(beforeSettle))
                #expect(preview.confirmed.hasPrefix(preview.committed))
                #expect(falseTerminatorCount(preview.committed) == 0)
                _ = settled

                let final = preview.reconcileFinalWithMetadata(preview.candidate).text
                let committedWords = wordKeys(preview.committed)
                if committedWords.count > 1 {
                    #expect(wordKeys(final).starts(with: committedWords), "seed \(seed) mode \(mode): final \(final) dropped committed \(preview.committed)")
                }
            }
        }
    }

    @Test func stabilizerFuzzFinalReconciliationKeepsCommittedWordsWithRevisedFinal() {
        for mode in StreamingCommitMode.allCases {
            for seed in UInt64(100)...140 {
                var rng = SplitMix64(seed: seed)
                var preview = PreviewStabilizer(commitMode: mode)
                var words: [String] = []
                for _ in 0..<(8 + Int.random(in: 0..<20, using: &rng)) {
                    words.append(randomWord(using: &rng))
                    if Int.random(in: 0..<100, using: &rng) < 10 {
                        words[words.count - 1] += "."
                    }
                    _ = preview.observeStep(words.joined(separator: " "), settled: Int.random(in: 0..<100, using: &rng) < 10)
                }
                _ = preview.settleStep(commitTrailingPeriod: true)
                let committed = preview.committed
                guard !committed.isEmpty else { continue }

                var finalWords = words
                if !finalWords.isEmpty, Int.random(in: 0..<100, using: &rng) < 50 {
                    finalWords[finalWords.count - 1] += "."
                }
                let finalText = finalWords.joined(separator: " ")
                let reconciled = preview.reconcileFinalWithMetadata(finalText).text
                let committedKeys = wordKeys(committed)
                if committedKeys.count > 1 {
                    #expect(wordKeys(reconciled).starts(with: committedKeys), "seed \(seed) mode \(mode): \(reconciled) lost \(committed)")
                }
                #expect(falseTerminatorCount(reconciled) <= falseTerminatorCount(finalText) + 1)
            }
        }
    }

    @Test func cleanupFuzzKeepsEveryContentWordAndDropsFillers() {
        let content = ["hello", "world", "we", "should", "ship", "the", "plan", "tomorrow", "Café", "1,250", "Dr.", "budget"]
        let fillers = ["um", "uh", "erm", "hm", "mhm", "ah"]
        for seed in UInt64(1)...80 {
            var rng = SplitMix64(seed: seed)
            var tokens: [String] = []
            var expected: [String] = []
            let count = 3 + Int.random(in: 0..<15, using: &rng)
            for _ in 0..<count {
                if Int.random(in: 0..<100, using: &rng) < 25 {
                    tokens.append(fillers[Int.random(in: 0..<fillers.count, using: &rng)] + (Int.random(in: 0..<100, using: &rng) < 50 ? "," : ""))
                } else {
                    let word = content[Int.random(in: 0..<content.count, using: &rng)]
                    tokens.append(word)
                    expected.append(word.lowercased().trimmingCharacters(in: .punctuationCharacters))
                }
            }
            let input = tokens.joined(separator: " ")
            let result = SpeechCleanup.cleanWithMetadata(input, corrections: false)
            #expect(!result.appliedVoiceCorrection)
            let outputKeys = wordKeys(result.text)
            let contentKeys = outputKeys.filter { !fillers.contains($0) }
            #expect(contentKeys == expected, "seed \(seed): \(input) -> \(result.text)")
            #expect(!outputKeys.contains(where: { fillers.contains($0) }), "seed \(seed): filler survived \(result.text)")
        }
    }

    @Test func cleanupCommandsOnlyApplyAtClauseStartAndScratchThatOnlyAtEnd() {
        #expect(SpeechCleanup.clean("hello scratch that", corrections: true) == "hello scratch that")
        #expect(SpeechCleanup.clean("hello. scratch that", corrections: true) == "")
        #expect(SpeechCleanup.clean("hello. scratch that world", corrections: true) == "hello. scratch that world")
        #expect(SpeechCleanup.clean("One. Two. Scratch that.", corrections: true) == "One.")
        #expect(SpeechCleanup.clean("we should actually make it blue", corrections: true) == "we should actually make it blue")
        #expect(SpeechCleanup.clean("hello. actually make it blue", corrections: true) == "blue")
    }

    @Test func formattingFuzzReplacesWholeWordsOnly() {
        let dictionary = [
            DictionaryEntry(heardAs: "cat", spelling: "Kat"),
            DictionaryEntry(heardAs: "quick fox", spelling: "QuickFox"),
            DictionaryEntry(heardAs: "api", spelling: "API"),
        ]
        let formatting = TranscriptFormatting(dictionary: dictionary, spokenPrefix: nil)
        #expect(formatting.apply(to: "cat category concatenate cat.") == "Kat category concatenate Kat.")
        #expect(formatting.apply(to: "Cat and a cat") == "Kat and a Kat")
        #expect(formatting.apply(to: "the quick fox and quick foxes") == "the QuickFox and quick foxes")
        #expect(formatting.apply(to: "api and apis and API") == "API and apis and API")

        let noPrefix = TranscriptFormatting(dictionary: [], spokenPrefix: nil)
        #expect(noPrefix.apply(to: "hello period comma tab") == "hello period comma tab")
        let withPrefix = TranscriptFormatting(dictionary: [], spokenPrefix: "literal")
        #expect(withPrefix.apply(to: "hello literal period") == "hello.")
        #expect(withPrefix.apply(to: "hello literal comma world") == "hello, world")
        #expect(withPrefix.apply(to: "literal new line") == "\n")
        #expect(withPrefix.apply(to: "literal camel case my variable name") == "myVariableName")
    }

    @Test @MainActor func streamingWatchdogFlagsSlowLiveTextAndClearsOnCommit() async throws {
        let audio = StopReplayAudio()
        let clock = ManualClock()
        let texts = [
            "one two alpha", "one two beta", "one two gamma", "one two delta", "one two epsilon",
            "one two zeta", "one two eta", "one two theta", "one two iota", "one two kappa",
            "one two kappa delta"
        ]
        let session = DictationSession(
            audio: audio,
            transcriber: SequenceTranscriber(texts: texts),
            previewInterval: .milliseconds(100),
            streamingStallThreshold: .milliseconds(600),
            idleUnloadDelay: nil,
            clock: clock
        )
        session.streamingCommitMode = .wordByWord
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: TranscriptFormatting(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()

        for tick in 0..<10 {
            audio.append(value: 0.2, count: 3_200)
            await clock.tick(by: .milliseconds(100))
            if tick < 5 {
                #expect(!session.streamingStalled, "stalled too early at tick \(tick)")
            }
        }
        #expect(session.streamingStalled, "watchdog never fired after speech with no commits")
        #expect(session.committedTranscript.isEmpty)
        #expect(!session.previewCandidate.isEmpty)
        #expect(session.trace.stalls >= 1)

        audio.append(value: 0.2, count: 3_200)
        await clock.tick(by: .milliseconds(100))
        #expect(session.committedTranscript == "one")
        #expect(!session.streamingStalled, "watchdog stayed on after a commit")
        #expect(session.trace.commitCount == 1)
        #expect(session.trace.firstCommitLatencyMs != nil)
        #expect(session.trace.committedRewrites == 0)
        #expect(session.trace.previewRewrites == 0)

        let previewTask = session.previewTask
        session.stopCapture()
        await previewTask?.value
        session.cancel()
    }

    @Test @MainActor func longSentenceInSentenceModeIsNotAStall() async throws {
        let audio = StopReplayAudio()
        let clock = ManualClock()
        let words = (1...20).map { "word\($0)" }
        let session = DictationSession(
            audio: audio,
            transcriber: SequenceTranscriber(texts: words.indices.map { words[...$0].joined(separator: " ") }),
            previewInterval: .milliseconds(250),
            idleUnloadDelay: nil,
            clock: clock
        )
        session.streamingCommitMode = .bySentence
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: TranscriptFormatting(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        for tick in 0..<16 {
            audio.append(value: 0.2, count: 4_000)
            await clock.tick(by: .milliseconds(250))
            #expect(!session.streamingStalled, "stalled during healthy speech at tick \(tick)")
        }
        #expect(session.committedTranscript.isEmpty)
        session.cancel()
    }

    @Test @MainActor func hungEngineIsReportedAsAStall() async throws {
        let audio = StopReplayAudio()
        let clock = ManualClock()
        let transcriber = HungTranscriber()
        let session = DictationSession(
            audio: audio,
            transcriber: transcriber,
            previewInterval: .milliseconds(10),
            streamingStallThreshold: .milliseconds(60),
            idleUnloadDelay: nil,
            clock: clock
        )
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: TranscriptFormatting(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        audio.append(value: 0.2, count: 3_200)
        clock.advance(by: .milliseconds(10))
        await transcriber.started.wait()
        await clock.waitForSleepers(timeouts: true)
        clock.advance(by: .milliseconds(60))
        await waitUntil { session.streamingStalled }
        #expect(session.streamingStalled)
        session.cancel()
        #expect(!session.streamingStalled)
    }

    @Test @MainActor func failedTranscriptionKeepsTheRecordingUntilARetryWorks() async throws {
        let audio = StopReplayAudio()
        let session = DictationSession(audio: audio, transcriber: FlakyTranscriber(failures: 2), idleUnloadDelay: nil)
        session.livePreviewEnabled = false
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: TranscriptFormatting(dictionary: [], spokenPrefix: nil)))
        audio.append(value: 0.2, count: 16_000)
        await #expect(throws: ParakeetError.self) { _ = try await session.finish() }
        #expect(session.hasHeldRecording)
        await #expect(throws: ParakeetError.self) { _ = try await session.finishHeldRecording() }
        #expect(session.hasHeldRecording)
        guard case .transcript(let entry) = try await session.finishHeldRecording() else {
            Issue.record("retry returned nothing")
            return
        }
        #expect(entry.text == "Recovered text.")
        #expect(!session.hasHeldRecording)
    }

    @Test @MainActor func traceCountsPreviewRewritesButNotCommittedRewrites() async throws {
        let audio = StopReplayAudio()
        let clock = ManualClock()
        let session = DictationSession(
            audio: audio,
            transcriber: SequenceTranscriber(texts: [
                "We should meet at five.",
                "We should meet at five today.",
                "We could meet at five, today after lunch.",
                "We could meet at five, today after lunch instead."
            ]),
            previewInterval: .milliseconds(10),
            streamingStallThreshold: .seconds(10),
            idleUnloadDelay: nil,
            clock: clock
        )
        session.streamingCommitMode = .bySentence
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: TranscriptFormatting(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        for _ in 0..<4 {
            audio.append(value: 0.2, count: 3_200)
            await clock.tick(by: .milliseconds(10))
        }
        #expect(session.trace.previewRewrites == 1)
        #expect(session.trace.committedRewrites == 0)
        #expect(session.committedTranscript.isEmpty)
        #expect(session.trace.weirdnessScore == 1)
        let previewTask = session.previewTask
        session.stopCapture()
        await previewTask?.value
        session.cancel()
    }

    @Test @MainActor func streamingWatchdogClearsOnStopAndCancel() async throws {
        for stop in [true, false] {
            let audio = StopReplayAudio()
            let clock = ManualClock()
            let session = DictationSession(
                audio: audio,
                transcriber: SequenceTranscriber(texts: ["one two alpha", "one two beta", "one two gamma", "one two delta", "one two epsilon", "one two zeta"]),
                previewInterval: .milliseconds(10),
                streamingStallThreshold: .milliseconds(30),
                idleUnloadDelay: nil,
                clock: clock
            )
            session.streamingCommitMode = .wordByWord
            session.model.warmUp()
            await waitUntil { session.model.status == .ready }
            #expect(try session.start(deviceID: nil, destination: .transcript, formatting: TranscriptFormatting(dictionary: [], spokenPrefix: nil)))
            await clock.waitForSleepers()
            for _ in 0..<6 {
                audio.append(value: 0.2, count: 3_200)
                await clock.tick(by: .milliseconds(10))
            }
            #expect(session.streamingStalled)
            let previewTask = session.previewTask
            if stop {
                session.stopCapture()
                await previewTask?.value
                #expect(!session.streamingStalled)
                #expect(session.trace.committedRewrites == 0)
                session.cancel()
            } else {
                session.cancel()
                await previewTask?.value
                #expect(!session.streamingStalled)
                #expect(session.trace.committedRewrites == 0)
            }
        }
    }

    @Test @MainActor func stopAtEveryTwentyMillisecondsNeverDuplicatesLosesOrRewritesText() async throws {
        let words = ["one", "two", "three", "four", "five"]
        let samplesPerWord = 3_200
        let full = words.joined(separator: " ")
        for offsetMs in stride(from: 20, through: 1_000, by: 20) {
            let sampleCount = offsetMs * 16
            let audio = StopReplayAudio()
            let clock = ManualClock()
            let session = DictationSession(
                audio: audio,
                transcriber: PrefixTranscriber(words: words, samplesPerWord: samplesPerWord),
                previewInterval: .milliseconds(10),
                idleUnloadDelay: nil,
                clock: clock
            )
            session.streamingCommitMode = .wordByWord
            session.model.warmUp()
            await waitUntil { session.model.status == .ready }
            var previews: [String] = []
            var commits: [String] = []
            session.onTranscriptPreview = { previews.append($0) }
            session.onCommittedTranscript = { commits.append($0) }
            session.onCommittedVoiceCorrection = { commits.append($0) }
            #expect(try session.start(deviceID: nil, destination: .transcript, formatting: TranscriptFormatting(dictionary: [], spokenPrefix: nil)))
            await clock.waitForSleepers()

            var fed = 0
            while fed < sampleCount {
                let chunk = min(3_200, sampleCount - fed)
                audio.append(value: 0.2, count: chunk)
                fed += chunk
                await clock.tick(by: .milliseconds(10))
            }
            let expectedWords = Array(words.prefix(sampleCount / samplesPerWord))
            let expected = expectedWords.joined(separator: " ")
            let previewTask = session.previewTask
            let final = try await session.finish()
            await previewTask?.value
            let finalText: String
            if case .transcript(let entry) = final {
                finalText = entry.text
            } else {
                finalText = ""
            }
            let finalKeys = wordKeys(finalText)
            #expect(finalText == expected, "offset \(offsetMs)ms: expected \(expected), got \(finalText)")

            let previewCount = previews.count
            let commitCount = commits.count
            await drainMainActor()
            #expect(previews.count == previewCount, "offset \(offsetMs)ms: preview changed after stop")
            #expect(commits.count == commitCount, "offset \(offsetMs)ms: commit changed after stop")

            var shown: [String] = []
            for preview in previews {
                let keys = wordKeys(preview)
                #expect(keys.starts(with: shown), "offset \(offsetMs)ms: preview rewound \(shown) -> \(keys)")
                #expect(finalKeys.starts(with: keys), "offset \(offsetMs)ms: preview \(preview) not a prefix of final \(finalText)")
                shown = keys
            }
            var committedShown: [String] = []
            for commit in commits {
                let keys = wordKeys(commit)
                #expect(keys.starts(with: committedShown), "offset \(offsetMs)ms: commit rewound \(committedShown) -> \(keys)")
                #expect(finalKeys.starts(with: keys), "offset \(offsetMs)ms: commit \(commit) not a prefix of final \(finalText)")
                committedShown = keys
            }
            #expect(finalKeys.count <= wordKeys(full).count)
            #expect(session.liveTranscript.isEmpty)
            #expect(session.committedTranscript.isEmpty)
        }
    }
}

private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
}

private func randomWord(using rng: inout SplitMix64) -> String {
    let bases = [
        "we", "should", "ship", "the", "plan", "tomorrow", "please", "check", "mail", "today",
        "at", "noon", "I", "think", "it", "works", "well", "budget", "timeline", "launch",
        "Dr.", "Mr.", "U.S.", "p.m.", "e.g.", "etc.", "Café", "naïve", "1,250", "2:30", "3.14",
        "hello", "world", "next", "then", "and", "but", "so", "okay", "really", "ready"
    ]
    var word = bases[Int.random(in: 0..<bases.count, using: &rng)]
    if Int.random(in: 0..<100, using: &rng) < 8 {
        word = word.prefix(1).uppercased() + word.dropFirst()
    }
    return word
}

private func wordKeys(_ text: String) -> [String] {
    text.split(whereSeparator: \.isWhitespace)
        .map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() }
        .filter { !$0.isEmpty }
}

private func falseTerminatorCount(_ text: String) -> Int {
    let words = text.split(whereSeparator: \.isWhitespace)
    guard words.count > 1 else { return 0 }
    let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "vs", "etc", "st", "inc", "ltd", "co", "corp",
        "fig", "no", "vol", "rev", "approx"
    ]
    var count = 0
    for i in 0..<(words.count - 1) {
        let word = words[i]
        guard let last = word.last, ".?!".contains(last) else { continue }
        if word.hasSuffix("..") { continue }
        if last == "." {
            let stripped = word.dropLast()
            if stripped.count <= 1 || stripped.contains(".") || abbreviations.contains(stripped.lowercased()) { continue }
        }
        guard let nextLetter = words[i + 1].first(where: \.isLetter) else { continue }
        if nextLetter.isLowercase { count += 1 }
    }
    return count
}

private struct PrefixTranscriber: DictationTranscriber {
    let words: [String]
    let samplesPerWord: Int
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        let count = samples.count / samplesPerWord
        return TranscriptionResult(
            text: words.prefix(count).joined(separator: " "),
            audioDurationSeconds: Double(samples.count) / 16_000,
            inferenceDurationSeconds: 0.01,
            tokenCount: count
        )
    }
}

@MainActor
private final class StopReplayAudio: DictationAudio {
    var onLevelsUpdate: (@Sendable ([Float], Double) -> Void)?
    private var samples: [Float] = []

    func append(value: Float, count: Int) {
        samples.append(contentsOf: repeatElement(value, count: count))
    }

    func start(deviceID: AudioInputDevice.ID?) throws {}
    func previewSamples(from offset: Int, since count: Int) -> (samples: [Float], count: Int)? {
        guard count < samples.count else { return nil }
        return (Array(samples.dropFirst(offset)), samples.count)
    }
    func setMuted(_ muted: Bool) {}
    func stop() -> [Float] { samples }
    func cancel() { samples.removeAll() }
}

private actor SequenceTranscriber: DictationTranscriber {
    private let texts: [String]
    private var index = 0
    init(texts: [String]) { self.texts = texts }
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        let text = texts[min(index, texts.count - 1)]
        index += 1
        return TranscriptionResult(
            text: text,
            audioDurationSeconds: Double(samples.count) / 16_000,
            inferenceDurationSeconds: 0.01,
            tokenCount: text.split(separator: " ").count
        )
    }
}

private struct HungTranscriber: DictationTranscriber {
    let started = Wakeup()
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        started.fire()
        try await Task.sleep(for: .seconds(3_600))
        throw CancellationError()
    }
}

private actor FlakyTranscriber: DictationTranscriber {
    private var failures: Int
    init(failures: Int) { self.failures = failures }
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        if failures > 0 {
            failures -= 1
            throw ParakeetError.missingModelOutput("encoder")
        }
        return TranscriptionResult(text: "Recovered text.", audioDurationSeconds: 1, inferenceDurationSeconds: 0.01, tokenCount: 2)
    }
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct StoppedPreviewTraceTests {
    @Test func stoppingDuringAPassDoesNotCountACommit() async throws {
        let audio = StopReplayAudio()
        let clock = ManualClock()
        let transcriber = HoldingTranscriber()
        let session = DictationSession(audio: audio, transcriber: transcriber, previewInterval: .milliseconds(10),
                                       idleUnloadDelay: nil, clock: clock)
        session.streamingCommitMode = .wordByWord
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: .init(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        for _ in 0..<3 {
            audio.append(value: 0.2, count: 3_200)
            await clock.tick(by: .milliseconds(10))
        }
        #expect(!session.committedTranscript.isEmpty)
        let commits = session.trace.commitCount

        await transcriber.holdNextCall()
        audio.append(value: 0.2, count: 3_200)
        clock.advance(by: .milliseconds(10))
        await transcriber.entered.wait()
        let previewTask = session.previewTask
        session.cancel()
        transcriber.release.fire()
        await previewTask?.value
        #expect(session.trace.commitCount == commits)
    }
}

private actor HoldingTranscriber: DictationTranscriber {
    let entered = Wakeup()
    let release = Wakeup()
    private var holding = false
    func holdNextCall() { holding = true }
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        if holding {
            entered.fire()
            await release.wait()
        }
        return TranscriptionResult(text: "one two three", audioDurationSeconds: 1, inferenceDurationSeconds: 0.01, tokenCount: 3)
    }
}
