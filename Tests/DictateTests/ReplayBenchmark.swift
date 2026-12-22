import AVFoundation
import Foundation
import Testing
@testable import Dictate
@testable import ParakeetCore

@MainActor
struct ReplayBenchmark {
    @Test func wordErrorsMatchHandComputedExample() {
        #expect(wordErrors(benchWords("The quick brown fox jumps."), benchWords("the quick, brown box jumped over")) == 3)
        #expect(wordErrors(benchWords("a b c"), benchWords("a c")) == 1)
        #expect(benchWords("It's 1,250 Mock-ups\tat 2:30 p.m.") == ["its", "1250", "mockups", "at", "230", "pm"])
        #expect(falseTerminators("So I went? to the store. and then, at 2 p.m. we left! Fine.") == 2)
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["DICTATE_BENCH"] == "1"),
        .timeLimit(.minutes(30))
    )
    func replayCorpus() async throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let corpus = env["DICTATE_BENCH_CORPUS"].map { URL(fileURLWithPath: $0) } ?? root.appending(path: "bench/corpus")
        let ids = try FileManager.default.contentsOfDirectory(atPath: corpus.path)
            .filter { $0.hasSuffix(".wav") }
            .map { String($0.dropLast(4)) }
            .sorted()
        try #require(!ids.isEmpty, "No clips in \(corpus.path). Run scripts/make_corpus.sh first.")

        let modelName = env["DICTATE_BENCH_MODEL"] ?? "v2"
        let model = try #require(ParakeetModel.byName[modelName], "DICTATE_BENCH_MODEL must be one of \(ParakeetModel.byName.keys.sorted())")
        let audio = ReplayAudio()
        let session = DictationSession(audio: audio, transcriber: ParakeetEngine(model: model, modelsRoot: ModelDownload.modelsRoot), idleUnloadDelay: nil)
        session.streamingCommitMode = .wordByWord
        let gate = MicProximityMode.balanced.gateParameters(calibratedVoiceDB: nil)
        session.voiceGatePower = gate.minPower
        session.voiceFloorMultiplier = gate.floorMultiplier
        session.model.warmUp()
        while session.model.status == .loading { try await Task.sleep(for: .milliseconds(50)) }
        try #require(session.model.status == .ready, "Parakeet did not load: \(session.model.status)")

        let run = Int(env["DICTATE_BENCH_RUN"] ?? "") ?? 1
        var results: [ClipResult] = []
        for id in ids {
            results.append(await replay(id, corpus: corpus, session: session, audio: audio))
            try await Task.sleep(for: .milliseconds(300))
        }

        let ok = results.filter { $0.error == nil }
        let firsts = ok.compactMap(\.firstCommitMs)
        let finals = ok.compactMap(\.finalLatencyMs)
        let summary: [String: Any] = [
            "summary": true,
            "run": run,
            "clips_run": results.count,
            "clips_errored": results.count - ok.count,
            "corpus_wer": Double(results.map(\.wordErrors).reduce(0, +)) / Double(max(1, results.map(\.refWords).reduce(0, +))),
            "first_commit_p50_ms": percentile(firsts, 0.5),
            "first_commit_p90_ms": percentile(firsts, 0.9),
            "final_latency_p50_ms": percentile(finals, 0.5),
            "final_latency_p90_ms": percentile(finals, 0.9),
            "preview_rewrites": results.map(\.previewRewrites).reduce(0, +),
            "clips_committed_live": ok.filter(\.committedLive).count,
            "prefix_violations": ok.filter { !$0.committedIsPrefixOfFinal }.count,
            "final_punct_fixes": ok.filter(\.finalFixedCommittedPunctuation).count,
            "committed_false_terminators": ok.map(\.committedFalseTerminators).reduce(0, +),
            "final_false_terminators": ok.map(\.finalFalseTerminators).reduce(0, +),
            "weirdness_score": ok.map(\.weirdnessScore).reduce(0, +),
            "stalls": ok.map(\.traceStalls).reduce(0, +),
            "committed_rewrites": ok.map(\.traceCommittedRewrites).reduce(0, +),
            "preview_failures": ok.map(\.tracePreviewFailures).reduce(0, +),
        ]
        let lines = (results.map { $0.json(run: run) } + [summary]).map { jsonLine($0.merging(["model": modelName]) { $1 }) }
        lines.forEach { print($0) }
        if let out = env["DICTATE_BENCH_OUT"] {
            let url = URL(fileURLWithPath: out)
            if !FileManager.default.fileExists(atPath: out) { FileManager.default.createFile(atPath: out, contents: nil) }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
            try handle.close()
        }

        #expect(ok.count > 0, "Every clip errored: the harness is broken, not the baseline.")
        #expect(results.contains { !$0.finalText.isEmpty }, "Every final_text is empty: the harness is broken.")
    }

    private func replay(_ id: String, corpus: URL, session: DictationSession, audio: ReplayAudio) async -> ClipResult {
        var result = ClipResult(id: id)
        do {
            let reference = try String(contentsOf: corpus.appending(path: "\(id).txt"), encoding: .utf8)
            result.refWords = benchWords(reference).count
            defer { result.wordErrors = wordErrors(benchWords(reference), benchWords(result.finalText)) }
            audio.clip = try loadClip(corpus.appending(path: "\(id).wav"))

            var firstCommit: ContinuousClock.Instant?
            var committed = ""
            var shown: [String] = []
            var rewrites = 0
            session.onCommittedTranscript = { text in
                if firstCommit == nil, !text.isEmpty { firstCommit = .now }
                committed = text
            }
            session.onCommittedVoiceCorrection = session.onCommittedTranscript
            session.onTranscriptPreview = { text in
                let words = benchWords(text)
                if words.count < shown.count || zip(shown, words).contains(where: { $0 != $1 }) { rewrites += 1 }
                shown = words
            }
            defer {
                session.onCommittedTranscript = nil
                session.onCommittedVoiceCorrection = nil
                session.onTranscriptPreview = nil
            }

            let formatting = TranscriptFormatting(dictionary: [], spokenPrefix: nil)
            guard try session.start(deviceID: nil, destination: .transcript, formatting: formatting),
                  let playback = audio.playback, let clipStart = audio.startedAt else {
                throw BenchFailure(description: "session refused to start")
            }
            let clipEnd = await playback.value
            let outcome = try await session.finish()
            let finalAt = ContinuousClock.now
            guard case .transcript(let entry) = outcome else {
                throw BenchFailure(description: "finish returned no transcript")
            }
            result.finalText = entry.text
            result.finalLatencyMs = milliseconds(finalAt - clipEnd)
            result.firstCommitMs = milliseconds((firstCommit ?? finalAt) - clipStart) - 500
            result.committedLive = firstCommit != nil
            let committedWords = benchWords(committed)
            result.committedIsPrefixOfFinal = benchWords(entry.text).starts(with: committedWords)
            result.finalFixedCommittedPunctuation = result.committedIsPrefixOfFinal && !entry.text.hasPrefix(committed)
            result.committedFalseTerminators = falseTerminators(committed)
            result.finalFalseTerminators = falseTerminators(entry.text)
            result.previewRewrites = rewrites
            let trace = session.trace
            result.traceStalls = trace.stalls
            result.traceCommittedRewrites = trace.committedRewrites
            result.tracePreviewFailures = trace.previewFailures
            result.weirdnessScore = trace.weirdnessScore
                + result.committedFalseTerminators * 5
                + (result.committedIsPrefixOfFinal ? 0 : 20)
                + (result.finalFixedCommittedPunctuation ? 1 : 0)
                + result.finalFalseTerminators * 2
        } catch {
            session.cancel()
            result.error = "\(error)"
        }
        return result
    }
}

@MainActor
private final class ReplayAudio: DictationAudio {
    var onLevelsUpdate: (@Sendable ([Float], Double) -> Void)?
    var onSpectrumUpdate: (@Sendable (AudioSpectrum) -> Void)?
    var clip: [Float] = []
    private(set) var startedAt: ContinuousClock.Instant?
    private(set) var playback: Task<ContinuousClock.Instant, Never>?
    private let buffer = SampleBuffer()
    private var minPower: Float = 0.00001
    private var floorMultiplier: Float = 5.0

    func setVoiceGate(minPower: Float, floorMultiplier: Float) {
        self.minPower = minPower
        self.floorMultiplier = floorMultiplier
    }

    func start(deviceID: AudioInputDevice.ID?) throws {
        buffer.reset()
        let clip = clip, buffer = buffer, minPower = minPower, floorMultiplier = floorMultiplier
        let onLevels = onLevelsUpdate, onSpectrum = onSpectrumUpdate
        let start = ContinuousClock.now
        startedAt = start
        playback = Task.detached(priority: .userInitiated) {
            let meter = SpeechMeter(minPowerThreshold: minPower, floorMultiplier: floorMultiplier)
            var released = 0
            var tick = 0
            while released < clip.count, !Task.isCancelled {
                tick += 1
                try? await Task.sleep(until: start + .milliseconds(20 * tick), clock: .continuous)
                let due = min(clip.count, tick * 320)
                if let version = buffer.activeCaptureVersion() {
                    clip[released..<due].withUnsafeBufferPointer { samples in
                        let before = meter.voicedFrames
                        let levels = meter.levels(in: samples)
                        if let total = buffer.append(samples, version: version, voiceFrames: meter.voicedFrames - before) {
                            onLevels?(levels, Double(total) / 16_000)
                            onSpectrum?(meter.spectrum)
                        }
                    }
                }
                released = due
            }
            return ContinuousClock.now
        }
    }

    func previewSamples(from offset: Int, since count: Int) -> (samples: [Float], count: Int)? {
        buffer.recentIfChanged(from: offset, since: count)
    }

    func setMuted(_ muted: Bool) { buffer.setMuted(muted) }

    func stop() -> [Float] {
        playback?.cancel()
        return buffer.drain()
    }

    func cancel() {
        playback?.cancel()
        buffer.reset()
    }
}

private struct ClipResult {
    let id: String
    var refWords = 0
    var finalText = ""
    var wordErrors = 0
    var firstCommitMs: Int?
    var finalLatencyMs: Int?
    var previewRewrites = 0
    var committedLive = false
    var committedIsPrefixOfFinal = true
    var finalFixedCommittedPunctuation = false
    var committedFalseTerminators = 0
    var finalFalseTerminators = 0
    var traceStalls = 0
    var traceCommittedRewrites = 0
    var tracePreviewFailures = 0
    var weirdnessScore = 0
    var error: String?

    func json(run: Int) -> [String: Any] {
        [
            "run": run,
            "id": id,
            "ref_words": refWords,
            "final_text": finalText,
            "final_word_errors": wordErrors,
            "first_commit_ms": orNull(firstCommitMs),
            "final_latency_ms": orNull(finalLatencyMs),
            "preview_rewrites": previewRewrites,
            "committed_live": committedLive,
            "committed_is_prefix_of_final": committedIsPrefixOfFinal,
            "final_fixed_committed_punctuation": finalFixedCommittedPunctuation,
            "committed_false_terminators": committedFalseTerminators,
            "final_false_terminators": finalFalseTerminators,
            "weirdness_score": weirdnessScore,
            "stalls": traceStalls,
            "committed_rewrites": traceCommittedRewrites,
            "preview_failures": tracePreviewFailures,
            "error": orNull(error),
        ]
    }
}

private struct BenchFailure: Error, CustomStringConvertible {
    let description: String
}

private func benchWords(_ text: String) -> [String] {
    text.lowercased()
        .replacingOccurrences(of: "[^\\p{L}\\p{N}\\s]", with: "", options: .regularExpression)
        .split(whereSeparator: \.isWhitespace)
        .map(String.init)
}

/// Sentence ends ("?", "!", ".") followed by a lower-case word: a guessed mark that speech ran on past.
/// Abbreviations such as "p.m." and "e.g." are not counted.
private func falseTerminators(_ text: String) -> Int {
    let pattern = #"(?<![\p{L}.])\p{L}{2,}[.?!]+\s+\p{Ll}"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return 0 }
    return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
}

private func wordErrors(_ reference: [String], _ hypothesis: [String]) -> Int {
    var row = Array(0...hypothesis.count)
    for (i, word) in reference.enumerated() {
        var diagonal = row[0]
        row[0] = i + 1
        for (j, candidate) in hypothesis.enumerated() {
            let substitution = diagonal + (word == candidate ? 0 : 1)
            diagonal = row[j + 1]
            row[j + 1] = min(substitution, row[j] + 1, diagonal + 1)
        }
    }
    return row[hypothesis.count]
}

private func loadClip(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    guard format.sampleRate == Double(ParakeetEngine.sampleRate), format.channelCount == 1 else {
        throw BenchFailure(description: "\(url.lastPathComponent) must be 16 kHz mono: sox in.wav -r 16000 -c 1 -b 16 out.wav")
    }
    guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
        throw BenchFailure(description: "could not allocate a buffer for \(url.lastPathComponent)")
    }
    try file.read(into: pcm)
    guard let channel = pcm.floatChannelData?[0] else {
        throw BenchFailure(description: "\(url.lastPathComponent) did not decode to float samples")
    }
    return Array(UnsafeBufferPointer(start: channel, count: Int(pcm.frameLength)))
}

private func orNull<T>(_ value: T?) -> Any {
    if let value { return value }
    return NSNull()
}

private func milliseconds(_ duration: Duration) -> Int {
    Int((duration / .milliseconds(1)).rounded())
}

private func percentile(_ values: [Int], _ p: Double) -> Any {
    guard !values.isEmpty else { return NSNull() }
    let sorted = values.sorted()
    return sorted[max(0, Int((p * Double(sorted.count)).rounded(.up)) - 1)]
}

private func jsonLine(_ object: [String: Any]) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    return String(decoding: data, as: UTF8.self)
}
