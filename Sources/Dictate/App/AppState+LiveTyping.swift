import AppKit

extension AppState {
    var isStreamingStalled: Bool {
        dictationState == .listening && !promptRecording && session.streamingStalled
    }

    var isBufferingLiveOutput: Bool {
        dictationState == .listening
            && !promptRecording
            && dictionaryVoiceTarget == nil
            && !isEditingSelection
            && autoPaste
            && (output.status.isInBackground || output.status.isBuffering)
    }

    /// What live typing is doing, for the pill. It reads `.inactive` as soon as recording stops or is cancelled.
    var liveTypingStatus: LiveTypingStatus {
        guard dictationState == .listening, !promptRecording, autoPaste, typeWhileSpeaking, livePreviewEnabled,
              dictionaryVoiceTarget == nil, !isEditingSelection else { return .inactive }
        return output.status.typing
    }

    var canToggleTargetLock: Bool {
        dictationState == .listening && output.status.target != nil
    }

    func toggleTargetLock() {
        guard dictationState == .listening else { return }
        output.toggleLock()
    }

    func handleFocusChange(_ event: FocusChangeEvent) {
        guard dictationState == .listening else { return }
        output.focusChanged(event)
    }

    func makeOutput(destination: TextInjector.Destination?, isDictation: Bool = false,
                    paused: Bool = false) -> LiveOutput {
        LiveOutput(
            destination: destination,
            isDictation: isDictation,
            paused: paused,
            lock: lockTargetByDefault,
            environment: LiveOutput.Environment(
                options: { [weak self] in
                    guard let self else { return .init() }
                    return .init(autoPaste: autoPaste, typeWhileSpeaking: typeWhileSpeaking, autoFocus: autoFocusField)
                },
                copy: copyHandler,
                paste: deliverHandler,
                changed: { [weak self] in self?.onPillVisibilityNeedsUpdate?() }
            )
        )
    }
}
