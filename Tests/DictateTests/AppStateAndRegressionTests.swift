import AppKit
import Carbon
import Foundation
import SwiftUI
import Testing
@testable import Dictate
@testable import ParakeetCore

@MainActor
struct AppStateAndRegressionTests {
    private func makeDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "io.github.omnididact.Dictate.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func waitUntil(
        timeoutMs: Int = 2_000,
        condition: @MainActor () -> Bool
    ) async throws {
        let steps = max(1, timeoutMs / 10)
        for _ in 0..<steps {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func toggleDictationRecordsTranscribesDeliversAndPersistsHistory() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let transcriber = MockTranscriber(text: "Ship the release today.")
        let session = DictationSession(audio: audio, transcriber: transcriber, previewInterval: .milliseconds(50), idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let hotkeys = MockHotkeys()
        let keyboard = DictationKeyboard(hotkeys: hotkeys)
        var deliveredTexts: [String] = []
        var menuBarUpdates = 0

        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: keyboard,
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            copyHandler: { _ in },
            destinationProvider: { _ in nil },
            deliverHandler: { text, _, _, _, _ in
                deliveredTexts.append(text)
                return .pasted
            }
        )
        appState.soundCues = false
        appState.haptics = false
        appState.onMenuBarNeedsUpdate = { menuBarUpdates += 1 }

        hotkeys.onMainKeyDown?()
        hotkeys.onMainKeyUp?()
        #expect(appState.dictationState == .listening)
        #expect(hotkeys.capturingEscape)

        hotkeys.onMainKeyDown?()
        hotkeys.onMainKeyUp?()
        try await waitUntil {
            if case .completed = appState.dictationState { return true }
            return false
        }

        guard case .completed(let entry, let pasted) = appState.dictationState else {
            Issue.record("Expected .completed state, got \(appState.dictationState)")
            return
        }
        #expect(pasted)
        #expect(entry.text == "Ship the release today.")
        #expect(deliveredTexts == ["Ship the release today."])
        #expect(appState.history.count == 1)
        #expect(appState.history.first?.text == "Ship the release today.")
        #expect(menuBarUpdates >= 2)

        let reloaded = AppState(
            defaults: defaults,
            session: DictationSession(audio: MockAudio(), transcriber: transcriber, idleUnloadDelay: nil),
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false
        )
        #expect(reloaded.history.count == 1)
        #expect(reloaded.history.first?.id == entry.id)
        #expect(reloaded.history.first?.text == "Ship the release today.")
    }

    @Test func cancelRecordingViaEscapeDiscardsAudioAndReturnsIdle() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let transcriber = MockTranscriber(text: "Should never appear")
        let session = DictationSession(audio: audio, transcriber: transcriber, idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let hotkeys = MockHotkeys()
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: hotkeys),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in nil }
        )
        appState.soundCues = false
        appState.haptics = false

        appState.toggleRecording()
        #expect(appState.dictationState == .listening)
        #expect(hotkeys.capturingEscape)

        hotkeys.onEscapePressed?()
        #expect(appState.dictationState == .idle)
        #expect(!hotkeys.capturingEscape)
        #expect(audio.cancelled)
        #expect(appState.history.isEmpty)
    }

    @Test func returnFinishesDictationUnlessDisabled() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let session = DictationSession(audio: audio, transcriber: MockTranscriber(text: "Send it"), idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let hotkeys = MockHotkeys()
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: hotkeys),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in nil }
        )
        appState.soundCues = false
        appState.haptics = false

        appState.returnSubmits = false
        appState.toggleRecording()
        #expect(!hotkeys.capturingReturn)
        appState.cancelRecording()

        appState.returnSubmits = true
        appState.toggleRecording()
        #expect(hotkeys.capturingReturn)
        hotkeys.onReturnPressed?()
        #expect(appState.dictationState == .transcribing)
        try await waitUntil { !hotkeys.capturingReturn }
    }

    @Test func microphoneUnauthorizedEntersPermissionState() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockAudio()
        let session = DictationSession(audio: audio, transcriber: MockTranscriber(text: "Hi"), idleUnloadDelay: nil)
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false,
            isMicrophoneAuthorized: { false }
        )

        appState.toggleRecording()
        #expect(appState.dictationState == .microphonePermission)
        #expect(!audio.started)
    }

    @Test func dictionaryAliasCaptureUpdatesEntryWithoutAddingToHistory() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let transcriber = MockTranscriber(text: "para keet.")
        let session = DictationSession(audio: audio, transcriber: transcriber, idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in nil }
        )
        appState.soundCues = false
        appState.haptics = false

        let entry = DictionaryEntry(heardAs: "", spelling: "Parakeet")
        appState.dictionary = [entry]

        appState.toggleDictionaryVoice(for: entry.id)
        #expect(appState.dictationState == .listening)
        #expect(appState.dictionaryVoiceTarget == entry.id)

        appState.toggleDictionaryVoice(for: entry.id)
        try await waitUntil { appState.dictationState == .idle }

        #expect(appState.dictionary.first?.heardAs == "para keet")
        #expect(appState.history.isEmpty)
    }

    @Test func clipboardPreviewEnhanceRetryAndCopyFlow() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let hotkeys = MockHotkeys()
        var copiedTexts: [String] = []
        let attempt = AttemptBox()

        let appState = AppState(
            defaults: defaults,
            session: DictationSession(audio: MockAudio(), transcriber: MockTranscriber(text: ""), idleUnloadDelay: nil),
            keyboard: DictationKeyboard(hotkeys: hotkeys),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            promptEnhancerOverride: { provider, style, _, draft, _ in
                let count = attempt.next()
                if count == 1 { throw PromptError.timeout }
                return "[\(provider.name)/\(style.rawValue)] \(draft)"
            },
            copyHandler: { copiedTexts.append($0) },
            destinationProvider: { _ in nil }
        )
        appState.soundCues = false
        appState.haptics = false
        appState.fallbackPromptProvider = false

        appState.previewClipboard(text: "   \n ")
        if case .error = appState.dictationState {
        } else {
            Issue.record("Expected error for empty clipboard")
        }

        appState.previewClipboard(text: "fix bug in parser")
        guard case .promptReview(let draft) = appState.dictationState else {
            Issue.record("Expected promptReview draft")
            return
        }
        #expect(draft.isDraft)
        #expect(hotkeys.capturingEscape)

        appState.confirmPrompt()
        try await waitUntil { appState.dictationState.isReview }
        guard case .promptReview(let failed) = appState.dictationState else {
            Issue.record("Expected failed review")
            return
        }
        #expect(failed.failure == PromptError.timeout.localizedDescription)
        #expect(!failed.isDraft)
        #expect(failed.text(original: false) == "fix bug in parser")

        appState.promptStyle = .general
        appState.retryPrompt()
        try await waitUntil {
            if case .promptReview(let r) = appState.dictationState { return r.entry.enhanced != nil }
            return false
        }
        guard case .promptReview(let enhanced) = appState.dictationState else {
            Issue.record("Expected enhanced review")
            return
        }
        #expect(enhanced.failure == nil)
        #expect(enhanced.text(original: false).contains("["))
        #expect(enhanced.text(original: false).contains("General] fix bug in parser"))
        #expect(enhanced.text(original: true) == "fix bug in parser")

        appState.acceptPrompt(copyOnly: true)
        #expect(copiedTexts.count == 1)
        #expect(copiedTexts[0].contains("General] fix bug in parser"))
        #expect(appState.history.isEmpty)
        #expect(!hotkeys.capturingEscape)
    }

    @Test func dictatedPromptEnhancesUpdatesHistoryAndDeletesCleanly() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let transcriber = MockTranscriber(text: "make the button blue")
        let session = DictationSession(audio: audio, transcriber: transcriber, idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let hotkeys = MockHotkeys()
        var copiedTexts: [String] = []
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: hotkeys),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            promptEnhancerOverride: { _, _, _, draft, _ in "Update the primary button background color to blue. (from: \(draft))" },
            copyHandler: { copiedTexts.append($0) },
            destinationProvider: { _ in nil }
        )
        appState.soundCues = false
        appState.haptics = false

        appState.promptShortcut()
        #expect(appState.dictationState == .listening)
        #expect(appState.promptRecording)

        appState.promptShortcut()
        try await waitUntil {
            if case .promptReview(let r) = appState.dictationState { return r.entry.enhanced != nil }
            return false
        }

        #expect(appState.history.count == 1)
        let saved = try #require(appState.history.first)
        #expect(saved.text == "make the button blue")
        #expect(saved.enhanced?.text.contains("primary button background color to blue") == true)

        appState.copyEntry(saved)
        appState.copyEnhanced(saved)
        #expect(copiedTexts == [saved.text, saved.enhanced!.text])

        appState.deleteEntry(saved)
        #expect(appState.history.isEmpty)
        #expect(appState.dictationState == .idle)
        #expect(!hotkeys.capturingEscape)
    }

    @Test func failedDeliveryCopiesAndExposesFeedback() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let transcriber = MockTranscriber(text: "Hello ambiguous window.")
        let session = DictationSession(audio: audio, transcriber: transcriber, idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        var capturedAutoFocus: Bool?
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in nil },
            deliverHandler: { _, _, _, _, autoFocus in
                capturedAutoFocus = autoFocus
                return .focusChanged
            }
        )
        appState.soundCues = false
        appState.haptics = false

        #expect(appState.autoFocusField == true)
        appState.toggleRecording()
        appState.toggleRecording()
        try await waitUntil {
            if case .completed = appState.dictationState { return true }
            return false
        }
        guard case .completed(let entry, let pasted) = appState.dictationState else {
            Issue.record("Expected .completed state")
            return
        }
        #expect(capturedAutoFocus == true)
        #expect(!pasted)
        #expect(entry.text == "Hello ambiguous window.")
        #expect(appState.lastDelivery == .focusChanged)
        #expect(appState.lastDelivery?.feedback?.contains("couldn’t return") == true)
    }

    @Test func freshInstallKeepsTheModelLoaded() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = DictationSession(audio: MockAudio(), transcriber: MockTranscriber(text: ""),
                                       idleUnloadDelay: .seconds(60))
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false
        )
        #expect(appState.idleUnloadOption == .never)
        #expect(session.idleUnloadDelay == nil)
    }

    @Test func preferencesPersistAcrossAppStateRestarts() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = AppState(
            defaults: defaults,
            session: DictationSession(audio: MockAudio(), transcriber: MockTranscriber(text: ""), idleUnloadDelay: nil),
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false
        )
        first.activationMode = .hold
        first.promptProvider = .claude
        first.promptStyle = .general
        first.fallbackPromptProvider = false
        first.pauseMediaWhileDictating = true
        first.contextualEnhance = false
        first.voiceCorrections = false
        first.learnCorrections = true
        first.pauseDelay = 3.0
        first.haptics = false
        first.holdSpaceToMute = true
        first.autoPaste = false
        first.autoFocusField = false
        first.typeWhileSpeaking = false
        first.soundCues = false
        first.autoHidePillWhenIdle = true
        first.livePreviewEnabled = false
        first.idleUnloadOption = .fifteenMinutes
        first.selectedInputUID = "test-mic-uid"
        first.spokenFormattingEnabled = true
        first.spokenFormattingPrefix = "insert"
        first.dictionary = [DictionaryEntry(heardAs: "cube ctl", spelling: "kubectl")]

        let second = AppState(
            defaults: defaults,
            session: DictationSession(audio: MockAudio(), transcriber: MockTranscriber(text: ""), idleUnloadDelay: nil),
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false
        )
        #expect(second.activationMode == .hold)
        #expect(second.promptProvider == .claude)
        #expect(second.promptStyle == .general)
        #expect(second.fallbackPromptProvider == false)
        #expect(second.pauseMediaWhileDictating == true)
        #expect(second.contextualEnhance == false)
        #expect(second.voiceCorrections == false)
        #expect(second.learnCorrections == true)
        #expect(second.pauseDelay == 3.0)
        #expect(second.haptics == false)
        #expect(second.holdSpaceToMute == true)
        #expect(second.autoPaste == false)
        #expect(second.autoFocusField == false)
        #expect(second.typeWhileSpeaking == false)
        #expect(second.soundCues == false)
        #expect(second.autoHidePillWhenIdle == true)
        #expect(second.livePreviewEnabled == false)
        #expect(second.idleUnloadOption == .fifteenMinutes)
        #expect(second.selectedInputUID == "test-mic-uid")
        #expect(second.spokenFormattingEnabled == true)
        #expect(second.spokenFormattingPrefix == "insert")
        #expect(second.dictionary.count == 1)
        #expect(second.dictionary.first?.heardAs == "cube ctl")
        #expect(second.dictionary.first?.spelling == "kubectl")
    }

    @Test func mergeOverlappingWordsHandlesBoundaryPunctuationCaseAndNonWords() {
        let midSentence = ParakeetEngine.mergeOverlappingWords(
            existing: ["We", "saw", "the", "quick", "brown", "fox."],
            incoming: ["The", "quick", "brown", "fox", "jumped", "high."]
        )
        #expect(midSentence == ["We", "saw", "the", "quick", "brown", "fox", "jumped", "high."])

        let realEnd = ParakeetEngine.mergeOverlappingWords(
            existing: ["First", "sentence."],
            incoming: ["Sentence.", "Second", "one."]
        )
        #expect(realEnd == ["First", "sentence.", "Second", "one."])

        let abbrev = ParakeetEngine.mergeOverlappingWords(
            existing: ["Costs", "ten", "U.S."],
            incoming: ["U.S.", "dollars."]
        )
        #expect(abbrev == ["Costs", "ten", "U.S.", "dollars."])

        let punct = ParakeetEngine.mergeOverlappingWords(
            existing: ["hello", "-"],
            incoming: ["...", "world"]
        )
        #expect(punct == ["hello", "-", "...", "world"])

        #expect(ParakeetEngine.mergeOverlappingWords(existing: [], incoming: ["hello"]) == ["hello"])
        #expect(ParakeetEngine.mergeOverlappingWords(existing: ["hello"], incoming: []) == ["hello"])
    }

    @Test func speechCleanupHandlesFillersCapitalizationAndDoublePunctuation() {
        #expect(SpeechCleanup.clean("Um, fix the bug.", corrections: true) == "Fix the bug.")
        #expect(SpeechCleanup.clean("Uh. Fix the bug.", corrections: true) == "Fix the bug.")
        #expect(SpeechCleanup.clean("Hello. Um. Fix the bug.", corrections: true) == "Hello. Fix the bug.")
        #expect(SpeechCleanup.clean("Hello. Um, fix the bug.", corrections: true) == "Hello. Fix the bug.")
        #expect(SpeechCleanup.clean("Hello? Uh, yes.", corrections: true) == "Hello? Yes.")
        #expect(SpeechCleanup.clean("Hello, um.", corrections: true) == "Hello.")
        #expect(SpeechCleanup.clean("Hello, um, world.", corrections: true) == "Hello, world.")
        #expect(SpeechCleanup.clean("Say uh-oh right now.", corrections: true) == "Say uh-oh right now.")
        #expect(SpeechCleanup.clean("Wait... um, okay then.", corrections: true) == "Wait... okay then.")
    }

    @Test func speechCleanupPreservesNewlinesDuringCorrectionsAndRestarts() {
        #expect(SpeechCleanup.clean("Line one\nfive, actually make it six.", corrections: true) == "Line one\nsix.")
        #expect(SpeechCleanup.clean("We saw that\nthat looks good.", corrections: true) == "We saw that\nthat looks good.")
        #expect(SpeechCleanup.clean("One. Two. Scratch that. Three, actually make it four.", corrections: true) == "One. four.")
    }

    @Test func transcriptFormattingHandlesDictionaryAndSpokenCommands() {
        let formatting = TranscriptFormatting(
            dictionary: [
                DictionaryEntry(heardAs: "swift", spelling: "Swift"),
                DictionaryEntry(heardAs: "swift UI", spelling: "SwiftUI"),
                DictionaryEntry(heardAs: "  ", spelling: "Ignored")
            ],
            spokenPrefix: "literal",
            corrections: true
        )
        #expect(formatting.apply(to: "Use swift UI and swift.") == "Use SwiftUI and Swift.")

        #expect(formatting.apply(to: "Hello literal comma world literal new line next line.") == "Hello, world\nnext line.")
        #expect(formatting.apply(to: "Call foo literal open parenthesis bar literal close parenthesis.") == "Call foo (bar)")
        #expect(formatting.apply(to: "First literal new paragraph Second.") == "First\n\nSecond.")
    }

    @Test func utf16ChunkingNeverSplitsSurrogatePairs() {
        let boundaryEmoji = String(repeating: "a", count: 19) + "🌕" + "end"
        let chunks = TextInjector.utf16Chunks(of: boundaryEmoji, maxUnits: 20)
        #expect(chunks.count == 2)
        #expect(chunks[0].count == 19)
        #expect(chunks[1].count == 5)
        for chunk in chunks {
            #expect(!UTF16.isLeadSurrogate(chunk.last!))
            #expect(!UTF16.isTrailSurrogate(chunk.first!))
        }
        let reassembled = chunks.map { String(decoding: $0, as: UTF16.self) }.joined()
        #expect(reassembled == boundaryEmoji)

        let emojis = String(repeating: "🚀", count: 15)
        let emojiChunks = TextInjector.utf16Chunks(of: emojis, maxUnits: 20)
        #expect(emojiChunks.map { String(decoding: $0, as: UTF16.self) }.joined() == emojis)
        #expect(emojiChunks.allSatisfy { $0.count <= 20 && $0.count % 2 == 0 })
    }

    @Test func sampleBufferMuteClearsPendingAudio() throws {
        let buffer = SampleBuffer()
        buffer.reset()
        let v1 = try #require(buffer.activeCaptureVersion())
        let preMute = [Float](repeating: 0.9, count: 320)
        for _ in 0..<3 {
            _ = preMute.withUnsafeBufferPointer { buffer.append($0, version: v1, voiceFrames: 1) }
        }
        buffer.setMuted(true)
        #expect(buffer.activeCaptureVersion() == nil)
        buffer.setMuted(false)
        let v2 = try #require(buffer.activeCaptureVersion())

        let postMute = [Float](repeating: 0.2, count: 320)
        for _ in 0..<10 {
            _ = postMute.withUnsafeBufferPointer { buffer.append($0, version: v2, voiceFrames: 1) }
        }
        let drained = buffer.drain()
        #expect(!drained.isEmpty)
        #expect(drained.allSatisfy { abs($0 - 0.2) < 0.0001 })
    }

    @Test func dictationKeyboardPreservesEscapeCaptureWhenPromptRemainsActive() {
        let hotkeys = MockHotkeys()
        let keyboard = DictationKeyboard(hotkeys: hotkeys)

        keyboard.setPromptActive(true)
        #expect(hotkeys.capturingEscape)

        keyboard.recordingStarted(spaceMuteEnabled: false, accessibilityGranted: false)
        #expect(hotkeys.capturingEscape)

        keyboard.recordingEnded()
        #expect(hotkeys.capturingEscape)

        keyboard.setPromptActive(false)
        #expect(!hotkeys.capturingEscape)
    }

    @Test func promptEnhancerPathsDeduplicatedAndClaudeDecodeResilient() throws {
        let paths = PromptProvider.searchPaths
        #expect(paths.count == Set(paths).count)

        let claude = PromptEnhancer(provider: .claude, style: .code)
        #expect(try claude.decode(Data(#"{"result":"Refactored prompt."}"#.utf8)) == "Refactored prompt.")
        #expect(throws: PromptError.providerMessage(.claude, "You've hit your 5-hour limit")) {
            try claude.decode(Data(#"{"is_error":true,"result":"You've hit your 5-hour limit"}"#.utf8))
        }
        #expect(throws: PromptError.failed(.claude)) {
            try claude.decode(Data(#"{"is_error":true,"result":"   "}"#.utf8))
        }

        let contexts: [EnhancementContext] = [.standard, .code, .email, .chat, .assistant, .voiceEdit]
        for context in contexts {
            for style in PromptStyle.allCases {
                #expect(!context.instructions(style: style).contains("'''"))
            }
        }
    }

    @Test func historyTimestampAndDurationFormatting() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 17, minute: 30)))
        let earlierToday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 10, minute: 15)))
        let yesterday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 14, minute: 0)))
        let lastYear = try #require(calendar.date(from: DateComponents(year: 2025, month: 6, day: 1, hour: 9, minute: 0)))

        #expect(!AppState.formattedTimestamp(earlierToday, now: now, calendar: calendar).contains("Yesterday"))
        #expect(AppState.formattedTimestamp(yesterday, now: now, calendar: calendar) == "Yesterday")
        #expect(AppState.formattedTimestamp(lastYear, now: now, calendar: calendar).contains("2025"))

        #expect(AppState.formattedDuration(0) == nil)
        #expect(AppState.formattedDuration(0.01) == nil)
        #expect(AppState.formattedDuration(4.14) == "4.1s")
        #expect(AppState.formattedDuration(75.0) == "1m 15s")
    }

    @Test func holdToTalkAndSilenceAutoStopWorkEndToEnd() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let transcriber = MockTranscriber(text: "Hold mode test.")
        let session = DictationSession(audio: audio, transcriber: transcriber, idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let hotkeys = MockHotkeys()
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: hotkeys),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in nil },
            deliverHandler: { _, _, _, _, _ in .copied }
        )
        appState.soundCues = false
        appState.haptics = false

        appState.activationMode = .hold
        hotkeys.onMainKeyDown?()
        #expect(appState.dictationState == .listening)
        hotkeys.onMainKeyUp?()
        try await waitUntil {
            if case .completed = appState.dictationState { return true }
            return false
        }
        #expect(appState.history.count == 1)
        #expect(appState.history.first?.text == "Hold mode test.")

        appState.activationMode = .toggle
        appState.pauseDelay = 1.5
        appState.toggleRecording()
        #expect(appState.dictationState == .listening)
        let onLevels = try #require(audio.onLevelsUpdate)
        onLevels([0.5], 0.5)
        onLevels(SpeechMeter.rest, 2.2)
        try await waitUntil { appState.history.count == 2 }
        #expect(appState.history.count == 2)
    }

    @Test func failedTranscriptionSavesHeardTextAndRetryRecoversTheRecording() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let transcriber = FailOnceTranscriber()
        let session = DictationSession(
            audio: MockAudio(samples: Array(repeating: Float(0.2), count: 16_000)), transcriber: transcriber, idleUnloadDelay: nil
        )
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }
        var copied: [String] = []
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            isMicrophoneAuthorized: { true },
            copyHandler: { copied.append($0) },
            destinationProvider: { _ in nil },
            deliverHandler: { _, _, _, _, _ in .copied }
        )
        appState.soundCues = false
        appState.haptics = false
        appState.livePreviewEnabled = false

        appState.toggleRecording()
        appState.toggleRecording()
        try await waitUntil { if case .error = appState.dictationState { true } else { false } }
        #expect(appState.canRetryRecording)
        #expect(appState.history.isEmpty)

        appState.retryHeldRecording()
        try await waitUntil { !appState.history.isEmpty }
        #expect(appState.history.map(\.text) == ["Whole recording."])
        #expect(copied == ["Whole recording."])
        #expect(!appState.canRetryRecording)
    }

    @Test func acceptedPromptIsNotTrimmedByTextTypedIntoAnEarlierField() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = DictationSession(
            audio: MockAudio(samples: Array(repeating: Float(0.2), count: 16_000)),
            transcriber: MockTranscriber(text: "Rough draft of the prompt."), idleUnloadDelay: nil
        )
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }
        var delivered: [String] = []
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            isMicrophoneAuthorized: { true },
            promptEnhancerOverride: { _, _, _, _, _ in "Write a clear release note for version two." },
            destinationProvider: { _ in nil },
            deliverHandler: { text, _, _, _, _ in
                delivered.append(text)
                return .pasted
            }
        )
        appState.soundCues = false
        appState.haptics = false

        appState.startRecording()
        appState.recording.handoffCommittedPrefix = "Three words typed"
        appState.enablePromptModeWhileListening()
        appState.stopAndTranscribe()
        try await waitUntil { appState.dictationState.isReview }
        appState.acceptPrompt(copyOnly: false)
        try await waitUntil { !delivered.isEmpty }
        #expect(delivered == ["Write a clear release note for version two."])
    }

    @Test func historyKeepsFiveHundredEntriesAndClearDismissesActiveReview() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let session = DictationSession(audio: audio, transcriber: MockTranscriber(text: "Newest"), idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in nil },
            deliverHandler: { _, _, _, _, _ in .copied }
        )
        appState.soundCues = false
        appState.haptics = false

        appState.history = (0..<500).map { i in
            TranscriptionEntry(text: "Entry \(i)", audioDuration: 1.0, inferenceDuration: 0.05)
        }
        appState.toggleRecording()
        appState.toggleRecording()
        try await waitUntil { appState.history.first?.text == "Newest" }
        #expect(appState.history.count == 500)
        #expect(appState.history.last?.text == "Entry 498")

        appState.previewClipboard(text: "Some draft")
        #expect(appState.promptActive)
        appState.clearHistory()
        #expect(appState.history.isEmpty)
        #expect(appState.dictationState == .idle)
    }

    @Test func promptWorkerTerminateAllSubprocessesStopsWarmWorker() async throws {
        let worker = PromptWorker()
        await worker.prepare(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"])
        PromptWorker.terminateAllSubprocesses()
        let out = try await worker.send(
            executable: URL(fileURLWithPath: "/bin/cat"),
            arguments: [],
            input: "clean",
            provider: .codex,
            timeout: .seconds(2)
        )
        #expect(out == Data("clean".utf8))
    }

    @Test func renderAllViewsAndVerifyLayouts() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = DictationSession(audio: MockAudio(), transcriber: MockTranscriber(text: "Hello"), idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in nil }
        )
        appState.soundCues = false
        appState.haptics = false

        var enhancedEntry = TranscriptionEntry(
            text: "um fix the search bar so escape clears query not closes window",
            timestamp: Date().addingTimeInterval(-86_400),
            audioDuration: 4.2,
            inferenceDuration: 0.072
        )
        enhancedEntry.enhanced = PromptRevision(
            text: "Update the search bar so pressing Escape clears the active search query without closing the window.",
            provider: .codex,
            style: .code
        )
        let todayEntry = TranscriptionEntry(
            text: "Ship the release build after running all regression tests.",
            timestamp: Date(),
            audioDuration: 2.8,
            inferenceDuration: 0.064
        )
        appState.history = [todayEntry, enhancedEntry]
        appState.dictionary = [
            DictionaryEntry(heardAs: "swift UI", spelling: "SwiftUI"),
            DictionaryEntry(heardAs: "para keet", spelling: "Parakeet")
        ]
        appState.spokenFormattingEnabled = true
        appState.selectedInputUID = "disconnected-mic-uid"

        let auditDir = ProcessInfo.processInfo.environment["DICTATE_RENDER_UI_AUDIT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let auditDir {
            try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
        }

        func render<V: View>(_ view: V, size: CGSize, name: String) throws {
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(white: 0.08, alpha: 1.0)
            let hosting = NSHostingView(rootView: ZStack {
                Color(white: 0.10)
                view
            }.frame(width: size.width, height: size.height))
            hosting.frame = CGRect(origin: .zero, size: size)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.bounds.width == size.width)
            #expect(hosting.bounds.height == size.height)

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                Issue.record("Could not create bitmap rep for \(name)")
                return
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            #expect(rep.pixelsWide > 0 && rep.pixelsHigh > 0)

            if let auditDir, let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: auditDir.appendingPathComponent("\(name).png"))
            }
        }

        try render(
            MenuBarPopoverView(appState: appState, onOpenSettings: { _ in }, onClose: {}),
            size: CGSize(width: 236, height: 328),
            name: "menubar-popover"
        )
        for tab in SettingsTab.allCases {
            let nav = SettingsNavigationState()
            nav.selectedTab = tab
            try render(
                SettingsWindowView(appState: appState, navigation: nav),
                size: CGSize(width: 680, height: 500),
                name: "settings-\(tab.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))"
            )
        }

        let pillStates: [(String, DictationState, CGSize, Bool)] = [
            ("pill-idle", .idle, PillLayout.size(for: .idle), false),
            ("pill-listening", .listening, PillLayout.size(for: .listening), false),
            ("pill-listening-expanded", .listening, PillLayout.listeningSize(characters: 64, expanded: true), true),
            ("pill-transcribing", .transcribing, PillLayout.size(for: .transcribing), false),
            ("pill-enhancing", .enhancing("Codex"), PillLayout.size(for: .enhancing("Codex")), false),
            ("pill-completed", .completed(todayEntry, pasted: true), PillLayout.size(for: .completed(todayEntry, pasted: true)), false),
            ("pill-completed-fallback", .completed(todayEntry, pasted: false), CGSize(width: 268, height: PillLayout.bar.height), false),
            ("pill-error", .error("Claude Code: You've hit your 5-hour limit"), PillLayout.size(for: .error("Claude Code: You've hit your 5-hour limit")), false),
            ("pill-review-draft", .promptReview(PromptReview(entry: todayEntry, failure: nil)), PillLayout.canvas, false),
            ("pill-review-enhanced", .promptReview(PromptReview(entry: enhancedEntry, failure: nil)), PillLayout.canvas, false),
            ("pill-review-failure", .promptReview(PromptReview(entry: todayEntry, failure: "Claude Code: You've hit your 5-hour limit · resets 6pm")), PillLayout.canvas, false)
        ]

        for (name, state, size, expanded) in pillStates {
            let presentation = PillPresentation()
            presentation.state = state
            presentation.size = size
            presentation.expanded = expanded
            presentation.offset = .zero
            try render(PillView(appState: appState, presentation: presentation), size: PillLayout.canvas, name: name)
        }

        try render(
            PromptReviewView(appState: appState, review: PromptReview(entry: todayEntry, failure: nil))
                .font(DictateTheme.text).foregroundStyle(.white).environment(\.colorScheme, .dark),
            size: PillLayout.canvas, name: "review-direct-draft"
        )
        try render(
            PromptReviewView(appState: appState, review: PromptReview(entry: enhancedEntry, failure: nil))
                .font(DictateTheme.text).foregroundStyle(.white).environment(\.colorScheme, .dark),
            size: PillLayout.canvas, name: "review-direct-enhanced"
        )
        try render(
            PromptReviewView(appState: appState, review: PromptReview(entry: todayEntry, failure: "Claude Code: You've hit your 5-hour limit · resets 6pm"))
                .font(DictateTheme.text).foregroundStyle(.white).environment(\.colorScheme, .dark),
            size: PillLayout.canvas, name: "review-direct-failure"
        )
    }

    @Test func smartCaretSpacingAndCapitalizationAtInsertionPoint() {
        #expect(TextInjector.contextualInsertText("Hello world.", preceding: "") == "Hello world.")
        #expect(TextInjector.contextualInsertText("How are you?", preceding: "d.") == " How are you?")
        #expect(TextInjector.contextualInsertText("How are you?", preceding: ". ") == "How are you?")
        #expect(TextInjector.contextualInsertText("Fix the bug", preceding: "d ") == "fix the bug")
        #expect(TextInjector.contextualInsertText("Fix the bug", preceding: "ld") == " fix the bug")
        #expect(TextInjector.contextualInsertText("API keys work", preceding: "e ") == "API keys work")
        #expect(TextInjector.contextualInsertText("SwiftUI views", preceding: "e ") == "SwiftUI views")
        #expect(TextInjector.contextualInsertText("I'm ready", preceding: "e ") == "I'm ready")
        #expect(TextInjector.contextualInsertText("I think so", preceding: ", ") == "I think so")
        #expect(TextInjector.contextualInsertText("Hello", preceding: "(") == "Hello")
        #expect(TextInjector.contextualInsertText(", world", preceding: "hi") == ", world")
        #expect(TextInjector.contextualInsertText("Next line.", preceding: ".\n") == "Next line.")
    }

    @Test func voiceSnippetsSpokenCasingAndCodePeriodStripping() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let fixedDate = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 18, minute: 30)))

        let formatting = TranscriptFormatting(
            dictionary: [
                DictionaryEntry(heardAs: "my standup", spelling: "Date: {date}\\nLink: {clipboard}")
            ],
            spokenPrefix: "literal",
            corrections: true,
            stripShortTrailingPeriod: true,
            now: fixedDate,
            clipboard: "https://example.com/pr/42"
        )
        let expanded = formatting.apply(to: "my standup")
        #expect(expanded.contains("2026-12-15"))
        #expect(expanded.contains("\nLink: https://example.com/pr/42"))

        #expect(formatting.apply(to: "Set literal camel user profile id, then run.") == "Set userProfileId, then run")
        #expect(formatting.apply(to: "literal snake max retry count.") == "max_retry_count")
        #expect(formatting.apply(to: "literal pascal dictation session.") == "DictationSession")
        #expect(formatting.apply(to: "literal kebab primary action button.") == "primary-action-button")
        #expect(formatting.apply(to: "literal caps max retries.") == "MAX_RETRIES")

        #expect(formatting.apply(to: "git status.") == "git status")
        #expect(formatting.apply(to: "Fix the bug. Add tests.") == "Fix the bug. Add tests.")
        #expect(formatting.apply(to: "Wait...") == "Wait...")
    }

    @Test func promptEnhancementAutomaticallyFallsBackToAlternateProvider() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let attempted = ProviderLog()
        let appState = AppState(
            defaults: defaults,
            session: DictationSession(audio: MockAudio(), transcriber: MockTranscriber(text: ""), idleUnloadDelay: nil),
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            promptEnhancerOverride: { provider, _, _, draft, _ in
                attempted.record(provider)
                if provider == .claude {
                    throw PromptError.providerMessage(.claude, "You've hit your 5-hour limit")
                }
                return "Fallback rewrite: \(draft)"
            },
            destinationProvider: { _ in nil }
        )
        appState.promptProvider = .claude
        appState.fallbackPromptProvider = true

        appState.previewClipboard(text: "fix flaky test")
        appState.confirmPrompt()
        try await waitUntil {
            if case .promptReview(let r) = appState.dictationState { return r.entry.enhanced != nil }
            return false
        }
        guard case .promptReview(let review) = appState.dictationState else {
            Issue.record("Expected fallback review")
            return
        }
        #expect(attempted.snapshot() == [.claude, .codex])
        #expect(review.failure == nil)
        #expect(review.entry.enhanced?.provider == .codex)
        #expect(review.text(original: false) == "Fallback rewrite: fix flaky test")
    }

    @Test func reviewKeyHandlerMapsKeyboardShortcutsCleanly() {
        #expect(ReviewKeyHandler.action(keyCode: Int64(kVK_Return), flags: [], isDraft: true, hasRevision: false) == .confirm)
        #expect(ReviewKeyHandler.action(keyCode: Int64(kVK_Tab), flags: [], isDraft: false, hasRevision: true) == .toggleOriginal)
        #expect(ReviewKeyHandler.action(keyCode: Int64(kVK_Tab), flags: [], isDraft: true, hasRevision: false) == nil)
        #expect(ReviewKeyHandler.action(keyCode: Int64(kVK_ANSI_C), flags: .maskCommand, isDraft: false, hasRevision: true) == .copy)
        #expect(ReviewKeyHandler.action(keyCode: Int64(kVK_ANSI_R), flags: .maskCommand, isDraft: false, hasRevision: true) == .retry)
        #expect(ReviewKeyHandler.action(keyCode: Int64(kVK_ANSI_C), flags: .maskCommand, isDraft: true, hasRevision: false) == nil)
        #expect(ReviewKeyHandler.action(keyCode: Int64(kVK_Return), flags: .maskShift, isDraft: false, hasRevision: true) == nil)
    }

    @Test func pasteFromHistoryDeliversOriginalOrEnhancedText() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var pasted: [String] = []
        let appState = AppState(
            defaults: defaults,
            session: DictationSession(audio: MockAudio(), transcriber: MockTranscriber(text: ""), idleUnloadDelay: nil),
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false,
            destinationProvider: { _ in nil },
            deliverHandler: { text, autoPaste, _, _, _ in
                #expect(autoPaste)
                pasted.append(text)
                return .pasted
            }
        )
        var entry = TranscriptionEntry(text: "raw version", audioDuration: 1.0, inferenceDuration: 0.05)
        entry.enhanced = PromptRevision(text: "polished version", provider: .codex, style: .code)

        appState.pasteEntry(entry, enhanced: false)
        try await waitUntil { pasted.count == 1 }
        appState.pasteEntry(entry, enhanced: true)
        try await waitUntil { pasted.count == 2 }
        #expect(pasted == ["raw version", "polished version"])
    }

    @Test func pasteFromHistoryIsIgnoredWhileRecording() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = DictationSession(audio: MockAudio(), transcriber: MockTranscriber(text: ""), idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }
        var pasted = 0
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in nil },
            deliverHandler: { _, _, _, _, _ in
                pasted += 1
                return .pasted
            }
        )
        appState.soundCues = false
        appState.haptics = false

        appState.toggleRecording()
        try await waitUntil { appState.dictationState == .listening }
        appState.pasteEntry(TranscriptionEntry(text: "old", audioDuration: 1, inferenceDuration: 0))

        #expect(appState.dictationState == .listening)
        #expect(pasted == 0)
        appState.cancelRecording()
    }

    @Test func audioDeviceLostFinishesAndTranscribesCapturedSpeech() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let session = DictationSession(audio: audio, transcriber: MockTranscriber(text: "Saved before unplug."), idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            autoWarmUp: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in nil },
            deliverHandler: { _, _, _, _, _ in .copied }
        )
        appState.soundCues = false
        appState.haptics = false

        appState.toggleRecording()
        #expect(appState.dictationState == .listening)
        audio.onConfigurationLost?()
        try await waitUntil { appState.history.first?.text == "Saved before unplug." }
        #expect(appState.history.first?.text == "Saved before unplug.")
    }
}

private final class ProviderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [PromptProvider] = []
    func record(_ p: PromptProvider) { lock.lock(); items.append(p); lock.unlock() }
    func snapshot() -> [PromptProvider] { lock.lock(); defer { lock.unlock() }; return items }
}

private final class AttemptBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

@MainActor
final class MockAudio: DictationAudio {
    var onLevelsUpdate: (@Sendable ([Float], Double) -> Void)?
    var onConfigurationLost: (() -> Void)?
    let samples: [Float]
    private(set) var started = false
    private(set) var cancelled = false

    init(samples: [Float] = []) { self.samples = samples }

    func start(deviceID: AudioInputDevice.ID?) throws {
        started = true
        cancelled = false
    }

    func previewSamples(from offset: Int, since count: Int) -> (samples: [Float], count: Int)? {
        guard count < samples.count else { return nil }
        return (Array(samples.dropFirst(offset)), samples.count)
    }

    func setMuted(_ muted: Bool) {}
    func stop() -> [Float] { samples }
    func cancel() { cancelled = true }
}

struct MockTranscriber: DictationTranscriber {
    let text: String
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        TranscriptionResult(
            text: text,
            audioDurationSeconds: Double(samples.count) / Double(ParakeetEngine.sampleRate),
            inferenceDurationSeconds: 0.05,
            tokenCount: max(1, text.split(separator: " ").count)
        )
    }
}

@MainActor
final class MockHotkeys: DictationHotkeys {
    var onMainKeyDown: (() -> Void)?
    var onMainKeyChordUsed: (() -> Void)?
    var onMainKeyUp: (() -> Void)?
    var onPromptChordDown: (() -> Void)?
    var onPromptPressed: (() -> Void)?
    var onEscapePressed: (() -> Void)?
    var capturingEscape = false
    func register(shortcut: DictationShortcut) -> Bool { true }
    func suspend() {}
    func setEscapeCaptureEnabled(_ enabled: Bool) { capturingEscape = enabled }
    var onReturnPressed: (() -> Void)?
    var capturingReturn = false
    func setReturnCaptureEnabled(_ enabled: Bool) { capturingReturn = enabled }
}

private actor FailOnceTranscriber: DictationTranscriber {
    private var failed = false
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        guard failed else {
            failed = true
            throw ParakeetError.missingModelOutput("encoder")
        }
        return TranscriptionResult(text: "Whole recording.", audioDurationSeconds: 1, inferenceDurationSeconds: 0.01, tokenCount: 2)
    }
}
