import AppKit
import Testing
@testable import Dictate

@MainActor
struct PromptReviewTests {
    private final class Recorder: @unchecked Sendable {
        var instruction: String?
        var context: EnhancementContext?
        var delivered: [(text: String, destination: TextInjector.Destination?, selection: TextSelectionSnapshot?)] = []
    }

    /// An app with "Hello there" selected in a field, and a transcriber that hears "make it shorter".
    private struct Harness {
        let appState: AppState
        let hotkeys: MockHotkeys
        let recorder: Recorder
        let suite: String
    }

    private func makeHarness() async throws -> Harness {
        let suite = "io.github.omnididact.Dictate.review-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = DictationSession(audio: MockAudio(samples: Array(repeating: Float(0.2), count: 16_000)),
                                       transcriber: MockTranscriber(text: "make it shorter"), idleUnloadDelay: nil)
        session.model.warmUp()
        try await waitUntil { session.model.status == .ready }

        let hotkeys = MockHotkeys()
        let recorder = Recorder()
        let app = NSRunningApplication.current
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: hotkeys),
            isMicrophoneAuthorized: { true },
            promptEnhancerOverride: { _, _, context, draft, instruction in
                recorder.context = context
                recorder.instruction = instruction
                return "Shorter: \(draft)"
            },
            copyHandler: { _ in },
            destinationProvider: { _ in TextInjector.Destination(application: app, restoreFromDictate: false) },
            selectionProvider: { _ in
                TextSelectionSnapshot(pid: getpid(), element: AXUIElementCreateApplication(getpid()),
                                      range: CFRange(location: 0, length: 11), text: "Hello there")
            },
            deliverHandler: { text, _, destination, selection, _ in
                recorder.delivered.append((text, destination, selection))
                return .pasted
            }
        )
        appState.soundCues = false
        appState.haptics = false
        appState.autoPaste = true
        return Harness(appState: appState, hotkeys: hotkeys, recorder: recorder, suite: suite)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out")
    }

    @Test func spokenEditOfSelectedTextReplacesTheSelection() async throws {
        let harness = try await makeHarness()
        let appState = harness.appState
        defer { UserDefaults.standard.removePersistentDomain(forName: harness.suite) }

        #expect(appState.openSelectionIfAvailable())
        #expect(appState.shownReview?.isDraft == true)
        #expect(appState.review?.title == "Selection")
        appState.toggleRecording()
        #expect(appState.dictationState == .listening)
        #expect(appState.isEditingSelection)
        appState.toggleRecording()
        try await waitUntil { appState.dictationState.isReview }
        #expect(harness.recorder.instruction == "make it shorter")
        #expect(harness.recorder.context == .voiceEdit)
        #expect(harness.recorder.delivered.isEmpty)

        appState.confirmPrompt()
        try await waitUntil { !harness.recorder.delivered.isEmpty }
        let delivered = try #require(harness.recorder.delivered.first)
        #expect(delivered.text == "Shorter: Hello there")
        #expect(delivered.selection?.text == "Hello there")
        #expect(delivered.destination?.application == .current)
        #expect(appState.history.isEmpty)
        #expect(appState.review == nil)
        #expect(!harness.hotkeys.capturingEscape)
    }

    @Test func cancellingASpokenEditReleasesEscape() async throws {
        let harness = try await makeHarness()
        let appState = harness.appState
        defer { UserDefaults.standard.removePersistentDomain(forName: harness.suite) }

        appState.openSelectionIfAvailable()
        appState.toggleRecording()
        harness.hotkeys.onEscapePressed?()

        #expect(appState.dictationState == .idle)
        #expect(!harness.hotkeys.capturingEscape)
    }

    @Test func pastingFromHistoryEndsTheOpenReview() async throws {
        let harness = try await makeHarness()
        let appState = harness.appState
        defer { UserDefaults.standard.removePersistentDomain(forName: harness.suite) }

        appState.openSelectionIfAvailable()
        appState.pasteEntry(TranscriptionEntry(text: "Older", audioDuration: 0, inferenceDuration: 0))

        #expect(!harness.hotkeys.capturingEscape)
        #expect(appState.canSwitchToPrompt)
    }

    @Test func aReviewYieldsAnOutcomeOnlyOnceThereIsAVersionToTake() {
        var review = PromptReview(origin: .prompt,
                                  entry: TranscriptionEntry(text: "raw", audioDuration: 1, inferenceDuration: 0.1))
        if review.accept(copyOnly: false) != nil { Issue.record("A draft has no version to take") }

        review.entry.enhanced = PromptRevision(text: "rewritten", provider: .codex, style: .code)
        guard case .insert(let inserted, _) = review.accept(copyOnly: false) else {
            Issue.record("Expected insert")
            return
        }
        #expect(inserted.text == "rewritten")
        review.showOriginal = true
        guard case .copy(let copied) = review.accept(copyOnly: true) else {
            Issue.record("Expected copy")
            return
        }
        #expect(copied.text == "raw")
    }
}
