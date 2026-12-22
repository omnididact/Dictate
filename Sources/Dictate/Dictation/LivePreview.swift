import Foundation
import Observation
import OSLog
import ParakeetCore

/// What the live preview has worked out about a recording. The final pass starts from it,
/// so it only transcribes what the preview had not finished.
struct PreviewDraft {
    var stabilizer: PreviewStabilizer
    fileprivate var offset = 0
    private var words: [String] = []
    private var inferenceSeconds = 0.0
    fileprivate var tail: (count: Int, result: TranscriptionResult)?

    init(commitMode: StreamingCommitMode) {
        stabilizer = PreviewStabilizer(commitMode: commitMode)
    }

    /// Freezes a full chunk so later passes start after it.
    fileprivate mutating func commit(_ chunk: TranscriptionResult) {
        words = Self.merge(words, chunk.text)
        offset += ParakeetEngine.chunkStepSamples
        inferenceSeconds += chunk.inferenceDurationSeconds
        tail = nil
    }

    fileprivate func text(endingWith result: TranscriptionResult) -> String {
        offset == 0 ? result.text : Self.merge(words, result.text).joined(separator: " ")
    }

    private static func merge(_ words: [String], _ text: String) -> [String] {
        ParakeetEngine.mergeOverlappingWords(existing: words, incoming: text.split(separator: " ").map(String.init))
    }

    /// The raw text of the whole recording.
    @MainActor
    func transcribe(_ samples: [Float], with use: SpeechModel.Use) async throws -> (text: String, inferenceSeconds: Double) {
        var completed = self
        let result: TranscriptionResult
        if let tail = completed.tail, tail.count == samples.count {
            result = tail.result
        } else if completed.offset == 0 {
            result = try await use.transcribe(samples: samples)
        } else {
            while samples.count - completed.offset > ParakeetEngine.maxChunkSamples {
                let range = completed.offset..<(completed.offset + ParakeetEngine.maxChunkSamples)
                completed.commit(try await use.transcribe(samples: Array(samples[range])))
                try Task.checkCancellation()
            }
            result = try await use.transcribe(samples: Array(samples[completed.offset...]))
        }
        try Task.checkCancellation()
        return (
            completed.text(endingWith: result).trimmingCharacters(in: .whitespacesAndNewlines),
            completed.inferenceSeconds + result.inferenceDurationSeconds
        )
    }

    /// Fits the final text to what the preview already committed. A voice correction replaces it outright.
    func merge(_ final: TranscriptFormatting.Result) -> (text: String, replacedSingleWordOnset: Bool) {
        if final.appliedVoiceCorrection { return (final.text, false) }
        return stabilizer.reconcileFinalWithMetadata(final.text)
    }
}

/// The live preview of one recording: it reads the microphone's audio on a timer, transcribes it
/// and publishes the text as it settles. `PreviewPacing` decides what each tick does.
@Observable
@MainActor
final class LivePreview {
    static let failureLimit = 5
    private static let minNewSamples = (ParakeetEngine.sampleRate * 3) / 20
    private static let energyThresholdSquared: Float = 1e-6

    private(set) var liveTranscript = ""
    private(set) var committedTranscript = ""
    private(set) var inProgressTranscript = ""
    /// Set when the preview has failed several times in a row; cleared by the next success.
    private(set) var failure: String?
    private(set) var stalled = false
    @ObservationIgnored private(set) var trace = DictationTrace()
    @ObservationIgnored private(set) var draft: PreviewDraft
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var consecutiveFailures = 0

    var commitMode: StreamingCommitMode {
        didSet { draft.stabilizer.commitMode = commitMode }
    }
    var candidate: String { draft.stabilizer.candidate }

    private let interval: Duration
    private let stallThreshold: Duration
    private let clock: any Clock<Duration>
    private let publish: @MainActor (PreviewStabilizer.Update) -> Void
    private let logger = Logger(subsystem: "io.github.omnididact.Dictate", category: "Dictation")

    init(
        interval: Duration,
        stallThreshold: Duration,
        clock: any Clock<Duration>,
        commitMode: StreamingCommitMode,
        publish: @escaping @MainActor (PreviewStabilizer.Update) -> Void
    ) {
        self.interval = interval
        self.stallThreshold = stallThreshold
        self.clock = clock
        self.commitMode = commitMode
        self.draft = PreviewDraft(commitMode: commitMode)
        self.publish = publish
    }

    static func hasVoiceActivity(in samples: [Float], trailingCount: Int) -> Bool {
        let count = min(trailingCount, samples.count)
        guard count > 0 else { return false }
        let start = samples.count - count
        var energy: Float = 0
        for i in start..<samples.count {
            let sample = samples[i]
            energy += sample * sample
        }
        return (energy / Float(count)) >= energyThresholdSquared
    }

    /// `formatting` is read on every pass because it can change mid-recording; nil leaves the text raw.
    func start(
        audio: any DictationAudio,
        use: SpeechModel.Use,
        formatting: @escaping @MainActor () -> TranscriptFormatting?
    ) {
        task?.cancel()
        let clock = clock
        start(audio: audio, use: use, formatting: formatting, on: clock)
    }

    /// Stops listening but keeps the draft and the text on screen.
    func pause() {
        task?.cancel()
        task = nil
        watchdog?.cancel()
        stalled = false
    }

    /// Stops and clears the text. Chunks already transcribed are kept for the final pass.
    func reset() {
        pause()
        draft.stabilizer = PreviewStabilizer(commitMode: commitMode)
        liveTranscript = ""
        committedTranscript = ""
        inProgressTranscript = ""
    }

    private func start<C: Clock<Duration>>(
        audio: any DictationAudio,
        use: SpeechModel.Use,
        formatting: @escaping @MainActor () -> TranscriptFormatting?,
        on clock: C
    ) {
        let interval = interval
        let stallThreshold = stallThreshold
        task = Task { [weak self] in
            let start = clock.now
            var previousCount = self?.draft.offset ?? 0
            var pacing = PreviewPacing(stallThreshold: stallThreshold)
            var next = start.advanced(by: interval)
            var lastCommit = Duration.zero
            while !Task.isCancelled {
                try? await clock.sleep(until: next, tolerance: nil)
                guard !Task.isCancelled, let self else { return }
                let committedBefore = draft.stabilizer.committed
                let candidateBefore = draft.stabilizer.candidate
                if pacing.isStalled(at: start.duration(to: clock.now), unconfirmed: draft.stabilizer.hasUnconfirmedCandidate) {
                    setStalled(true)
                }
                let tailCount = max(0, previousCount - draft.offset)
                next = clock.now.advanced(by: DictationSession.adaptivePreviewInterval(base: interval, tailSampleCount: tailCount))

                var transcribed = false
                if use.isReady {
                    let snapshot = audio.previewSamples(from: draft.offset, since: previousCount)
                    let newCount = (snapshot?.count ?? previousCount) - previousCount
                    let isEnough = snapshot != nil && newCount >= Self.minNewSamples
                    let heard: PreviewPacing.Heard =
                        if let snapshot, isEnough, Self.hasVoiceActivity(in: snapshot.samples, trailingCount: newCount) {
                            .speech
                        } else if newCount > 0 {
                            .quiet
                        } else {
                            .nothing
                        }
                    let step = pacing.step(heard, unconfirmed: draft.stabilizer.hasUnconfirmedCandidate)
                    // A short tail stays unread until it is long enough, unless a pass takes it now.
                    if let snapshot, isEnough || step == .transcribe(settling: true) { previousCount = snapshot.count }
                    switch step {
                    case .wait:
                        break
                    case .settle(let addPeriod):
                        send(draft.stabilizer.settleStep(commitTrailingPeriod: addPeriod))
                    case .transcribe(let settling):
                        guard let snapshot else { break }
                        transcribed = true
                        // The loop waits for the engine, so a hung pass has to be noticed from outside it.
                        let deadline = start.advanced(by: pacing.stallDeadline)
                        watchdog = Task { [weak self] in
                            // A sleep with a tolerance is a timeout, not a tick: the tests' clock relies on that.
                            try? await clock.sleep(until: deadline, tolerance: .zero)
                            guard !Task.isCancelled else { return }
                            self?.setStalled(true)
                        }
                        let succeeded = await runPass(snapshot, with: use, formatting: formatting(), settled: settling)
                        watchdog?.cancel()
                        pacing.passEnded(succeeded: succeeded, settling: settling,
                                         unconfirmed: draft.stabilizer.hasUnconfirmedCandidate)
                    }
                }

                // Stopping mid-pass clears the text; that is not a commit.
                guard !Task.isCancelled else { return }
                let now = start.duration(to: clock.now)
                let committed = draft.stabilizer.committed != committedBefore
                if committed {
                    let elapsed = DictationTrace.milliseconds(now)
                    if trace.firstCommitLatencyMs == nil { trace.firstCommitLatencyMs = elapsed }
                    trace.maxCommitGapMs = max(trace.maxCommitGapMs, DictationTrace.milliseconds(now - lastCommit))
                    trace.commitCount += 1
                    lastCommit = now
                }
                let progressed = pacing.tickEnded(
                    at: now,
                    transcribed: transcribed,
                    committed: committed,
                    revisedSentence: draft.stabilizer.commitMode == .bySentence && draft.stabilizer.candidate != candidateBefore,
                    unconfirmed: draft.stabilizer.hasUnconfirmedCandidate
                )
                if progressed { setStalled(false) }
            }
        }
    }

    private func runPass(
        _ snapshot: (samples: [Float], count: Int),
        with use: SpeechModel.Use,
        formatting: TranscriptFormatting?,
        settled: Bool
    ) async -> Bool {
        do {
            var start = 0
            let chunk = ParakeetEngine.maxChunkSamples
            while snapshot.samples.count - start > chunk {
                let frozen = try await use.transcribe(
                    samples: Array(snapshot.samples[start..<start + chunk])
                )
                try Task.checkCancellation()
                draft.commit(frozen)
                start += ParakeetEngine.chunkStepSamples
            }
            let samples = start == 0 ? snapshot.samples : Array(snapshot.samples[start...])
            let result = try await use.transcribe(samples: samples)
            try Task.checkCancellation()
            draft.tail = (snapshot.count, result)
            let text = draft.text(endingWith: result).trimmingCharacters(in: .whitespacesAndNewlines)
            let formatted = formatting?.applyWithMetadata(to: text)
                ?? TranscriptFormatting.Result(text: text, appliedVoiceCorrection: false)
            send(draft.stabilizer.observeStep(
                formatted.text,
                settled: settled,
                appliedVoiceCorrection: formatted.appliedVoiceCorrection
            ))
            consecutiveFailures = 0
            if failure != nil { failure = nil }
            return true
        } catch {
            if Task.isCancelled { return true }
            trace.previewFailures += 1
            consecutiveFailures += 1
            if consecutiveFailures >= Self.failureLimit, failure == nil {
                logger.error("Live preview failed \(self.consecutiveFailures, privacy: .public) times: \(error.localizedDescription, privacy: .public)")
                failure = "Live preview isn’t working. Your text will appear when you stop."
            }
            return false
        }
    }

    private func send(_ update: PreviewStabilizer.Update) {
        guard update.confirmed != nil || update.committed != nil else { return }
        let previousLive = DictationTrace.keys(liveTranscript)
        let previousCommitted = committedTranscript
        liveTranscript = draft.stabilizer.confirmed
        committedTranscript = draft.stabilizer.committed
        inProgressTranscript = draft.stabilizer.inProgress
        let nextLive = DictationTrace.keys(liveTranscript)
        if nextLive.count < previousLive.count || zip(previousLive, nextLive).contains(where: { $0 != $1 }) {
            trace.previewRewrites += 1
        }
        if !update.isVoiceCorrection, !committedTranscript.hasPrefix(previousCommitted) {
            trace.committedRewrites += 1
        }
        publish(update)
    }

    private func setStalled(_ value: Bool) {
        guard stalled != value else { return }
        stalled = value
        if value { trace.stalls += 1 }
    }
}
