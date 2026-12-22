import AppKit
import AVFoundation
import Carbon
import Foundation
import Testing
@testable import Dictate
@testable import ParakeetCore

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DictationArchitectureTests {
    @Test func sessionKeepsPreviewAndFinalFormattingFromStart() async throws {
        let audio = FixtureAudio()
        let clock = ManualClock()
        let session = DictationSession(audio: audio, transcriber: FixtureTranscriber(), idleUnloadDelay: nil, clock: clock)
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        var formatting = TranscriptFormatting(
            dictionary: [DictionaryEntry(heardAs: "quick fox", spelling: "QuickFox")], spokenPrefix: "literal"
        )
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: formatting))
        formatting = TranscriptFormatting(
            dictionary: [DictionaryEntry(heardAs: "quick fox", spelling: "ChangedFox")], spokenPrefix: nil
        )
        #expect(try !session.start(deviceID: nil, destination: .transcript, formatting: formatting))

        await clock.waitForSleepers()
        await clock.tick()
        #expect(session.previewCandidate == "QuickFox, hello.")

        let result = try await session.finish()
        guard case .transcript(let entry) = result else {
            Issue.record("Expected a transcript")
            return
        }
        #expect(entry.text == "QuickFox, hello.")
        #expect(session.liveTranscript.isEmpty)
        #expect(audio.stops == 1)
        let duplicate = try await session.finish()
        #expect(duplicate == nil)
    }

    @Test func stoppingCancelsInFlightPreviewAndDropsItsText() async throws {
        let transcriber = StalePreviewTranscriber()
        let clock = ManualClock()
        let session = DictationSession(audio: FixtureAudio(), transcriber: transcriber, idleUnloadDelay: nil, clock: clock)
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: TranscriptFormatting(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        clock.advance(by: DictationSession.defaultPreviewInterval)
        let previewTask = try #require(session.previewTask)
        defer { previewTask.cancel() }
        await transcriber.waitForPreviewStart()

        _ = try await session.finish()
        try #require(previewTask.isCancelled)
        await previewTask.value
        #expect(session.previewCandidate.isEmpty)
        #expect(await transcriber.previewSawCancel)
        #expect(session.liveTranscript.isEmpty)
    }

    @Test func aliasCaptureReturnsRawWordsAndCancellationDiscardsIt() async throws {
        let audio = FixtureAudio()
        let session = DictationSession(audio: audio, transcriber: FixtureTranscriber())
        session.model.warmUp()
        let id = UUID()
        let destination = DictationSession.Destination.dictionaryAlias(id)
        let formatting = TranscriptFormatting(dictionary: [], spokenPrefix: "literal")
        var ended = 0
        session.onCaptureEnded = { ended += 1 }
        #expect(try session.start(deviceID: nil, destination: destination, formatting: formatting))
        session.setMuted(true)
        #expect(audio.muted)
        session.cancel()
        #expect(session.destination == nil)
        #expect(!session.isMuted)
        #expect(ended == 1)

        #expect(try session.start(deviceID: nil, destination: destination, formatting: formatting))
        guard case .dictionaryAlias(let returnedID, let text) = try await session.finish() else {
            Issue.record("Expected a dictionary alias")
            return
        }
        #expect(returnedID == id)
        #expect(text == "quick fox literal comma hello")
        #expect(ended == 2)
    }

    @Test func promptShortcutAndEscapeAreIndependentOfHoldMode() {
        let hotkeys = FixtureHotkeys()
        let keyboard = DictationKeyboard(hotkeys: hotkeys)
        keyboard.activationMode = .hold
        var actions: [DictationKeyboard.Action] = []
        keyboard.onAction = { actions.append($0); return true }
        hotkeys.onPromptPressed?()
        keyboard.setPromptActive(true)
        #expect(hotkeys.capturingEscape)
        hotkeys.onEscapePressed?()
        keyboard.setPromptActive(false)
        #expect(!hotkeys.capturingEscape)
        #expect(actions == [.prompt, .cancel])
    }

    @Test func shortcutReleaseOnlyFinishesTheHoldItStarted() {
        let hotkeys = FixtureHotkeys()
        let keyboard = DictationKeyboard(hotkeys: hotkeys)
        #expect(keyboard.shortcut == .rightOption)
        keyboard.activationMode = .hold
        var starts = 0
        var stops = 0
        var canStart = false
        keyboard.onAction = { action in
            switch action {
            case .startHold:
                starts += 1
                return canStart
            case .stopHold:
                stops += 1
            default:
                break
            }
            return false
        }

        keyboard.recordingStarted(spaceMuteEnabled: false, accessibilityGranted: false)
        hotkeys.onMainKeyDown?()
        hotkeys.onMainKeyUp?()
        #expect(starts == 0)
        #expect(stops == 0)
        keyboard.recordingEnded()

        hotkeys.onMainKeyDown?()
        hotkeys.onMainKeyUp?()
        #expect(starts == 1)
        #expect(stops == 0)

        canStart = true
        hotkeys.onMainKeyDown?()
        keyboard.recordingStarted(spaceMuteEnabled: false, accessibilityGranted: false)
        keyboard.activationMode = .toggle
        hotkeys.onMainKeyUp?()
        hotkeys.onMainKeyUp?()
        #expect(starts == 2)
        #expect(stops == 1)
    }

    @Test func pillFloatsAboveDockAndStaysOnTheSelectedDisplay() {
        let visible = CGRect(x: -1440, y: 70, width: 1440, height: 800)
        let idle = PillLayout.frame(size: PillLayout.size(for: .idle), in: visible, center: nil)
        #expect(idle.midX == visible.midX)
        #expect(idle.minY == visible.minY + 24)
        let anchor = CGPoint(x: -20, y: 860)
        for state in [DictationState.idle, .listening, .transcribing, .microphonePermission, .error("Error")] {
            let frame = PillLayout.frame(size: PillLayout.size(for: state), in: visible, center: anchor)
            #expect(visible.contains(frame))
            #expect(frame.height == idle.height)
            #expect(frame.width <= 310)
        }
    }

    @Test func autoPasteOnlyTargetsTheAppWhereDictationStarted() {
        let dictate: pid_t = 10
        let editor: pid_t = 20
        let otherApp: pid_t = 30
        #expect(TextInjector.focusAction(target: editor, frontmost: editor, dictate: dictate, canRestore: false) == .paste)
        #expect(TextInjector.focusAction(target: editor, frontmost: dictate, dictate: dictate, canRestore: true) == .restore)
        #expect(TextInjector.focusAction(target: editor, frontmost: dictate, dictate: dictate, canRestore: false) == .copyOnly)
        #expect(TextInjector.focusAction(target: editor, frontmost: otherApp, dictate: dictate, canRestore: true) == .copyOnly)
        #expect(TextInjector.focusAction(target: dictate, frontmost: dictate, dictate: dictate, canRestore: true) == .copyOnly)
    }

    @Test func autoHideOnlyHidesIdlePill() {
        #expect(!PillLayout.isVisible(state: .idle, autoHide: true))
        #expect(PillLayout.isVisible(state: .idle, autoHide: false))
        #expect(PillLayout.isVisible(state: .listening, autoHide: true))
        #expect(PillLayout.isVisible(state: .transcribing, autoHide: true))
        #expect(PillLayout.isVisible(state: .microphonePermission, autoHide: true))
    }

    @Test func idleTimeoutUnloadsModelAndNextDictationReloadsIt() async throws {
        let transcriber = CountingTranscriber()
        let clock = ManualClock()
        let session = DictationSession(
            audio: FixtureAudio(),
            transcriber: transcriber,
            previewInterval: .milliseconds(40),
            idleUnloadDelay: .milliseconds(80),
            clock: clock
        )
        defer {
            session.model.idleUnloadDelay = nil
            session.cancel()
            #expect(clock.sleeperCount == 0)
        }
        session.model.warmUp()

        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(80))
        await transcriber.waitFor(unloads: 1)
        #expect(session.model.status == .standby)
        #expect(await transcriber.warmUps == 1)
        #expect(await transcriber.unloads == 1)

        let formatting = TranscriptFormatting(dictionary: [], spokenPrefix: nil)
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: formatting))
        await waitUntil { session.model.status == .ready }
        await clock.waitForSleepers()
        for _ in 0..<3 {
            await clock.tick(by: .milliseconds(80))
        }
        #expect(clock.sleeperCount == 1)
        #expect(await transcriber.warmUps == 2)
        #expect(await transcriber.unloads == 1)

        guard case .transcript(let entry) = try await session.finish() else {
            Issue.record("Expected transcript after reloading from standby")
            return
        }
        #expect(entry.text == "hello world")

        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(80))
        await transcriber.waitFor(unloads: 2)
        #expect(session.model.status == .standby)
        #expect(await transcriber.unloads == 2)
    }

    @Test func disablingLivePreviewSkipsPreviewInference() async throws {
        let transcriber = CountingTranscriber()
        let clock = ManualClock()
        let session = DictationSession(
            audio: FixtureAudio(),
            transcriber: transcriber,
            previewInterval: .milliseconds(30),
            idleUnloadDelay: nil,
            clock: clock
        )
        session.livePreviewEnabled = false
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }

        let formatting = TranscriptFormatting(dictionary: [], spokenPrefix: nil)
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: formatting))
        await drainMainActor()
        #expect(clock.sleeperCount == 0)
        clock.advance(by: .milliseconds(120))
        await drainMainActor()
        #expect(session.liveTranscript.isEmpty)
        #expect(await transcriber.transcriptions == 0)

        _ = try await session.finish()
        #expect(await transcriber.transcriptions == 1)
    }

    @Test func silentStopSkipsInferenceEvenIfTheModelWouldInventText() async throws {
        let audio = StreamingFixtureAudio()
        let engine = CountingTranscriber()
        let clock = ManualClock()
        let session = DictationSession(audio: audio, transcriber: engine, previewInterval: .milliseconds(10),
                                       idleUnloadDelay: nil, clock: clock)
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        try #require(try session.start(deviceID: nil, destination: .transcript,
                                       formatting: .init(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        audio.append(value: 0, count: 16_000)
        for _ in 0..<6 {
            await clock.tick()
        }
        let outcome = try await session.finish()
        #expect(outcome == nil)
        #expect(await engine.transcriptions == 0)
    }

    @Test func inventedFillerCannotBeTypedOrDelivered() async throws {
        let audio = StreamingFixtureAudio()
        let clock = ManualClock()
        let session = DictationSession(audio: audio, transcriber: ScriptedTranscriber(guesses: ["Okay.", "Okay.", "Um, okay."]),
                                       previewInterval: .milliseconds(10), idleUnloadDelay: nil, clock: clock)
        var updates: [String] = []
        session.onTranscriptPreview = { updates.append($0) }
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        try #require(try session.start(deviceID: nil, destination: .transcript,
                                       formatting: .init(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        for _ in 0..<3 {
            audio.append(value: 0.2, count: 8_000)
            for _ in 0..<5 {
                await clock.tick()
            }
        }
        let outcome = try await session.finish()
        #expect(outcome == nil)
        #expect(updates.isEmpty)
    }

    @Test func silenceTimerWaitsForSpeechAndIgnoresMute() async throws {
        let audio = StreamingFixtureAudio()
        let session = DictationSession(audio: audio, transcriber: CountingTranscriber())
        session.livePreviewEnabled = false
        session.silenceTimeout = 1.5
        var stops = 0
        session.onPause = { stops += 1 }
        try #require(try session.start(deviceID: nil, destination: .transcript,
                                       formatting: .init(dictionary: [], spokenPrefix: nil)))
        defer { session.cancel() }
        let levels = try #require(audio.onLevelsUpdate)
        levels(SpeechMeter.rest, 3.0)
        levels([0.3], 3.3)
        levels(SpeechMeter.rest, 4.0)
        await waitUntil { session.recordingDuration == 4.0 }
        #expect(stops == 0)
        session.setMuted(true)
        let mutedSample = Wakeup()
        session.onMeterLevelsConsumed = { duration in
            if duration == 5.0 { mutedSample.fire() }
        }
        levels(SpeechMeter.rest, 5.0)
        await mutedSample.wait()
        session.onMeterLevelsConsumed = nil
        #expect(session.recordingDuration == 4.0)
        #expect(stops == 0)
        session.setMuted(false)
        levels(SpeechMeter.rest, 5.1)
        levels(SpeechMeter.rest, 5.3)
        await waitUntil { session.recordingDuration == 5.3 }
        #expect(stops == 1)
    }

    @Test func silentAudioSkipsRedundantPreviewInference() async throws {
        let audio = StreamingFixtureAudio()
        let transcriber = CountingTranscriber()
        let clock = ManualClock()
        let session = DictationSession(
            audio: audio,
            transcriber: transcriber,
            previewInterval: .milliseconds(200),
            idleUnloadDelay: nil,
            clock: clock
        )
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }

        let formatting = TranscriptFormatting(dictionary: [], spokenPrefix: nil)
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: formatting))
        await clock.waitForSleepers()

        audio.append(value: 0, count: 8_000)
        for _ in 0..<3 {
            await clock.tick()
        }
        #expect(await transcriber.transcriptions == 0)

        audio.append(value: 0.2, count: 8_000)
        await clock.tick()
        #expect(await transcriber.transcriptions == 1)

        audio.append(value: 0, count: 8_000)
        await clock.tick()
        #expect(await transcriber.transcriptions == 2)

        audio.append(value: 0, count: 8_000)
        for _ in 0..<3 {
            await clock.tick()
        }
        #expect(await transcriber.transcriptions == 2)

        session.cancel()
    }

    @Test func monoInputReusesProvidedScratchBuffer() throws {
        let stereoFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let monoFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: stereoFormat, frameCapacity: 512))
        input.frameLength = 256
        let channels = try #require(input.floatChannelData)
        for i in 0..<256 {
            channels[0][i] = 0.05
            channels[1][i] = 0.4
        }

        let scratch = try #require(AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 512))
        let output = try #require(AudioRecorder.monoInput(input, format: monoFormat, into: scratch))
        #expect(output === scratch)
        #expect(output.frameLength == 256)
        let outSamples = try #require(output.floatChannelData?[0])
        #expect(abs(outSamples[0] - 0.4) < 0.0001)
    }

    @Test func longPreviewsOnlyRerunTheNewestChunk() async throws {
        let audio = StreamingFixtureAudio()
        let transcriber = LengthRecordingTranscriber()
        let clock = ManualClock()
        let session = DictationSession(audio: audio, transcriber: transcriber, previewInterval: .milliseconds(20),
                                       idleUnloadDelay: nil, clock: clock)
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: TranscriptFormatting(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        audio.append(value: 0.2, count: ParakeetEngine.sampleRate * 40)
        await clock.tick()
        let lengths = await transcriber.lengths
        #expect(lengths.count == 3)
        #expect(lengths.allSatisfy { $0 <= ParakeetEngine.maxChunkSamples })
        #expect(session.previewCandidate.split(separator: " ").count > 1)
        session.cancel()
    }

    @Test func finalPassReusesOnlyCompleteChunksAndIncludesFreshAudio() async throws {
        let audio = StreamingFixtureAudio()
        let transcriber = LengthRecordingTranscriber()
        let clock = ManualClock()
        let session = DictationSession(audio: audio, transcriber: transcriber, previewInterval: .milliseconds(15),
                                       idleUnloadDelay: nil, clock: clock)
        let formatting = TranscriptFormatting(dictionary: [], spokenPrefix: nil)
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: formatting))
        await clock.waitForSleepers()
        let rate = ParakeetEngine.sampleRate
        audio.append(value: 0.2, count: rate * 40)
        await clock.tick()
        #expect(session.previewCandidate == "chunk1 chunk2 chunk3")
        audio.append(value: 0.2, count: rate / 2)
        guard case .transcript(let entry) = try await session.finish() else {
            Issue.record("Missing transcript")
            return
        }
        #expect(entry.text == "chunk1 chunk2 chunk4")
        #expect(entry.audioDuration == 40.5)
        #expect(entry.inferenceDuration == 0.03)
        #expect(await transcriber.lengths == [15 * rate, 15 * rate, 14 * rate, 14 * rate + rate / 2])

        audio.cancel()
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: formatting))
        audio.append(value: 0.2, count: rate)
        guard case .transcript(let next) = try await session.finish() else {
            Issue.record("Missing second transcript")
            return
        }
        #expect(next.text == "chunk5")
    }

    @Test func chunkCutMidWordDoesNotRepeatTheOverlap() async throws {
        let audio = StreamingFixtureAudio()
        let transcriber = ChunkTextTranscriber(
            fullChunk: "There are still a few open questions about the navigation menu and the color of the main button.",
            tail: "Navigation menu and the color of the main buttons. We plan to resolve those by the end of next week."
        )
        let clock = ManualClock()
        let session = DictationSession(audio: audio, transcriber: transcriber, previewInterval: .milliseconds(15),
                                       idleUnloadDelay: nil, clock: clock)
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: TranscriptFormatting(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        audio.append(value: 0.2, count: ParakeetEngine.sampleRate * 22)
        await clock.tick()
        #expect(!session.previewCandidate.isEmpty)
        guard case .transcript(let entry) = try await session.finish() else {
            Issue.record("Missing transcript")
            return
        }
        #expect(entry.text == "There are still a few open questions about the navigation menu and the color of the main buttons. We plan to resolve those by the end of next week.")
    }

    @Test func chunkMergeKeepsTheLastWordWhenOnlyOneCommonWordFollowsIt() {
        let merged = ParakeetEngine.mergeOverlappingWords(existing: ["and", "the", "cat"], incoming: ["the", "dog", "ran"])
        #expect(merged.contains("cat"))
    }

    @Test func disablingPreviewsMidCaptureStillFinishesAllRemainingChunks() async throws {
        let audio = StreamingFixtureAudio()
        let transcriber = LengthRecordingTranscriber()
        let clock = ManualClock()
        let session = DictationSession(audio: audio, transcriber: transcriber, previewInterval: .milliseconds(15),
                                       idleUnloadDelay: nil, clock: clock)
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: .init(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        let rate = ParakeetEngine.sampleRate
        audio.append(value: 0.2, count: 16 * rate)
        await clock.tick()
        #expect(session.previewCandidate == "chunk1 chunk2")
        audio.append(value: 0.2, count: rate)
        await clock.tick()
        #expect(session.previewCandidate == "chunk1 chunk3")
        session.livePreviewEnabled = false
        audio.append(value: 0.2, count: 26 * rate)
        guard case .transcript(let entry) = try await session.finish() else {
            Issue.record("Missing transcript")
            return
        }
        #expect(entry.text == "chunk1 chunk4 chunk5 chunk6")
        #expect(await transcriber.lengths == [15, 3, 4, 15, 15, 4].map { $0 * rate })
    }

    @Test func identicalFinalAudioNeedsNoSecondInference() async throws {
        let transcriber = CountingTranscriber()
        let clock = ManualClock()
        let session = DictationSession(audio: FixtureAudio(), transcriber: transcriber, previewInterval: .milliseconds(10),
                                       idleUnloadDelay: nil, clock: clock)
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: .init(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        await clock.tick()
        #expect(session.previewCandidate == "hello world")
        _ = try await session.finish()
        #expect(await transcriber.transcriptions == 1)
    }

    @Test func previewRunsOnlyWhenTheInjectedClockReachesEachDeadline() async throws {
        let audio = StreamingFixtureAudio()
        let transcriber = CountingTranscriber()
        let clock = ManualClock()
        let interval = Duration.milliseconds(30)
        let session = DictationSession(audio: audio, transcriber: transcriber, previewInterval: interval,
                                       idleUnloadDelay: nil, clock: clock)
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        try #require(try session.start(deviceID: nil, destination: .transcript,
                                       formatting: .init(dictionary: [], spokenPrefix: nil)))
        defer { session.cancel() }
        await clock.waitForSleepers()

        audio.append(value: 0.2, count: 8_000)
        clock.advance(by: interval - .milliseconds(1))
        await drainMainActor()
        #expect(clock.sleeperCount == 1)
        #expect(await transcriber.transcriptions == 0)
        await clock.tick(by: .milliseconds(1))
        #expect(await transcriber.transcriptions == 1)

        audio.append(value: 0.2, count: ParakeetEngine.sampleRate * 4)
        await clock.tick(by: interval)
        #expect(await transcriber.transcriptions == 2)
        await clock.tick(by: interval)
        #expect(await transcriber.transcriptions == 2)

        audio.append(value: 0.2, count: 8_000)
        clock.advance(by: interval)
        await drainMainActor()
        #expect(clock.sleeperCount == 1)
        #expect(await transcriber.transcriptions == 2)
        await clock.tick(by: (interval * 4) / 3 - interval)
        #expect(await transcriber.transcriptions == 3)
    }

    @Test func idleUnloadWaitsForTheFullDelayOnTheInjectedClock() async {
        let transcriber = CountingTranscriber()
        let clock = ManualClock()
        let delay = Duration.seconds(1800)
        let session = DictationSession(audio: FixtureAudio(), transcriber: transcriber,
                                       idleUnloadDelay: delay, clock: clock)
        defer {
            session.model.idleUnloadDelay = nil
            session.cancel()
            #expect(clock.sleeperCount == 0)
        }
        session.model.warmUp()
        await clock.waitForSleepers()

        clock.advance(by: delay - .seconds(1))
        await drainMainActor()
        #expect(clock.sleeperCount == 1)
        #expect(session.model.status == .ready)
        #expect(await transcriber.unloads == 0)

        clock.advance(by: .seconds(1))
        await transcriber.waitFor(unloads: 1)
        #expect(session.model.status == .standby)
        #expect(clock.sleeperCount == 0)
    }

    @Test(arguments: [false, true])
    func retryingAHeldRecordingKeepsTheModelLoaded(underMemoryPressure: Bool) async throws {
        let audio = StreamingFixtureAudio()
        let transcriber = GatedTranscriber()
        let clock = ManualClock()
        let session = DictationSession(audio: audio, transcriber: transcriber, previewInterval: .milliseconds(20),
                                       idleUnloadDelay: .seconds(60), clock: clock)
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: .init(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        audio.append(value: 0.2, count: ParakeetEngine.sampleRate * 40)
        await clock.tick()
        audio.append(value: 0.2, count: ParakeetEngine.sampleRate * 20)
        await transcriber.failNextCall()
        await #expect(throws: ParakeetError.self) { _ = try await session.finish() }
        await clock.waitForSleepers()

        let gate = await transcriber.holdNextCall()
        let retry = Task { try await session.finishHeldRecording() }
        await transcriber.entered.wait()
        if underMemoryPressure { session.model.handleMemoryPressure() } else { clock.advance(by: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await transcriber.unloads == 0)
        gate.fire()
        guard case .transcript = try await retry.value else {
            Issue.record("The retry returned nothing")
            return
        }

        // The idle timer starts again once the retry is done with the model.
        await clock.waitForSleepers()
        clock.advance(by: .seconds(60))
        await waitUntil { session.model.status == .standby }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DICTATE_BENCH_PCM"] != nil))
    func compareStopLatencyWithFullTranscription() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["DICTATE_BENCH_PCM"])
        let samples = try Data(contentsOf: URL(fileURLWithPath: path)).withUnsafeBytes {
            $0.bindMemory(to: Int16.self).map { Float($0) / 32768 }
        }
        let rate = ParakeetEngine.sampleRate
        try #require(samples.count > rate)
        let engine = ParakeetEngine()
        try await engine.warmUp()
        for _ in 0..<3 {
            let baseline = try await engine.transcribe(samples: samples)
            let audio = StreamingFixtureAudio()
            let clock = ManualClock()
            let session = DictationSession(audio: audio, transcriber: engine, previewInterval: .milliseconds(20),
                                           idleUnloadDelay: nil, clock: clock)
            session.model.warmUp()
            await waitUntil { session.model.status == .ready }
            #expect(try session.start(deviceID: nil, destination: .transcript, formatting: .init(dictionary: [], spokenPrefix: nil)))
            defer { session.cancel() }
            await clock.waitForSleepers()
            audio.append(samples.dropLast(rate / 2))
            await clock.tick()
            try #require(!session.previewCandidate.isEmpty)
            audio.append(samples.suffix(rate / 2))
            let start = ContinuousClock.now
            guard case .transcript(let entry) = try await session.finish() else {
                Issue.record("Missing final result")
                return
            }
            print("Full inference \(baseline.inferenceDurationSeconds)s, session finish \(start.duration(to: .now))")
            #expect(entry.text == baseline.text)
            #expect(entry.audioDuration == baseline.audioDurationSeconds)
        }
    }

    @Test func livePreviewGrowsWithoutRewritingAndFinalUsesAllAudio() async throws {
        let guesses = [
            "Please check my", "Please check the", "Please check the mail.",
            "Please check the male.", "Please check the mail today.",
            "Please check the mail today at", "Please check the mail today at noon."
        ]
        let audio = StreamingFixtureAudio()
        let clock = ManualClock()
        let session = DictationSession(audio: audio, transcriber: ScriptedTranscriber(guesses: guesses),
                                       previewInterval: .milliseconds(10), idleUnloadDelay: nil, clock: clock)
        var updates: [String] = []
        session.onTranscriptPreview = { updates.append($0) }
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        #expect(try session.start(deviceID: nil, destination: .transcript, formatting: .init(dictionary: [], spokenPrefix: nil)))
        await clock.waitForSleepers()
        var shown = ""
        for guess in guesses.dropLast() {
            audio.append(value: 0.2, count: 8_000)
            await clock.tick()
            #expect(session.previewCandidate == guess)
            #expect(session.liveTranscript.hasPrefix(shown))
            shown = session.liveTranscript
        }
        #expect(updates == ["Please check", "Please check the", "Please check the mail today"])
        #expect(shown == "Please check the mail today")
        audio.append(value: 0.2, count: 8_000)
        guard case .transcript(let result) = try await session.finish() else {
            Issue.record("Missing final result")
            return
        }
        #expect(result.text == guesses.last)
        #expect(session.liveTranscript.isEmpty)
        #expect(session.previewCandidate.isEmpty)
    }

    @Test func previewHoldsConfirmedWordsAcrossRevisionsAndRegressions() {
        var preview = PreviewStabilizer()
        #expect(preview.observe("Please send the doc") == nil)
        #expect(preview.observe("Please send the dog") == "Please send the")
        #expect(preview.observe("Please send the document.") == nil)
        #expect(preview.observe("Please send the document tomorrow.") == "Please send the document")
        for guess in ["Please", "", "Please send a doctor", "Please send the document today"] {
            #expect(preview.observe(guess) == nil)
            #expect(preview.confirmed == "Please send the document")
        }
        #expect(preview.observe("Please send the document today at noon") == "Please send the document today")
        #expect(preview.confirmed == "Please send the document today")
    }

    @Test func previewRefinesWordsWhenPunctuationAndEarlierSpellingImprove() {
        var preview = PreviewStabilizer()
        _ = preview.observe("We should meet at five.")
        _ = preview.observe("We should meet at five today.")
        #expect(preview.confirmed == "We should meet at five")
        #expect(preview.observe("We could meet at five, today after lunch.") == nil)
        #expect(preview.confirmed == "We should meet at five")
        let refined = preview.observe("We could meet at five, today after lunch instead.")
        #expect(refined == "We could meet at five, today after lunch")
        #expect(preview.confirmed == "We could meet at five, today after lunch")
        #expect(preview.settleStep().confirmed == "We could meet at five, today after lunch instead.")
    }

    @Test func previewRefinesWhenAnEarlierWordSplitsAndAppliesVoiceCorrections() {
        var preview = PreviewStabilizer()
        _ = preview.observe("Maybe we can meet")
        _ = preview.observe("Maybe we can meet today")
        #expect(preview.confirmed == "Maybe we can meet")
        #expect(preview.observe("May be we can meet tomorrow") == nil)
        _ = preview.observe("May be we can meet tomorrow instead")
        #expect(preview.confirmed == "May be we can meet tomorrow")

        #expect(preview.observe("May be we can.") == nil)
        #expect(preview.observe("May be we can.", settled: true) == "May be we can.")
    }

    @Test func nativeTypingAppendsWithoutSelectingExistingText() {
        let selected = CFRange(location: 4, length: 8)
        let first = TextInjector.fieldEdit(from: "", to: "Hello", selection: selected)
        #expect(first.range.location == 4 && first.range.length == 8)
        let append = TextInjector.fieldEdit(from: "Café 🌕", to: "Café 🌕 tomorrow", selection: CFRange(location: 4, length: 7))
        #expect(append.range.location == 11 && append.range.length == 0)
        #expect(append.insertion == " tomorrow")
        let final = TextInjector.fieldEdit(from: "Hello there", to: "Hello world.", selection: CFRange(location: 4, length: 11))
        #expect(final.range.location == 10 && final.range.length == 5)
        #expect(final.insertion == "world.")
    }

    @Test func undoChordIsRightOptionDeleteOnly() {
        let right = CGEventFlags(rawValue: UInt64(NX_DEVICERALTKEYMASK) | CGEventFlags.maskAlternate.rawValue)
        let left = CGEventFlags(rawValue: UInt64(NX_DEVICELALTKEYMASK) | CGEventFlags.maskAlternate.rawValue)
        #expect(UndoKey.isUndoChord(keyCode: Int64(kVK_Delete), flags: right))
        #expect(!UndoKey.isUndoChord(keyCode: Int64(kVK_Delete), flags: left))
        #expect(!UndoKey.isUndoChord(keyCode: Int64(kVK_Delete), flags: right.union(.maskCommand)))
        #expect(!UndoKey.isUndoChord(keyCode: Int64(kVK_ANSI_Z), flags: right))
    }

    @Test func liveTypingOnlyRewritesTheChangedTail() {
        #expect(TextInjector.typingEdit(from: "", to: "Hello") == (0, "Hello"))
        #expect(TextInjector.typingEdit(from: "Hello wor.", to: "Hello world.") == (1, "ld."))
        #expect(TextInjector.typingEdit(from: "Hi there", to: "") == (8, ""))
        #expect(TextInjector.typingEdit(from: "Cafe\u{301}?", to: "Café!") == (1, "!"))
    }


    @Test func rightCommandEnhancesInEitherOrderAndIgnoresOtherChords() {
        let option = NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICERALTKEYMASK)).union(.option)
        let command = NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICERCMDKEYMASK)).union(.command)
        let left = NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICELCMDKEYMASK)).union(.command)
        let both = option.union(command)
        let opt = UInt16(kVK_RightOption), cmd = UInt16(kVK_RightCommand)
        var tracker = RightOptionKeyTracker()
        #expect(tracker.handleFlagsChanged(keyCode: opt, modifierFlags: option) == .pressed)
        #expect(tracker.handleFlagsChanged(keyCode: cmd, modifierFlags: both) == .promptChord)
        #expect(tracker.handleFlagsChanged(keyCode: cmd, modifierFlags: option) == .none)
        #expect(tracker.handleFlagsChanged(keyCode: opt, modifierFlags: []) == .released(clean: true))

        #expect(tracker.handleFlagsChanged(keyCode: cmd, modifierFlags: command) == .none)
        #expect(tracker.handleFlagsChanged(keyCode: opt, modifierFlags: both) == .promptChord)
        #expect(tracker.handleFlagsChanged(keyCode: opt, modifierFlags: command) == .released(clean: true))
        #expect(tracker.handleFlagsChanged(keyCode: opt, modifierFlags: option.union(left)) == .none)
        #expect(tracker.handleFlagsChanged(keyCode: opt, modifierFlags: both) == .promptChord)
        #expect(tracker.handleKeyDown() == .chordUsed)
        #expect(tracker.handleFlagsChanged(keyCode: opt, modifierFlags: command) == .released(clean: false))
        #expect(tracker.handleFlagsChanged(keyCode: opt, modifierFlags: option) == .pressed)
        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_Command), modifierFlags: option.union(left)) == .chordUsed)
        #expect(tracker.handleFlagsChanged(keyCode: opt, modifierFlags: []) == .released(clean: false))
    }

    @Test func promptChordReplacesOrdinaryToggleAndRespectsHoldMode() {
        let hotkeys = FixtureHotkeys()
        let keyboard = DictationKeyboard(hotkeys: hotkeys)
        var actions: [DictationKeyboard.Action] = []
        keyboard.onAction = { actions.append($0); return true }
        hotkeys.onMainKeyDown?()
        hotkeys.onPromptChordDown?()
        #expect(actions.isEmpty)
        hotkeys.onMainKeyUp?()
        hotkeys.onPromptChordDown?()
        hotkeys.onMainKeyUp?()
        hotkeys.onPromptChordDown?()
        hotkeys.onMainKeyChordUsed?()
        hotkeys.onMainKeyUp?()
        #expect(actions == [.prompt, .prompt])
        keyboard.activationMode = .hold
        actions = []
        hotkeys.onMainKeyDown?()
        keyboard.recordingStarted(spaceMuteEnabled: false, accessibilityGranted: false)
        hotkeys.onPromptChordDown?()
        hotkeys.onMainKeyUp?()
        #expect(actions == [.startHold, .startPromptHold, .stopHold])
        keyboard.recordingEnded()
        actions = []
        hotkeys.onPromptChordDown?()
        hotkeys.onMainKeyChordUsed?()
        hotkeys.onMainKeyUp?()
        #expect(actions == [.startPromptHold, .cancel])
    }

    @Test func liveTypingRefinesEarlierWordsAndSettlesFinalOutputBeforeStop() async throws {
        let audio = StreamingFixtureAudio()
        let guesses = [
            "We should meet at five.",
            "We should meet at five today.",
            "We could meet at five, today after lunch.",
            "We could meet at five, today after lunch instead.",
            "We could meet at five, today after lunch instead."
        ]
        let clock = ManualClock()
        let session = DictationSession(audio: audio, transcriber: ScriptedTranscriber(guesses: guesses),
                                       previewInterval: .milliseconds(10), idleUnloadDelay: nil, clock: clock)
        var updates: [String] = []
        session.onTranscriptPreview = { updates.append($0) }
        session.model.warmUp()
        await waitUntil { session.model.status == .ready }
        try #require(try session.start(deviceID: nil, destination: .transcript,
                                   formatting: .init(dictionary: [], spokenPrefix: nil)))
        defer { session.cancel() }
        await clock.waitForSleepers()
        for guess in guesses.dropLast() {
            audio.append(value: 0.2, count: 8_000)
            await clock.tick()
            try #require(session.previewCandidate == guess)
        }
        #expect(updates == ["We should meet at five", "We could meet at five, today after lunch"])

        audio.append(value: 0, count: 8_000)
        await clock.tick()
        #expect(session.liveTranscript == "We could meet at five, today after lunch instead.")
        #expect(updates.last == "We could meet at five, today after lunch instead.")

        guard case .transcript(let entry) = try await session.finish() else {
            Issue.record("Expected final transcript")
            return
        }
        #expect(entry.text == updates.last)
    }

    @Test func meterRestsDuringSilenceRoomToneAndIsolatedClicks() {
        let meter = SpeechMeter()
        var seed: UInt32 = 37
        for tick in 0..<120 {
            var frame = (0..<341).map { _ -> Float in
                seed = 1664525 &* seed &+ 1013904223
                return tick < 20 ? 0 : (Float(seed) / Float(UInt32.max) - 0.5) * 0.007
            }
            if tick == 55 { frame[80] = 0.8 }
            #expect(frame.withUnsafeBufferPointer { meter.levels(in: $0) } == SpeechMeter.rest)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DICTATE_BENCH_PCM"] != nil))
    func meterMovesDuringSpeechThenRestsImmediately() throws {
        let path = try #require(ProcessInfo.processInfo.environment["DICTATE_BENCH_PCM"])
        let audio = try Data(contentsOf: URL(fileURLWithPath: path)).withUnsafeBytes {
            $0.bindMemory(to: Int16.self).prefix(16_000 * 10).map { Float($0) / 32_768 }
        }
        let meter = SpeechMeter()
        var activeFrames = 0
        for start in stride(from: 0, through: audio.count - 320, by: 320) {
            let levels = audio[start..<start + 320].withUnsafeBufferPointer { meter.levels(in: $0) }
            if levels != SpeechMeter.rest { activeFrames += 1 }
        }
        #expect(activeFrames > 10)
        let silence = Array(repeating: Float.zero, count: 320)
        for _ in 0..<50 {
            #expect(silence.withUnsafeBufferPointer { meter.levels(in: $0) } == SpeechMeter.rest)
        }
    }

    @Test func rightOptionTrackerOnlyTriggersOnStandaloneRightOption() {
        var tracker = RightOptionKeyTracker()
        let rightAltFlag = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | UInt(NX_DEVICERALTKEYMASK))
        let leftAltFlag = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | UInt(NX_DEVICELALTKEYMASK))
        let bothAltFlags = NSEvent.ModifierFlags(
            rawValue: NSEvent.ModifierFlags.option.rawValue | UInt(NX_DEVICERALTKEYMASK) | UInt(NX_DEVICELALTKEYMASK)
        )

        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_Option), modifierFlags: leftAltFlag) == .none)
        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_Option), modifierFlags: []) == .none)

        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), modifierFlags: rightAltFlag) == .pressed)
        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), modifierFlags: []) == .released(clean: true))

        let rightAltWithCaps = rightAltFlag.union(.capsLock)
        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), modifierFlags: rightAltWithCaps) == .pressed)
        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), modifierFlags: .capsLock) == .released(clean: true))

        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), modifierFlags: rightAltFlag.union(.command)) == .none)
        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), modifierFlags: bothAltFlags) == .none)
        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), modifierFlags: leftAltFlag) == .none)

        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), modifierFlags: rightAltFlag) == .pressed)
        #expect(tracker.handleKeyDown() == .chordUsed)
        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), modifierFlags: []) == .released(clean: false))

        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), modifierFlags: rightAltFlag) == .pressed)
        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_Shift), modifierFlags: rightAltFlag.union(.shift)) == .chordUsed)
        #expect(tracker.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), modifierFlags: .shift) == .released(clean: false))
    }

    @Test func toggleModeTriggersOnlyOnCleanRightOptionTap() {
        let hotkeys = FixtureHotkeys()
        let keyboard = DictationKeyboard(hotkeys: hotkeys)
        keyboard.activationMode = .toggle
        var toggles = 0
        keyboard.onAction = { action in
            if action == .toggle { toggles += 1 }
            return false
        }

        hotkeys.onMainKeyDown?()
        #expect(toggles == 0)
        hotkeys.onMainKeyUp?()
        #expect(toggles == 1)

        hotkeys.onMainKeyDown?()
        hotkeys.onMainKeyChordUsed?()
        hotkeys.onMainKeyUp?()
        #expect(toggles == 1)

        keyboard.recordingStarted(spaceMuteEnabled: false, accessibilityGranted: false)
        hotkeys.onMainKeyDown?()
        keyboard.recordingEnded()
        hotkeys.onMainKeyUp?()
        #expect(toggles == 1)
    }
}

@MainActor
private final class FixtureAudio: DictationAudio {
    var onLevelsUpdate: (@Sendable ([Float], Double) -> Void)?
    var muted = false
    var stops = 0
    private let samples = Array(repeating: Float(0.2), count: 8_000)

    func start(deviceID: AudioInputDevice.ID?) throws { muted = false }
    func previewSamples(from offset: Int, since count: Int) -> (samples: [Float], count: Int)? {
        guard !muted, count < samples.count else { return nil }
        return (Array(samples.dropFirst(offset)), samples.count)
    }
    func setMuted(_ muted: Bool) { self.muted = muted }
    func stop() -> [Float] {
        stops += 1
        return samples
    }
    func cancel() {}
}

@MainActor
private final class StreamingFixtureAudio: DictationAudio {
    var onLevelsUpdate: (@Sendable ([Float], Double) -> Void)?
    private var samples: [Float] = []

    func append(_ audio: ArraySlice<Float>) { samples.append(contentsOf: audio) }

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

private struct FixtureTranscriber: DictationTranscriber {
    func warmUp() async throws {}
    func unload() async {}

    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        TranscriptionResult(
            text: "quick fox literal comma hello.",
            audioDurationSeconds: 0.5,
            inferenceDurationSeconds: 0.01,
            tokenCount: 7
        )
    }
}

private actor GatedTranscriber: DictationTranscriber {
    let entered = Wakeup()
    private(set) var unloads = 0
    private var loaded = false
    private var fails = false
    private var gate: Wakeup?

    func failNextCall() { fails = true }
    func holdNextCall() -> Wakeup {
        let wakeup = Wakeup()
        gate = wakeup
        return wakeup
    }
    func warmUp() async throws { loaded = true }
    func unload() async {
        loaded = false
        unloads += 1
    }
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        guard loaded else { throw ParakeetError.modelNotLoaded }
        if fails {
            fails = false
            throw ParakeetError.missingModelOutput("encoder")
        }
        if let gate {
            self.gate = nil
            entered.fire()
            await gate.wait()
        }
        return TranscriptionResult(text: "hello world", audioDurationSeconds: 1, inferenceDurationSeconds: 0.01, tokenCount: 2)
    }
}

private actor CountingTranscriber: DictationTranscriber {
    private(set) var warmUps = 0
    private(set) var unloads = 0
    private(set) var transcriptions = 0
    private var unloadWakeups: [Wakeup] = []

    func warmUp() async throws {
        warmUps += 1
    }

    func unload() async {
        unloads += 1
        unloadWakeups.forEach { $0.fire() }
        unloadWakeups = []
    }

    func waitFor(unloads count: Int) async {
        while unloads < count, !Task.isCancelled {
            let wakeup = Wakeup()
            unloadWakeups.append(wakeup)
            await wakeup.wait()
        }
    }

    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        transcriptions += 1
        return TranscriptionResult(
            text: "hello world",
            audioDurationSeconds: Double(samples.count) / Double(ParakeetEngine.sampleRate),
            inferenceDurationSeconds: 0.01,
            tokenCount: 2
        )
    }
}

private actor LengthRecordingTranscriber: DictationTranscriber {
    private(set) var lengths: [Int] = []
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        lengths.append(samples.count)
        return TranscriptionResult(text: "chunk\(lengths.count)", audioDurationSeconds: 1, inferenceDurationSeconds: 0.01, tokenCount: 1)
    }
}

private struct ChunkTextTranscriber: DictationTranscriber {
    let fullChunk: String
    let tail: String
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        TranscriptionResult(text: samples.count == ParakeetEngine.maxChunkSamples ? fullChunk : tail,
                            audioDurationSeconds: 1, inferenceDurationSeconds: 0.01, tokenCount: 1)
    }
}

private actor StalePreviewTranscriber: DictationTranscriber {
    private(set) var previewStarted = false
    private(set) var previewSawCancel = false
    private let (untilCancelled, untilCancelledContinuation) = AsyncStream<Never>.makeStream()
    private let previewStart = Wakeup()

    func warmUp() async throws {}
    func unload() async {}

    func waitForPreviewStart() async {
        await previewStart.wait()
    }

    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        if !previewStarted {
            previewStarted = true
            previewStart.fire()
            for await _ in untilCancelled {}
            previewSawCancel = Task.isCancelled
            return TranscriptionResult(text: "stale preview", audioDurationSeconds: 0.5, inferenceDurationSeconds: 0.01, tokenCount: 2)
        }
        return TranscriptionResult(text: "final", audioDurationSeconds: 0.5, inferenceDurationSeconds: 0.01, tokenCount: 1)
    }
}

@MainActor
private final class FixtureHotkeys: DictationHotkeys {
    var onMainKeyDown: (() -> Void)?
    var onMainKeyChordUsed: (() -> Void)?
    var onMainKeyUp: (() -> Void)?
    var onPromptChordDown: (() -> Void)?
    var onPromptPressed: (() -> Void)?
    var onEscapePressed: (() -> Void)?
    func register(shortcut: DictationShortcut) -> Bool { true }
    func suspend() {}
    var capturingEscape = false
    func setEscapeCaptureEnabled(_ enabled: Bool) { capturingEscape = enabled }
    var onReturnPressed: (() -> Void)?
    func setReturnCaptureEnabled(_ enabled: Bool) {}
}

private struct ScriptedTranscriber: DictationTranscriber {
    let guesses: [String]
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        let step = samples.count / 8_000
        return TranscriptionResult(text: guesses[step - 1], audioDurationSeconds: Double(step) / 2,
                                   inferenceDurationSeconds: 0.01, tokenCount: step)
    }
}
