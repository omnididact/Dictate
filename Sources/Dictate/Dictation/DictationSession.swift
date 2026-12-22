import Foundation
import Observation
import OSLog
import ParakeetCore

@MainActor
protocol DictationAudio: AnyObject {
    var onLevelsUpdate: (@Sendable ([Float], Double) -> Void)? { get set }
    var onSpectrumUpdate: (@Sendable (AudioSpectrum) -> Void)? { get set }
    var onConfigurationLost: (() -> Void)? { get set }
    func start(deviceID: AudioInputDevice.ID?) throws
    func setVoiceGate(minPower: Float, floorMultiplier: Float)
    func previewSamples(from offset: Int, since count: Int) -> (samples: [Float], count: Int)?
    func setMuted(_ muted: Bool)
    func stop() -> [Float]
    func cancel()
}

extension DictationAudio {
    var onSpectrumUpdate: (@Sendable (AudioSpectrum) -> Void)? {
        get { nil }
        set {}
    }

    var onConfigurationLost: (() -> Void)? {
        get { nil }
        set {}
    }

    func setVoiceGate(minPower: Float, floorMultiplier: Float) {}
}

extension AudioRecorder: DictationAudio {}

protocol DictationTranscriber: Sendable {
    func warmUp() async throws
    func transcribe(samples: [Float]) async throws -> TranscriptionResult
    func unload() async
}

extension ParakeetEngine: DictationTranscriber {}

@Observable
@MainActor
final class DictationSession {
    enum Destination: Equatable {
        case transcript
        case dictionaryAlias(UUID)
    }

    enum Outcome {
        case transcript(TranscriptionEntry)
        case dictionaryAlias(UUID, String)
    }

    private struct Capture {
        let id = UUID()
        let destination: Destination
        var formatting: TranscriptFormatting
    }

    /// Everything needed to transcribe a recording after the microphone has closed.
    private struct PendingTranscription {
        let capture: Capture
        let samples: [Float]
        let stabilizer: PreviewStabilizer
        let cache: PreviewCache
    }

    enum Failure: String, LocalizedError {
        case modelUnavailable = "Parakeet could not load. Check Settings."
        case modelLoadTimedOut = "The voice model is still loading. Your recording was kept and will be copied when it’s ready."

        var errorDescription: String? { rawValue }
    }

    static let defaultPreviewInterval: Duration = .milliseconds(180)
    /// nil keeps the model loaded, so pressing the dictation key never waits for a reload.
    static let defaultIdleUnloadDelay: Duration? = nil
    static let warmUpTimeout: Duration = .seconds(20)
    static let previewFailureLimit = 5
    static let defaultStreamingStallThreshold: Duration = .seconds(2.5)
    private static let previewMinNewSamples = (ParakeetEngine.sampleRate * 3) / 20
    static let longSilencePeriodIdleTicks = 10
    private static let previewEnergyThresholdSquared: Float = 1e-6

    static func adaptivePreviewInterval(base: Duration, tailSampleCount: Int) -> Duration {
        let tailSeconds = Double(tailSampleCount) / Double(ParakeetEngine.sampleRate)
        if tailSeconds >= 9.0 {
            return (base * 5) / 3
        }
        if tailSeconds >= 4.0 {
            return (base * 4) / 3
        }
        return base
    }

    var modelPath: String { (transcriber as? ParakeetEngine)?.modelDirectory.path ?? "" }
    private(set) var modelStatus: ModelStatus = .loading
    private(set) var waveformLevels = Array(repeating: Float.zero, count: AudioRecorder.waveformBarCount)
    private(set) var audioSpectrum: AudioSpectrum = .rest
    private(set) var recordingDuration: Double = 0
    private(set) var recordingSeconds: Int = 0
    @ObservationIgnored private var preview = PreviewStabilizer()
    var previewCandidate: String { preview.candidate }
    private(set) var liveTranscript = ""
    private(set) var committedTranscript = ""
    private(set) var inProgressTranscript = ""
    private(set) var isMuted = false
    /// Set when live preview has failed several times in a row; cleared by the next success or capture.
    private(set) var previewFailure: String?
    private(set) var streamingStalled = false
    @ObservationIgnored private(set) var trace = DictationTrace()
    private(set) var lastFinishAppliedVoiceCorrection = false
    private(set) var lastFinishRefinedSingleWord = false

    var livePreviewEnabled: Bool = true {
        didSet {
            guard livePreviewEnabled != oldValue else { return }
            if livePreviewEnabled {
                if let capture, stoppedSamples == nil { startPreview(for: capture) }
            } else {
                endPreview()
            }
        }
    }

    var idleUnloadDelay: Duration? {
        didSet {
            guard idleUnloadDelay != oldValue else { return }
            if idleUnloadDelay == nil {
                cancelIdleUnload()
            } else {
                scheduleIdleUnloadIfNeeded()
            }
        }
    }

    var destination: Destination? { capture?.destination }
    /// True from Stop until `finish()` takes the recording: the microphone is closed but the text isn't ready.
    var isCaptureStopped: Bool { stoppedSamples != nil }
    /// A recording kept because it could not be transcribed; see `finishHeldRecording()`.
    var hasHeldRecording: Bool { heldTranscription != nil }
    var silenceTimeout: Double = 0
    var voiceGatePower: Float = 0.00001
    var voiceFloorMultiplier: Float = 5.0
    var streamingCommitMode: StreamingCommitMode = .bySentence {
        didSet {
            preview.commitMode = streamingCommitMode
        }
    }
    var onPause: (() -> Void)?
    @ObservationIgnored var onMeterLevelsConsumed: ((Double) -> Void)?
    var onAudioDeviceLost: (() -> Void)?
    var onPreviewChanged: (() -> Void)?
    private var lastSpeechTime: Double?
    var onCaptureEnded: (() -> Void)?
    var onTranscriptPreview: ((String) -> Void)?
    var onCommittedTranscript: ((String) -> Void)?
    var onCommittedVoiceCorrection: ((String) -> Void)?

    private let audio: any DictationAudio
    private let transcriber: any DictationTranscriber
    private let previewInterval: Duration
    private let streamingStallThreshold: Duration
    private let clock: any Clock<Duration>
    private var capture: Capture?
    private struct PreviewCache {
        var offset = 0
        var words: [String] = []
        var inferenceSeconds = 0.0
        var tail: (count: Int, result: TranscriptionResult)?

        mutating func commit(_ chunk: TranscriptionResult) {
            words = Self.merge(words, chunk.text)
            offset += ParakeetEngine.chunkStepSamples
            inferenceSeconds += chunk.inferenceDurationSeconds
            tail = nil
        }

        func text(endingWith result: TranscriptionResult) -> String {
            offset == 0 ? result.text : Self.merge(words, result.text).joined(separator: " ")
        }

        private static func merge(_ words: [String], _ text: String) -> [String] {
            ParakeetEngine.mergeOverlappingWords(existing: words, incoming: text.split(separator: " ").map(String.init))
        }
    }

    private var cache = PreviewCache()
    private var isFinishing = false
    @ObservationIgnored private var heldRetries = 0
    @ObservationIgnored private var stoppedSamples: [Float]?
    private var heldTranscription: PendingTranscription?
    @ObservationIgnored private var consecutivePreviewFailures = 0
    private var warmUpTask: Task<Void, Never>?
    @ObservationIgnored private var isUnloading = false
    private(set) var previewTask: Task<Void, Never>?
    private var idleUnloadTask: Task<Void, Never>?
    @ObservationIgnored private var memoryPressure: MemoryPressureMonitor?
    private let logger = Logger(subsystem: "io.github.omnididact.Dictate", category: "Dictation")

    init(
        audio: any DictationAudio = AudioRecorder(),
        transcriber: any DictationTranscriber = ParakeetEngine(modelsRoot: ModelDownload.modelsRoot),
        previewInterval: Duration = DictationSession.defaultPreviewInterval,
        streamingStallThreshold: Duration = DictationSession.defaultStreamingStallThreshold,
        idleUnloadDelay: Duration? = DictationSession.defaultIdleUnloadDelay,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.audio = audio
        self.transcriber = transcriber
        self.previewInterval = previewInterval
        self.streamingStallThreshold = streamingStallThreshold
        self.clock = clock
        self.idleUnloadDelay = idleUnloadDelay
        self.memoryPressure = MemoryPressureMonitor { [weak self] in
            self?.handleMemoryPressure()
        }
    }

    func warmUp() {
        cancelIdleUnload()
        guard warmUpTask == nil else { return }
        modelStatus = .loading
        warmUpTask = Task {
            while isUnloading { try? await Task.sleep(for: .milliseconds(5)) }
            do {
                try await transcriber.warmUp()
                warmUpTask = nil
                modelStatus = .ready
                scheduleIdleUnloadIfNeeded()
            } catch {
                warmUpTask = nil
                modelStatus = .error(error.localizedDescription)
            }
        }
    }

    /// Starts loading an unloaded model early, e.g. when the dictation key goes down.
    func prewarm() {
        guard capture == nil, modelStatus == .standby else { return }
        warmUp()
    }

    func start(deviceID: AudioInputDevice.ID?, destination: Destination, formatting: TranscriptFormatting) throws -> Bool {
        guard capture == nil, !isFinishing else { return false }
        cancelIdleUnload()
        if modelStatus != .ready, warmUpTask == nil {
            warmUp()
        }

        waveformLevels = Array(repeating: 0, count: AudioRecorder.waveformBarCount)
        audioSpectrum = .rest
        recordingDuration = 0
        recordingSeconds = 0
        lastSpeechTime = nil
        isMuted = false
        previewFailure = nil
        streamingStalled = false
        trace = DictationTrace()
        consecutivePreviewFailures = 0
        let nextCapture = Capture(destination: destination, formatting: formatting)
        let id = nextCapture.id
        let mailbox = MeterMailbox()
        audio.onLevelsUpdate = { [weak self] bars, duration in
            guard mailbox.post(levels: bars, duration: duration, voiced: bars != SpeechMeter.rest) else { return }
            Task { @MainActor [weak self] in self?.applyMeter(from: mailbox, id: id) }
        }
        audio.onSpectrumUpdate = { [weak self] spectrum in
            guard mailbox.post(spectrum: spectrum) else { return }
            Task { @MainActor [weak self] in self?.applyMeter(from: mailbox, id: id) }
        }
        audio.onConfigurationLost = { [weak self] in
            guard let self, capture?.id == id else { return }
            onAudioDeviceLost?()
        }
        do {
            audio.setVoiceGate(minPower: voiceGatePower, floorMultiplier: voiceFloorMultiplier)
            try audio.start(deviceID: deviceID)
        } catch {
            audio.onLevelsUpdate = nil
            audio.onSpectrumUpdate = nil
            audio.onConfigurationLost = nil
            scheduleIdleUnloadIfNeeded()
            throw error
        }

        capture = nextCapture
        if livePreviewEnabled {
            startPreview(for: nextCapture)
        }
        return true
    }

    /// Replaces the formatting rules of the current capture; used when they are resolved after the mic opens.
    func updateFormatting(_ formatting: TranscriptFormatting) {
        guard capture != nil, stoppedSamples == nil else { return }
        capture?.formatting = formatting
    }

    private func applyMeter(from mailbox: MeterMailbox, id: UUID) {
        let update = mailbox.take()
        guard capture?.id == id, stoppedSamples == nil else { return }
        defer {
            if update.levels != nil { onMeterLevelsConsumed?(update.duration) }
        }
        guard !isMuted else { return }
        if let spectrum = update.spectrum, audioSpectrum != spectrum { audioSpectrum = spectrum }
        guard let bars = update.levels else { return }
        let duration = update.duration
        if let voicedAt = update.voicedAt { lastSpeechTime = voicedAt }
        if waveformLevels != bars { waveformLevels = bars }
        recordingDuration = duration
        let wholeSeconds = Int(duration)
        if recordingSeconds != wholeSeconds { recordingSeconds = wholeSeconds }
        if bars != SpeechMeter.rest {
            lastSpeechTime = duration
        } else if let lastSpeechTime, silenceTimeout > 0, duration - lastSpeechTime >= silenceTimeout {
            self.lastSpeechTime = nil
            onPause?()
        }
    }

    func setMuted(_ muted: Bool) {
        guard capture != nil, stoppedSamples == nil else { return }
        audio.setMuted(muted)
        isMuted = muted
        if muted {
            waveformLevels = Array(repeating: 0, count: AudioRecorder.waveformBarCount)
            audioSpectrum = .rest
        }
    }

    func cancel() {
        guard capture != nil else { return }
        endPreview()
        if stoppedSamples == nil {
            audio.cancel()
            releaseAudio()
        }
        stoppedSamples = nil
        endCapture()
        waveformLevels = Array(repeating: 0, count: AudioRecorder.waveformBarCount)
        audioSpectrum = .rest
        recordingDuration = 0
        recordingSeconds = 0
        scheduleIdleUnloadIfNeeded()
    }

    /// Closes the microphone at once. The preview text and cache stay until `finish()` reuses them,
    /// so work that is still finishing (a live-typing handoff) can't add speech heard after Stop.
    @discardableResult
    func stopCapture() -> Bool {
        guard capture != nil, stoppedSamples == nil else { return false }
        previewTask?.cancel()
        previewTask = nil
        streamingStalled = false
        stoppedSamples = audio.stop()
        releaseAudio()
        return true
    }

    func finish() async throws -> Outcome? {
        guard let capture else { return nil }
        stopCapture()
        let samples = stoppedSamples ?? []
        stoppedSamples = nil
        cancelIdleUnload()
        isFinishing = true
        defer {
            isFinishing = false
            scheduleIdleUnloadIfNeeded()
        }
        let pending = PendingTranscription(capture: capture, samples: samples, stabilizer: preview, cache: cache)
        endPreview()
        endCapture()
        logger.info("Captured \(samples.count, privacy: .public) samples")
        do {
            return try await transcribe(pending, warmUpTimeout: Self.warmUpTimeout)
        } catch let error where !(error is CancellationError) {
            heldTranscription = pending
            throw error
        }
    }

    /// Transcribes the recording kept by a failed `finish()`, waiting for the model as long as it takes.
    /// Another failure keeps the recording for the next try.
    func finishHeldRecording() async throws -> Outcome? {
        guard let held = heldTranscription else { return nil }
        heldTranscription = nil
        cancelIdleUnload()
        heldRetries += 1
        defer {
            heldRetries -= 1
            scheduleIdleUnloadIfNeeded()
        }
        do {
            return try await transcribe(held, warmUpTimeout: nil)
        } catch {
            if heldTranscription == nil { heldTranscription = held }
            throw error
        }
    }

    func discardHeldRecording() {
        heldTranscription = nil
    }

    private func waitForModel(timeout: Duration?) async throws {
        let deadline = timeout.map { ContinuousClock.now + $0 }
        while warmUpTask != nil {
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline { throw Failure.modelLoadTimedOut }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
    }

    private func transcribe(_ pending: PendingTranscription, warmUpTimeout: Duration?) async throws -> Outcome? {
        let samples = pending.samples
        let capture = pending.capture
        let stabilizer = pending.stabilizer
        var completed = pending.cache
        guard samples.count >= 2_400,
              Self.hasVoiceActivity(in: samples, trailingCount: samples.count) else { return nil }
        if modelStatus == .standby {
            warmUp()
        }
        try await waitForModel(timeout: warmUpTimeout)
        guard modelStatus == .ready else { throw Failure.modelUnavailable }

        let result: TranscriptionResult
        if let tail = completed.tail, tail.count == samples.count {
            result = tail.result
        } else if completed.offset == 0 {
            result = try await transcriber.transcribe(samples: samples)
        } else {
            while samples.count - completed.offset > ParakeetEngine.maxChunkSamples {
                let range = completed.offset..<(completed.offset + ParakeetEngine.maxChunkSamples)
                completed.commit(try await transcriber.transcribe(samples: Array(samples[range])))
                try Task.checkCancellation()
            }
            result = try await transcriber.transcribe(samples: Array(samples[completed.offset...]))
        }
        try Task.checkCancellation()
        var text = completed.text(endingWith: result).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        switch capture.destination {
        case .dictionaryAlias(let id):
            if let last = text.last, ".!?".contains(last), text.count > 1 {
                text.removeLast()
            }
            return .dictionaryAlias(id, text)
        case .transcript:
            let formattedResult = capture.formatting.applyWithMetadata(to: text)
            lastFinishAppliedVoiceCorrection = formattedResult.appliedVoiceCorrection
            let formatted: String
            if formattedResult.appliedVoiceCorrection {
                lastFinishRefinedSingleWord = false
                formatted = formattedResult.text
            } else {
                let reconciled = stabilizer.reconcileFinalWithMetadata(formattedResult.text)
                lastFinishRefinedSingleWord = reconciled.replacedSingleWordOnset
                formatted = reconciled.text
            }
            guard !formatted.isEmpty else { return nil }
            return .transcript(TranscriptionEntry(
                text: formatted,
                audioDuration: Double(samples.count) / Double(ParakeetEngine.sampleRate),
                inferenceDuration: completed.inferenceSeconds + result.inferenceDurationSeconds
            ))
        }
    }

    /// Detaches from the microphone's callbacks and tells the app the capture ended.
    private func releaseAudio() {
        audio.onLevelsUpdate = nil
        audio.onSpectrumUpdate = nil
        audio.onConfigurationLost = nil
        audioSpectrum = .rest
        isMuted = false
        onCaptureEnded?()
    }

    private func endCapture() {
        cache = PreviewCache()
        capture = nil
    }

    private func cancelIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
    }

    private func scheduleIdleUnloadIfNeeded() {
        cancelIdleUnload()
        guard let delay = idleUnloadDelay,
              modelStatus == .ready,
              capture == nil,
              !isFinishing,
              heldRetries == 0,
              warmUpTask == nil else { return }

        idleUnloadTask = Task { [weak self, clock] in
            try? await clock.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            await self.unloadIfIdle()
        }
    }

    /// Unloads only while nothing is loading. A warm-up that starts later waits for this unload
    /// to finish first, so a stale unload can never empty a freshly loaded model.
    private func unloadIfIdle() async {
        guard capture == nil, !isFinishing, heldRetries == 0, modelStatus == .ready, warmUpTask == nil, !isUnloading else { return }
        idleUnloadTask = nil
        modelStatus = .standby
        isUnloading = true
        await transcriber.unload()
        isUnloading = false
        logger.info("Unloaded Parakeet models while idle")
    }

    /// Frees the model only when the system is critically short of memory, and only for people who
    /// opted into unloading. Routine pressure warnings are common on a busy Mac and would make the
    /// next dictation wait for a reload.
    func handleMemoryPressure() {
        guard idleUnloadDelay != nil, capture == nil, !isFinishing, heldTranscription == nil else { return }
        cancelIdleUnload()
        Task { [weak self] in await self?.unloadIfIdle() }
    }

    /// Unloads the model and loads it again, e.g. after its files were replaced.
    func reloadModel() {
        guard capture == nil, !isFinishing, warmUpTask == nil, !isUnloading else { return }
        cancelIdleUnload()
        modelStatus = .loading
        isUnloading = true
        Task {
            await transcriber.unload()
            isUnloading = false
            warmUp()
        }
    }

    private func startPreview(for capture: Capture) {
        let clock = clock
        startPreview(for: capture, on: clock)
    }

    private func startPreview<C: Clock<Duration>>(for capture: Capture, on clock: C) {
        previewTask?.cancel()
        let interval = previewInterval
        previewTask = Task { [weak self] in
            var previousCount = self?.cache.offset ?? 0
            var hadSpeechSinceLastPreview = false
            var awaitingSettle = false
            var idleTicks = 0
            var next = clock.now.advanced(by: interval)
            var lastProgressAt = clock.now
            let captureStart = clock.now
            var lastCommitAt = clock.now
            while !Task.isCancelled {
                try? await clock.sleep(until: next, tolerance: nil)
                guard !Task.isCancelled, let self, livePreviewEnabled else { return }
                let committedBefore = preview.committed
                let candidateBefore = preview.candidate
                var sawSpeech = false
                let waitingForText = preview.hasUnconfirmedCandidate || hadSpeechSinceLastPreview || awaitingSettle
                if waitingForText, lastProgressAt.duration(to: clock.now) >= streamingStallThreshold {
                    setStreamingStalled(true)
                }
                defer {
                    if preview.committed != committedBefore {
                        let now = clock.now
                        let elapsed = DictationTrace.milliseconds(captureStart.duration(to: now))
                        if trace.firstCommitLatencyMs == nil { trace.firstCommitLatencyMs = elapsed }
                        trace.maxCommitGapMs = max(trace.maxCommitGapMs, DictationTrace.milliseconds(lastCommitAt.duration(to: now)))
                        trace.commitCount += 1
                        lastCommitAt = now
                        lastProgressAt = now
                        setStreamingStalled(false)
                    } else if (!preview.hasUnconfirmedCandidate && !sawSpeech)
                        || (preview.commitMode == .bySentence && preview.candidate != candidateBefore) {
                        lastProgressAt = clock.now
                        setStreamingStalled(false)
                    }
                }
                // The loop waits for the engine, so a hung pass has to be noticed from outside it.
                let timeToStall = streamingStallThreshold - lastProgressAt.duration(to: clock.now)
                @MainActor func watchingForStall(_ pass: @MainActor () async -> Bool) async -> Bool {
                    let watchdog = Task { [weak self] in
                        try? await Task.sleep(for: timeToStall)
                        guard !Task.isCancelled, let self, self.capture?.id == capture.id, stoppedSamples == nil else { return }
                        setStreamingStalled(true)
                    }
                    defer { watchdog.cancel() }
                    return await pass()
                }
                let tailCount = max(0, previousCount - cache.offset)
                next = clock.now.advanced(by: Self.adaptivePreviewInterval(base: interval, tailSampleCount: tailCount))
                guard modelStatus == .ready else { continue }

                let isTranscript = capture.destination == .transcript
                @MainActor func idleTick() {
                    if awaitingSettle {
                        awaitingSettle = false
                        idleTicks = 1
                        publishUpdate(preview.settleStep(commitTrailingPeriod: false), isTranscript: isTranscript)
                    } else if preview.hasUnconfirmedCandidate {
                        idleTicks += 1
                        if idleTicks == 2 {
                            hadSpeechSinceLastPreview = false
                            publishUpdate(preview.settleStep(commitTrailingPeriod: false), isTranscript: isTranscript)
                        } else if idleTicks >= Self.longSilencePeriodIdleTicks {
                            hadSpeechSinceLastPreview = false
                            idleTicks = 0
                            publishUpdate(preview.settleStep(commitTrailingPeriod: true), isTranscript: isTranscript)
                        }
                    }
                }
                let snapshot = audio.previewSamples(from: cache.offset, since: previousCount)
                let newSampleCount = (snapshot?.count ?? previousCount) - previousCount

                if snapshot == nil || newSampleCount < Self.previewMinNewSamples {
                    if let snapshot, newSampleCount > 0, hadSpeechSinceLastPreview {
                        sawSpeech = true
                        previousCount = snapshot.count
                        hadSpeechSinceLastPreview = false
                        idleTicks = 0
                        let succeeded = await watchingForStall {
                            await runPreviewPass(
                                snapshot: snapshot,
                                isTranscript: isTranscript,
                                formatting: self.capture?.formatting ?? capture.formatting,
                                settled: true
                            )
                        }
                        if !succeeded {
                            hadSpeechSinceLastPreview = true
                        } else {
                            awaitingSettle = preview.hasUnconfirmedCandidate
                        }
                    } else {
                        idleTick()
                    }
                    continue
                }

                guard let snapshot else { continue }
                previousCount = snapshot.count

                let isSettlingPass: Bool
                if Self.hasVoiceActivity(in: snapshot.samples, trailingCount: newSampleCount) {
                    sawSpeech = true
                    hadSpeechSinceLastPreview = true
                    awaitingSettle = false
                    idleTicks = 0
                    isSettlingPass = false
                } else if hadSpeechSinceLastPreview {
                    sawSpeech = true
                    hadSpeechSinceLastPreview = false
                    idleTicks = 0
                    isSettlingPass = true
                } else {
                    idleTick()
                    continue
                }

                let succeeded = await watchingForStall {
                    await runPreviewPass(
                        snapshot: snapshot,
                        isTranscript: isTranscript,
                        formatting: self.capture?.formatting ?? capture.formatting,
                        settled: isSettlingPass
                    )
                }
                if !succeeded {
                    hadSpeechSinceLastPreview = true
                } else if isSettlingPass {
                    awaitingSettle = preview.hasUnconfirmedCandidate
                }
            }
        }
    }

    private func runPreviewPass(
        snapshot: (samples: [Float], count: Int),
        isTranscript: Bool,
        formatting: TranscriptFormatting,
        settled: Bool
    ) async -> Bool {
        do {
            var start = 0
            let chunk = ParakeetEngine.maxChunkSamples
            while snapshot.samples.count - start > chunk {
                let frozen = try await transcriber.transcribe(
                    samples: Array(snapshot.samples[start..<start + chunk])
                )
                try Task.checkCancellation()
                cache.commit(frozen)
                start += ParakeetEngine.chunkStepSamples
            }
            let samples = start == 0 ? snapshot.samples : Array(snapshot.samples[start...])
            let result = try await transcriber.transcribe(samples: samples)
            try Task.checkCancellation()
            cache.tail = (snapshot.count, result)
            let text = cache.text(endingWith: result).trimmingCharacters(in: .whitespacesAndNewlines)
            let formatted = isTranscript ? formatting.applyWithMetadata(to: text) : TranscriptFormatting.Result(text: text, appliedVoiceCorrection: false)
            publishUpdate(
                preview.observeStep(
                    formatted.text,
                    settled: settled,
                    appliedVoiceCorrection: formatted.appliedVoiceCorrection
                ),
                isTranscript: isTranscript
            )
            consecutivePreviewFailures = 0
            if previewFailure != nil { previewFailure = nil }
            return true
        } catch {
            if Task.isCancelled { return true }
            trace.previewFailures += 1
            consecutivePreviewFailures += 1
            if consecutivePreviewFailures >= Self.previewFailureLimit, previewFailure == nil {
                logger.error("Live preview failed \(self.consecutivePreviewFailures, privacy: .public) times: \(error.localizedDescription, privacy: .public)")
                previewFailure = "Live preview isn’t working. Your text will appear when you stop."
            }
            return false
        }
    }

    private func publishUpdate(_ update: PreviewStabilizer.Update, isTranscript: Bool) {
        guard update.confirmed != nil || update.committed != nil else { return }
        let previousLive = DictationTrace.keys(liveTranscript)
        let previousCommitted = committedTranscript
        liveTranscript = preview.confirmed
        committedTranscript = preview.committed
        inProgressTranscript = preview.inProgress
        let nextLive = DictationTrace.keys(liveTranscript)
        if nextLive.count < previousLive.count || zip(previousLive, nextLive).contains(where: { $0 != $1 }) {
            trace.previewRewrites += 1
        }
        if !update.isVoiceCorrection, !committedTranscript.hasPrefix(previousCommitted) {
            trace.committedRewrites += 1
        }
        onPreviewChanged?()
        if isTranscript {
            if let confirmed = update.confirmed { onTranscriptPreview?(confirmed) }
            if let committed = update.committed {
                if update.isVoiceCorrection {
                    onCommittedVoiceCorrection?(committed)
                } else {
                    onCommittedTranscript?(committed)
                }
            }
        }
    }

    private func setStreamingStalled(_ stalled: Bool) {
        guard streamingStalled != stalled else { return }
        streamingStalled = stalled
        if stalled { trace.stalls += 1 }
    }

    private func endPreview() {
        previewTask?.cancel()
        previewTask = nil
        preview = PreviewStabilizer(commitMode: streamingCommitMode)
        streamingStalled = false
        liveTranscript = ""
        committedTranscript = ""
        inProgressTranscript = ""
    }

    private static func hasVoiceActivity(in samples: [Float], trailingCount: Int) -> Bool {
        let count = min(trailingCount, samples.count)
        guard count > 0 else { return false }
        let start = samples.count - count
        var energy: Float = 0
        for i in start..<samples.count {
            let sample = samples[i]
            energy += sample * sample
        }
        return (energy / Float(count)) >= previewEnergyThresholdSquared
    }
}

/// Latest meter values from the audio thread. Only one main-actor hop is queued at a time,
/// so the pill gets one update per audio callback instead of one per value.
private final class MeterMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var levels: [Float]?
    private var duration: Double = 0
    private var spectrum: AudioSpectrum?
    /// The latest speech among coalesced updates, so a pause timer never misses it.
    private var voicedAt: Double?
    private var hopPending = false

    /// Returns true when the caller should schedule a hop to apply the values.
    func post(levels: [Float], duration: Double, voiced: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        self.levels = levels
        self.duration = duration
        if voiced { voicedAt = duration }
        return scheduleHop()
    }

    func post(spectrum: AudioSpectrum) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        self.spectrum = spectrum
        return scheduleHop()
    }

    func take() -> (levels: [Float]?, duration: Double, spectrum: AudioSpectrum?, voicedAt: Double?) {
        lock.lock()
        defer { lock.unlock() }
        let values = (levels, duration, spectrum, voicedAt)
        levels = nil
        spectrum = nil
        voicedAt = nil
        hopPending = false
        return values
    }

    private func scheduleHop() -> Bool {
        guard !hopPending else { return false }
        hopPending = true
        return true
    }
}

/// Calls `handler` on the main actor when the system reports critical memory pressure.
private final class MemoryPressureMonitor {
    private let source: DispatchSourceMemoryPressure

    init(handler: @escaping @MainActor @Sendable () -> Void) {
        source = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { handler() }
        }
        source.resume()
    }

    deinit {
        source.cancel()
    }
}
