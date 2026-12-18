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
        let formatting: TranscriptFormatting
    }

    enum Failure: String, LocalizedError {
        case modelUnavailable = "Parakeet could not load. Check Settings."

        var errorDescription: String? { rawValue }
    }

    static let defaultPreviewInterval: Duration = .milliseconds(180)
    static let defaultIdleUnloadDelay: Duration = .seconds(300)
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
    private(set) var lastFinishAppliedVoiceCorrection = false
    private(set) var lastFinishRefinedSingleWord = false

    var livePreviewEnabled: Bool = true {
        didSet {
            guard livePreviewEnabled != oldValue else { return }
            if livePreviewEnabled {
                if let capture { startPreview(for: capture) }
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
    var silenceTimeout: Double = 0
    var voiceGatePower: Float = 0.00001
    var voiceFloorMultiplier: Float = 5.0
    var streamingCommitMode: StreamingCommitMode = .bySentence {
        didSet {
            preview.commitMode = streamingCommitMode
        }
    }
    var onPause: (() -> Void)?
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
    private var warmUpTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var idleUnloadTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "io.github.omnididact.Dictate", category: "Dictation")

    init(
        audio: any DictationAudio = AudioRecorder(),
        transcriber: any DictationTranscriber = ParakeetEngine(modelsRoot: ModelDownload.modelsRoot),
        previewInterval: Duration = DictationSession.defaultPreviewInterval,
        idleUnloadDelay: Duration? = DictationSession.defaultIdleUnloadDelay
    ) {
        self.audio = audio
        self.transcriber = transcriber
        self.previewInterval = previewInterval
        self.idleUnloadDelay = idleUnloadDelay
    }

    func warmUp() {
        cancelIdleUnload()
        guard warmUpTask == nil else { return }
        modelStatus = .loading
        warmUpTask = Task {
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

    func start(deviceID: AudioInputDevice.ID?, destination: Destination, formatting: TranscriptFormatting) throws -> Bool {
        guard capture == nil, !isFinishing else { return false }
        cancelIdleUnload()
        switch modelStatus {
        case .error, .standby: warmUp()
        default: break
        }

        waveformLevels = Array(repeating: 0, count: AudioRecorder.waveformBarCount)
        audioSpectrum = .rest
        recordingDuration = 0
        recordingSeconds = 0
        lastSpeechTime = nil
        isMuted = false
        let nextCapture = Capture(destination: destination, formatting: formatting)
        let id = nextCapture.id
        audio.onLevelsUpdate = { [weak self] bars, duration in
            Task { @MainActor [weak self] in
                guard let self, capture?.id == id, !isMuted else { return }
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
        }
        audio.onSpectrumUpdate = { [weak self] spectrum in
            Task { @MainActor [weak self] in
                guard let self, capture?.id == id, !isMuted else { return }
                if audioSpectrum != spectrum { audioSpectrum = spectrum }
            }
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

    func setMuted(_ muted: Bool) {
        guard capture != nil else { return }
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
        audio.cancel()
        endCapture()
        waveformLevels = Array(repeating: 0, count: AudioRecorder.waveformBarCount)
        audioSpectrum = .rest
        recordingDuration = 0
        recordingSeconds = 0
        scheduleIdleUnloadIfNeeded()
    }

    func finish() async throws -> Outcome? {
        guard let capture else { return nil }
        cancelIdleUnload()
        isFinishing = true
        defer {
            isFinishing = false
            scheduleIdleUnloadIfNeeded()
        }
        let stabilizer = preview
        endPreview()
        var completed = cache
        let samples = audio.stop()
        endCapture()
        logger.info("Captured \(samples.count, privacy: .public) samples")

        guard samples.count >= 2_400,
              Self.hasVoiceActivity(in: samples, trailingCount: samples.count) else { return nil }
        if modelStatus == .standby {
            warmUp()
        }
        await warmUpTask?.value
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
            }
            result = try await transcriber.transcribe(samples: Array(samples[completed.offset...]))
        }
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

    private func endCapture() {
        cache = PreviewCache()
        capture = nil
        audio.onLevelsUpdate = nil
        audio.onSpectrumUpdate = nil
        audio.onConfigurationLost = nil
        audioSpectrum = .rest
        isMuted = false
        onCaptureEnded?()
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
              warmUpTask == nil else { return }

        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            await self.unloadIfIdle()
        }
    }

    private func unloadIfIdle() async {
        guard capture == nil, !isFinishing, modelStatus == .ready, warmUpTask == nil else { return }
        idleUnloadTask = nil
        modelStatus = .standby
        await transcriber.unload()
        logger.info("Unloaded Parakeet models after idle timeout")
    }

    private func startPreview(for capture: Capture) {
        previewTask?.cancel()
        let interval = previewInterval
        previewTask = Task { [weak self] in
            var previousCount = self?.cache.offset ?? 0
            var hadSpeechSinceLastPreview = false
            var awaitingSettle = false
            var idleTicks = 0
            var next = ContinuousClock.now + interval
            while !Task.isCancelled {
                try? await Task.sleep(until: next, clock: .continuous)
                guard !Task.isCancelled, let self, livePreviewEnabled else { return }
                let tailCount = max(0, previousCount - cache.offset)
                next = .now + Self.adaptivePreviewInterval(base: interval, tailSampleCount: tailCount)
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
                        previousCount = snapshot.count
                        hadSpeechSinceLastPreview = false
                        idleTicks = 0
                        let succeeded = await runPreviewPass(
                            snapshot: snapshot,
                            isTranscript: isTranscript,
                            formatting: capture.formatting,
                            settled: true
                        )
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
                    hadSpeechSinceLastPreview = true
                    awaitingSettle = false
                    idleTicks = 0
                    isSettlingPass = false
                } else if hadSpeechSinceLastPreview {
                    hadSpeechSinceLastPreview = false
                    idleTicks = 0
                    isSettlingPass = true
                } else {
                    idleTick()
                    continue
                }

                let succeeded = await runPreviewPass(
                    snapshot: snapshot,
                    isTranscript: isTranscript,
                    formatting: capture.formatting,
                    settled: isSettlingPass
                )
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
            return true
        } catch {
            return Task.isCancelled
        }
    }

    private func publishUpdate(_ update: PreviewStabilizer.Update, isTranscript: Bool) {
        guard update.confirmed != nil || update.committed != nil else { return }
        liveTranscript = preview.confirmed
        committedTranscript = preview.committed
        inProgressTranscript = preview.inProgress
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

    private func endPreview() {
        previewTask?.cancel()
        previewTask = nil
        preview = PreviewStabilizer(commitMode: streamingCommitMode)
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
