import AppKit
import Foundation
import Testing
@testable import Dictate
@testable import ParakeetCore

@MainActor
struct AudioAndSessionTests {
    private func makeDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "io.github.omnididact.Dictate.audio-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func waitUntil(timeoutMs: Int = 3_000, condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<max(1, timeoutMs / 10) {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: Pure helpers

    @Test func preRollRingKeepsTheNewestSamplesInOrder() {
        var ring = PreRollBuffer(capacity: 5)
        [Float](arrayLiteral: 1, 2, 3).withUnsafeBufferPointer { ring.append($0) }
        [Float](arrayLiteral: 4, 5, 6, 7).withUnsafeBufferPointer { ring.append($0) }
        var out: [Float] = []
        ring.drain(into: &out)
        #expect(out == [3, 4, 5, 6, 7])
        #expect(ring.count == 0)

        [Float](arrayLiteral: 1, 2, 3, 4, 5, 6, 7, 8).withUnsafeBufferPointer { ring.append($0) }
        out = [0]
        ring.drain(into: &out)
        #expect(out == [0, 4, 5, 6, 7, 8])
    }

    @Test func speechGateKeepsAboutAThirdOfASecondBeforeSpeech() throws {
        let buffer = SampleBuffer()
        buffer.reset()
        let version = try #require(buffer.activeCaptureVersion())
        for i in 0..<40 {
            _ = [Float](repeating: Float(i), count: 320).withUnsafeBufferPointer {
                buffer.append($0, version: version, voiceFrames: 0)
            }
        }
        for _ in 0..<7 {
            _ = [Float](repeating: 100, count: 320).withUnsafeBufferPointer {
                buffer.append($0, version: version, voiceFrames: 1)
            }
        }
        let drained = buffer.drain()
        #expect(drained.count == SampleBuffer.preRollSamples + 320)
        #expect(SampleBuffer.preRollSamples >= 16_000 * 35 / 100)
        // The oldest kept sample comes from the silence right before speech, in order.
        #expect(drained.first ?? 0 < drained[SampleBuffer.preRollSamples - 1])
    }

    @Test func configurationRestartReopensTheSelectedMicOrFallsBack() {
        let devices: [(uid: String, id: Int)] = [("built-in", 1), ("airpods", 7)]
        #expect(AudioRestartPolicy.deviceToReopen(selectedUID: "airpods", available: devices) == 7)
        #expect(AudioRestartPolicy.deviceToReopen(selectedUID: "gone", available: devices) == nil)
        #expect(AudioRestartPolicy.deviceToReopen(selectedUID: nil, available: devices) == nil)
        #expect(AudioRestartPolicy.attemptDelays.count >= 3)
    }

    @Test func resumedDownloadsCheckTheContentRange() {
        #expect(ModelDownload.contentRangeStart("bytes 100-199/200") == 100)
        #expect(ModelDownload.contentRangeStart("bytes */200") == nil)
        #expect(ModelDownload.contentRangeStart(nil) == nil)
        #expect(ModelDownload.resumeDecision(status: 206, contentRange: "bytes 100-199/200", written: 100) == .append)
        #expect(ModelDownload.resumeDecision(status: 206, contentRange: "bytes 0-199/200", written: 100) == .restart)
        #expect(ModelDownload.resumeDecision(status: 206, contentRange: nil, written: 100) == .restart)
        #expect(ModelDownload.resumeDecision(status: 200, contentRange: nil, written: 100) == .replace)
        #expect(ModelDownload.resumeDecision(status: 200, contentRange: nil, written: 0) == .append)
        #expect(ModelDownload.resumeDecision(status: 416, contentRange: nil, written: 100) == .restart)
        #expect(ModelDownload.resumeDecision(status: 404, contentRange: nil, written: 0) == .fail)
    }

    @Test func idleUnloadOffersLongerTimeouts() {
        #expect(IdleUnloadOption.thirtyMinutes.duration == .seconds(1800))
        #expect(IdleUnloadOption.oneHour.label == "1 hour")
        #expect(DictationSession.defaultIdleUnloadDelay == nil)
    }

    // MARK: Session

    @Test func stopClosesTheMicBeforeTranscriptionFinishes() async throws {
        let audio = CountingAudio(samples: Array(repeating: 0.2, count: 16_000))
        let session = DictationSession(audio: audio, transcriber: DelayedTranscriber(text: "Hello there."), idleUnloadDelay: nil)
        session.model.warmUp()
        try await waitUntil { session.model.status == .ready }
        var ended = 0
        session.onCaptureEnded = { ended += 1 }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: .init(dictionary: [], spokenPrefix: nil)))

        #expect(session.stopCapture())
        #expect(audio.stops == 1)
        #expect(ended == 1)
        #expect(session.isCaptureStopped)
        #expect(!session.stopCapture())

        guard case .transcript(let entry) = try await session.finish() else {
            Issue.record("Expected a transcript")
            return
        }
        #expect(entry.text == "Hello there.")
        #expect(audio.stops == 1)
        #expect(ended == 1)
        #expect(!session.isCaptureStopped)
    }

    @Test func formattingResolvedAfterTheMicOpensIsUsed() async throws {
        let audio = CountingAudio(samples: Array(repeating: 0.2, count: 16_000))
        let session = DictationSession(audio: audio, transcriber: DelayedTranscriber(text: "quick fox"), idleUnloadDelay: nil)
        session.model.warmUp()
        try await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: .init(dictionary: [], spokenPrefix: nil)))
        session.updateFormatting(.init(dictionary: [DictionaryEntry(heardAs: "quick fox", spelling: "QuickFox")], spokenPrefix: nil))
        guard case .transcript(let entry) = try await session.finish() else {
            Issue.record("Expected a transcript")
            return
        }
        #expect(entry.text.contains("QuickFox"))
    }

    @Test func meterUpdatesAreCoalescedOnTheMainActor() async throws {
        let audio = CountingAudio(samples: [])
        let session = DictationSession(audio: audio, transcriber: DelayedTranscriber(text: ""), idleUnloadDelay: nil)
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: .init(dictionary: [], spokenPrefix: nil)))
        let callback = try #require(audio.onLevelsUpdate)
        for step in 1...20 {
            callback(Array(repeating: Float(step) / 20, count: AudioRecorder.waveformBarCount), Double(step) / 10)
        }
        try await waitUntil { session.recordingSeconds == 2 }
        #expect(session.recordingSeconds == 2)
        #expect(session.waveformLevels.first == 1)
        session.cancel()
    }

    @Test func repeatedPreviewFailuresAreSurfaced() async throws {
        let audio = GrowingAudio()
        let session = DictationSession(audio: audio, transcriber: FailingPreviewTranscriber(),
                                       previewInterval: .milliseconds(10), idleUnloadDelay: nil)
        session.model.warmUp()
        try await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: .init(dictionary: [], spokenPrefix: nil)))
        try await waitUntil { session.previewFailure != nil }
        #expect(session.previewFailure != nil)
        session.cancel()
    }

    @Test func warmUpWaitsForAnUnloadInProgress() async throws {
        let transcriber = SlowUnloadTranscriber()
        let session = DictationSession(audio: CountingAudio(samples: []), transcriber: transcriber,
                                       idleUnloadDelay: .milliseconds(30))
        session.model.warmUp()
        try await waitUntil { session.model.status == .standby }
        #expect(session.model.status == .standby)
        session.model.idleUnloadDelay = nil
        session.model.prewarm()
        try await waitUntil { session.model.status == .ready }
        #expect(session.model.status == .ready)
        try await Task.sleep(for: .milliseconds(250))
        #expect(await transcriber.loaded)
    }

    // MARK: App flow

    @Test func pressDuringTranscriptionQueuesTheNextDictation() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = DictationSession(audio: CountingAudio(samples: Array(repeating: 0.2, count: 16_000)),
                                       transcriber: DelayedTranscriber(text: "First.", delay: .milliseconds(300)),
                                       idleUnloadDelay: nil)
        session.model.warmUp()
        try await waitUntil { session.model.status == .ready }
        let appState = AppState(defaults: defaults, session: session, keyboard: DictationKeyboard(hotkeys: SuspendingHotkeys()),
                                isMicrophoneAuthorized: { true }, copyHandler: { _ in },
                                destinationProvider: { _ in nil }, deliverHandler: { _, _, _, _, _ in .pasted })
        appState.soundCues = false
        appState.haptics = false

        appState.toggleRecording()
        appState.toggleRecording()
        #expect(appState.dictationState == .transcribing)
        appState.toggleRecording()
        #expect(appState.pendingStart != nil)
        try await waitUntil { appState.dictationState == .listening }
        #expect(appState.dictationState == .listening)
        #expect(appState.history.first?.text == "First.")
        #expect(appState.pendingStart == nil)
        appState.cancelRecording()
    }

    @Test func escapeCancelsASlowTranscription() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let hotkeys = SuspendingHotkeys()
        let session = DictationSession(audio: CountingAudio(samples: Array(repeating: 0.2, count: 16_000)),
                                       transcriber: DelayedTranscriber(text: "Never.", delay: .seconds(2)),
                                       idleUnloadDelay: nil)
        session.livePreviewEnabled = false
        session.model.warmUp()
        try await waitUntil { session.model.status == .ready }
        var delivered: [String] = []
        let appState = AppState(defaults: defaults, session: session, keyboard: DictationKeyboard(hotkeys: hotkeys),
                                isMicrophoneAuthorized: { true }, copyHandler: { _ in },
                                destinationProvider: { _ in nil },
                                deliverHandler: { text, _, _, _, _ in delivered.append(text); return .pasted })
        appState.soundCues = false
        appState.haptics = false
        appState.livePreviewEnabled = false

        appState.toggleRecording()
        appState.toggleRecording()
        #expect(appState.dictationState == .transcribing)
        #expect(hotkeys.capturingEscape)
        hotkeys.onEscapePressed?()
        try await waitUntil { appState.dictationState == .idle }
        #expect(appState.dictationState == .idle)
        #expect(!hotkeys.capturingEscape)
        try await Task.sleep(for: .milliseconds(100))
        #expect(delivered.isEmpty)
    }

    @Test func sleepStopsListeningAndCopiesInsteadOfTyping() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let hotkeys = SuspendingHotkeys()
        let session = DictationSession(audio: CountingAudio(samples: Array(repeating: 0.2, count: 16_000)),
                                       transcriber: DelayedTranscriber(text: "Before sleep."), idleUnloadDelay: nil)
        session.model.warmUp()
        try await waitUntil { session.model.status == .ready }
        var copied: [String] = []
        var delivered: [String] = []
        let keyboard = DictationKeyboard(hotkeys: hotkeys)
        keyboard.activationMode = .hold
        let appState = AppState(defaults: defaults, session: session, keyboard: keyboard,
                                isMicrophoneAuthorized: { true }, copyHandler: { copied.append($0) },
                                destinationProvider: { _ in nil },
                                deliverHandler: { text, _, _, _, _ in delivered.append(text); return .pasted })
        appState.soundCues = false
        appState.haptics = false
        appState.activationMode = .hold

        hotkeys.onMainKeyDown?()
        #expect(appState.dictationState == .listening)
        hotkeys.onSystemSuspend?()
        try await waitUntil { appState.history.first?.text == "Before sleep." }
        #expect(copied == ["Before sleep."])
        #expect(delivered.isEmpty)

        // The hold that was interrupted by sleep doesn't own the next recording.
        hotkeys.onMainKeyUp?()
        try await waitUntil { appState.dictationState != .transcribing }
        #expect(appState.dictationState != .listening)
    }

    @Test func keyboardKeepsEscapeWhileTranscribing() {
        let hotkeys = SuspendingHotkeys()
        let keyboard = DictationKeyboard(hotkeys: hotkeys)
        var downs = 0
        keyboard.onShortcutDown = { downs += 1 }
        keyboard.onAction = { _ in false }
        keyboard.recordingStarted(spaceMuteEnabled: false, accessibilityGranted: false)
        keyboard.transcriptionStarted()
        keyboard.recordingEnded()
        #expect(hotkeys.capturingEscape)
        keyboard.transcriptionEnded()
        #expect(!hotkeys.capturingEscape)
        hotkeys.onMainKeyDown?()
        #expect(downs == 1)
    }
}

@MainActor
private final class CountingAudio: DictationAudio {
    var onLevelsUpdate: (@Sendable ([Float], Double) -> Void)?
    var onConfigurationLost: (() -> Void)?
    let samples: [Float]
    private(set) var stops = 0

    init(samples: [Float]) { self.samples = samples }

    func start(deviceID: AudioInputDevice.ID?) throws {}
    func previewSamples(from offset: Int, since count: Int) -> (samples: [Float], count: Int)? {
        guard count < samples.count else { return nil }
        return (Array(samples.dropFirst(offset)), samples.count)
    }
    func setMuted(_ muted: Bool) {}
    func stop() -> [Float] {
        stops += 1
        return samples
    }
    func cancel() {}
}

@MainActor
private final class GrowingAudio: DictationAudio {
    var onLevelsUpdate: (@Sendable ([Float], Double) -> Void)?
    private var total = 0

    func start(deviceID: AudioInputDevice.ID?) throws {}
    func previewSamples(from offset: Int, since count: Int) -> (samples: [Float], count: Int)? {
        total += 4_000
        return (Array(repeating: 0.2, count: total - offset), total)
    }
    func setMuted(_ muted: Bool) {}
    func stop() -> [Float] { Array(repeating: 0.2, count: total) }
    func cancel() {}
}

private struct DelayedTranscriber: DictationTranscriber {
    let text: String
    var delay: Duration = .zero

    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        if delay > .zero { try await Task.sleep(for: delay) }
        return TranscriptionResult(
            text: text,
            audioDurationSeconds: Double(samples.count) / Double(ParakeetEngine.sampleRate),
            inferenceDurationSeconds: 0.01,
            tokenCount: max(1, text.split(separator: " ").count)
        )
    }
}

private struct FailingPreviewTranscriber: DictationTranscriber {
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        throw ParakeetError.invalidAudio
    }
}

private actor SlowUnloadTranscriber: DictationTranscriber {
    private(set) var loaded = false

    func warmUp() async throws { loaded = true }
    func unload() async {
        // A suspension that ignores cancellation, like a real unload that can't be interrupted.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { continuation.resume() }
        }
        loaded = false
    }
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        guard loaded else { throw ParakeetError.modelNotLoaded }
        return TranscriptionResult(text: "", audioDurationSeconds: 0, inferenceDurationSeconds: 0, tokenCount: 0)
    }
}

@MainActor
private final class SuspendingHotkeys: DictationHotkeys {
    var onMainKeyDown: (() -> Void)?
    var onMainKeyChordUsed: (() -> Void)?
    var onMainKeyUp: (() -> Void)?
    var onPromptChordDown: (() -> Void)?
    var onPromptPressed: (() -> Void)?
    var onEscapePressed: (() -> Void)?
    var onReturnPressed: (() -> Void)?
    var onSystemSuspend: (() -> Void)?
    var capturingEscape = false
    func register(shortcut: DictationShortcut) -> Bool { true }
    func suspend() {}
    func setEscapeCaptureEnabled(_ enabled: Bool) { capturingEscape = enabled }
    func setReturnCaptureEnabled(_ enabled: Bool) {}
}
