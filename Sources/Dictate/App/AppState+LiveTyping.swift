import AppKit

extension AppState {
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
