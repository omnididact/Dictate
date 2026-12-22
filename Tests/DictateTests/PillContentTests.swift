import AppKit
import Testing
@testable import Dictate

@MainActor
struct PillContentTests {
    private let appState: AppState
    private let app = NSRunningApplication.current
    private var name: String { DictationTarget.from(application: app).appName }

    init() async throws {
        // Without it `NSRunningApplication.current` has no pid or name when this suite runs alone.
        _ = NSApplication.shared
        let suite = "io.github.omnididact.Dictate.pill-content.\(UUID().uuidString)"
        let session = DictationSession(audio: MockAudio(samples: []), transcriber: MockTranscriber(text: ""),
                                       idleUnloadDelay: nil)
        session.model.warmUp()
        for _ in 0..<200 where session.model.status != .ready { try await Task.sleep(for: .milliseconds(10)) }
        appState = AppState(
            defaults: UserDefaults(suiteName: suite)!,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockHotkeys()),
            copyHandler: { _ in }
        )
        UserDefaults().removePersistentDomain(forName: suite)
        appState.availablePromptProviders = [.codex]
        appState.hasAutoPastePermission = true
        appState.autoPaste = true
        appState.typeWhileSpeaking = true
    }

    /// Starts listening with a target in this process; `field: false` leaves it with no text field.
    private func listen(field: Bool = true, lock: Bool = false, paused: Bool = false, secure: Bool = false) {
        let memory = MemoryField()
        memory.focus = nil
        memory.inputs[MemoryField.main]!.secure = secure
        appState.output = LiveOutput(
            destination: TextInjector.Destination(application: app, restoreFromDictate: false),
            isDictation: true, paused: paused, lock: lock,
            environment: LiveOutput.Environment(
                options: { .init(autoPaste: true, typeWhileSpeaking: true, autoFocus: field) },
                access: { _ in memory }
            )
        )
        appState.dictationState = .listening
    }

    private func switchAway() throws {
        let other = try #require(NSWorkspace.shared.runningApplications.first {
            $0.processIdentifier != app.processIdentifier
        })
        appState.handleFocusChange(FocusChangeEvent(
            application: other, focusedElement: nil, hasTextInput: false, isSecureInput: false,
            isAddressBar: false, isTerminal: false, fieldLabel: nil, isInitialAppActivation: true
        ))
        #expect(appState.isTargetInBackground)
    }

    private var content: PillContent { appState.pillContent(for: appState.dictationState, expanded: false) }

    @Test func captions() async throws {
        typealias Caption = PillContent.Caption
        let pid = app.processIdentifier
        let rows: [(String, () async throws -> Void, Caption)] = [
            ("copy only", { listen(); appState.autoPaste = false },
             Caption(text: "Copy only · text goes to the clipboard")),
            ("prompt draft", { listen(paused: true) },
             Caption(text: "Prompt draft · you review it before it’s inserted", tone: .prompt)),
            ("no target, paste on stop",
             { appState.output = LiveOutput(); appState.dictationState = .listening; appState.typeWhileSpeaking = false },
             Caption(text: "Pastes into the focused field when you stop")),
            ("field", { listen() }, Caption(text: name, app: pid)),
            ("locked", { listen(lock: true) }, Caption(text: "\(name) (locked)", app: pid)),
            // Stop pastes into a frontmost app even when no field was found.
            ("no field", { listen(field: false) },
             Caption(text: "No text field — will paste into \(name) on stop", tone: .attention)),
            ("password field", {
                listen(secure: true)
                appState.output.commit("Hi")
                // The typer finds out it is a password field on its first, asynchronous write.
                for _ in 0..<200 where appState.output.status.typing != .noTarget {
                    try await Task.sleep(for: .milliseconds(10))
                }
            },
             Caption(text: "No text field — will copy on stop", tone: .attention)),
            // Stop returns to a pinned app, or one with a known field, and pastes there.
            ("background, locked", { listen(lock: true); try switchAway() },
             Caption(text: "Not typing — will paste into \(name) on stop", tone: .attention)),
            ("background, following a field", { listen(); try switchAway() },
             Caption(text: "Not typing — will paste into \(name) on stop", tone: .attention)),
            ("background, no field", { listen(field: false); try switchAway() },
             Caption(text: "Not typing — click a text field (text will be copied)", tone: .attention)),
            ("background, no paste permission",
             { listen(lock: true); try switchAway(); appState.hasAutoPastePermission = false },
             Caption(text: "Not typing — click a text field (text will be copied)", tone: .attention)),
        ]
        for (label, arrange, expected) in rows {
            appState.autoPaste = true
            appState.typeWhileSpeaking = true
            appState.hasAutoPastePermission = true
            try await arrange()
            #expect(content.caption == expected, "\(label)")
            #expect(content.size.height == PillLayout.bar.height + PillLayout.captionHeight, "\(label)")
        }
        #expect(appState.pillContent(for: .listening, expanded: true).caption == nil)
    }

    @Test func buttons() {
        typealias Control = PillContent.Control
        let entry = TranscriptionEntry(text: "Done.", audioDuration: 1, inferenceDuration: 0.1)
        let prompt = Control.prompt(provider: .codex, active: false)
        let rows: [(DictationState, PillContent.Leading?, [Control])] = [
            (.idle, .record, [prompt, .settings]),
            (.transcribing, .icon("waveform", .processing, pulses: true), [.stopTranscribing]),
            (.enhancing("Codex"), .icon("sparkles", .prompt, pulses: true), [.cancelEnhancement]),
            (.promptReview, nil, []),
            (.microphonePermission, .icon("mic.slash.fill", .attention), [.allowMicrophone, .dismissMicrophone]),
            (.error("x"), .icon("exclamationmark.triangle.fill", .failure), [.record, .dismissError]),
            (.completed(entry, pasted: true), .record, [.copy(entry)]),
        ]
        for (state, leading, controls) in rows {
            let content = appState.pillContent(for: state, expanded: false)
            #expect(content.leading == leading, "\(state)")
            #expect(content.controls == controls, "\(state)")
        }

        appState.lastDelivery = .needsAccessibility
        let failed = appState.pillContent(for: .completed(entry, pasted: false), expanded: false)
        #expect(failed.leading == .icon("doc.on.clipboard", .attention))
        #expect(failed.controls == [.fixAccessibility, .copy(entry)])

        listen(lock: true)
        #expect(content.leading == .stop)
        #expect(content.controls == [
            .mute(muted: false), .lock(locked: true, buffered: false, app: name), .expand, prompt,
        ])
        appState.availablePromptProviders = []
        #expect(!content.controls.contains(prompt))
        #expect(appState.pillContent(for: .idle, expanded: false).controls.first == .prompt(provider: nil, active: false))
    }
}
