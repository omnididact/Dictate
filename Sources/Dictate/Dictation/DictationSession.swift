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
        let use: SpeechModel.Use
    }

    /// Everything needed to transcribe a recording after the microphone has closed.
    private struct PendingTranscription {
        let capture: Capture
        let samples: [Float]
        let draft: PreviewDraft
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
    static let defaultStreamingStallThreshold: Duration = .seconds(2.5)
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

    let model: SpeechModel
    private(set) var waveformLevels = Array(repeating: Float.zero, count: AudioRecorder.waveformBarCount)
    private(set) var audioSpectrum: AudioSpectrum = .rest
    private(set) var recordingDuration: Double = 0
    private(set) var recordingSeconds: Int = 0
    /// The preview of the current recording, or of the last one until the next starts.
    private var preview: LivePreview
    var previewCandidate: String { preview.candidate }
    var liveTranscript: String { preview.liveTranscript }
    var committedTranscript: String { preview.committedTranscript }
    var inProgressTranscript: String { preview.inProgressTranscript }
    private(set) var isMuted = false
    var previewFailure: String? { preview.failure }
    var streamingStalled: Bool { preview.stalled }
    var trace: DictationTrace { preview.trace }
    var previewTask: Task<Void, Never>? { preview.task }
    private(set) var lastFinishAppliedVoiceCorrection = false
    private(set) var lastFinishRefinedSingleWord = false

    var livePreviewEnabled: Bool = true {
        didSet {
            guard livePreviewEnabled != oldValue else { return }
            if livePreviewEnabled {
                if let capture, stoppedSamples == nil { startPreview(for: capture) }
            } else {
                preview.reset()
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
    private var lastSpeechTime: Double?
    var onCaptureEnded: (() -> Void)?
    var onTranscriptPreview: ((String) -> Void)?
    var onCommittedTranscript: ((String) -> Void)?
    var onCommittedVoiceCorrection: ((String) -> Void)?

    private let audio: any DictationAudio
    private let previewInterval: Duration
    private let streamingStallThreshold: Duration
    private let clock: any Clock<Duration>
    private var capture: Capture?
    private var isFinishing = false
    @ObservationIgnored private var stoppedSamples: [Float]?
    private var heldTranscription: PendingTranscription?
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
        self.model = SpeechModel(
            transcriber: transcriber,
            directory: (transcriber as? ParakeetEngine)?.modelDirectory,
            idleUnloadDelay: idleUnloadDelay,
            clock: clock
        )
        self.previewInterval = previewInterval
        self.streamingStallThreshold = streamingStallThreshold
        self.clock = clock
        // Replaced by each recording's own preview; this one only answers reads before the first.
        self.preview = LivePreview(interval: previewInterval, stallThreshold: streamingStallThreshold,
                                   clock: clock, commitMode: .bySentence, publish: { _ in })
        model.spareUnderPressure = { [weak self] in self?.hasHeldRecording == true }
    }

    func start(deviceID: AudioInputDevice.ID?, destination: Destination, formatting: TranscriptFormatting) throws -> Bool {
        guard capture == nil, !isFinishing else { return false }
        let use = model.use()
        if !model.isReady { model.warmUp() }

        waveformLevels = Array(repeating: 0, count: AudioRecorder.waveformBarCount)
        audioSpectrum = .rest
        recordingDuration = 0
        recordingSeconds = 0
        lastSpeechTime = nil
        isMuted = false
        let nextCapture = Capture(destination: destination, formatting: formatting, use: use)
        let id = nextCapture.id
        preview = LivePreview(
            interval: previewInterval, stallThreshold: streamingStallThreshold,
            clock: clock, commitMode: streamingCommitMode
        ) { [weak self] update in
            guard destination == .transcript else { return }
            self?.publish(update)
        }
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
            use.release()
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
        preview.reset()
        if stoppedSamples == nil {
            audio.cancel()
            releaseAudio()
        }
        stoppedSamples = nil
        capture?.use.release()
        endCapture()
        waveformLevels = Array(repeating: 0, count: AudioRecorder.waveformBarCount)
        audioSpectrum = .rest
        recordingDuration = 0
        recordingSeconds = 0
    }

    /// Closes the microphone at once. The preview text and cache stay until `finish()` reuses them,
    /// so work that is still finishing (a live-typing handoff) can't add speech heard after Stop.
    @discardableResult
    func stopCapture() -> Bool {
        guard capture != nil, stoppedSamples == nil else { return false }
        preview.pause()
        stoppedSamples = audio.stop()
        releaseAudio()
        return true
    }

    func finish() async throws -> Outcome? {
        guard let capture else { return nil }
        stopCapture()
        let samples = stoppedSamples ?? []
        stoppedSamples = nil
        isFinishing = true
        defer {
            isFinishing = false
            capture.use.release()
        }
        let pending = PendingTranscription(capture: capture, samples: samples, draft: preview.draft)
        preview.reset()
        endCapture()
        logger.info("Captured \(samples.count, privacy: .public) samples")
        do {
            return try await transcribe(pending, with: capture.use, warmUpTimeout: Self.warmUpTimeout)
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
        let use = model.use()
        defer { use.release() }
        do {
            return try await transcribe(held, with: use, warmUpTimeout: nil)
        } catch {
            if heldTranscription == nil { heldTranscription = held }
            throw error
        }
    }

    func discardHeldRecording() {
        heldTranscription = nil
    }

    private func transcribe(_ pending: PendingTranscription, with use: SpeechModel.Use, warmUpTimeout: Duration?) async throws -> Outcome? {
        let samples = pending.samples
        let capture = pending.capture
        guard samples.count >= 2_400,
              LivePreview.hasVoiceActivity(in: samples, trailingCount: samples.count) else { return nil }
        try await use.waitUntilReady(timeout: warmUpTimeout)

        var (text, inferenceDuration) = try await pending.draft.transcribe(samples, with: use)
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
            let (formatted, replacedSingleWordOnset) = pending.draft.merge(formattedResult)
            lastFinishRefinedSingleWord = replacedSingleWordOnset
            guard !formatted.isEmpty else { return nil }
            return .transcript(TranscriptionEntry(
                text: formatted,
                audioDuration: Double(samples.count) / Double(ParakeetEngine.sampleRate),
                inferenceDuration: inferenceDuration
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
        capture = nil
    }

    private func startPreview(for capture: Capture) {
        preview.start(audio: audio, use: capture.use) { [weak self] in
            capture.destination == .transcript ? self?.capture?.formatting ?? capture.formatting : nil
        }
    }

    private func publish(_ update: PreviewStabilizer.Update) {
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
