import AppKit

/// The last health the current live typer reported, tied to that typer.
struct LiveTyperHealth: Equatable {
    let typer: ObjectIdentifier
    let status: LiveTypingStatus
}

extension AppState {
    var isStreamingStalled: Bool {
        dictationState == .listening && !recording.promptRecording && session.streamingStalled
    }

    var isBufferingLiveOutput: Bool {
        dictationState == .listening
            && !recording.promptRecording
            && dictionaryVoiceTarget == nil
            && selection == nil
            && autoPaste
            && (recording.isTargetInBackground || recording.liveBufferNotice)
    }

    /// What live typing is doing, for the pill. Derived from recording state, so it reads
    /// `.inactive` as soon as recording stops or is cancelled.
    var liveTypingStatus: LiveTypingStatus {
        guard dictationState == .listening, !recording.promptRecording, autoPaste, typeWhileSpeaking, livePreviewEnabled,
              dictionaryVoiceTarget == nil, selection == nil else { return .inactive }
        guard let typer = recording.liveTyper, let target = recording.activeTarget, target.pid == typer.pid else { return .noTarget }
        if recording.isTargetInBackground { return .stalled }
        if let health = recording.liveTyperHealth, health.typer == ObjectIdentifier(typer) { return health.status }
        return target.hasField ? .typing : .noTarget
    }

    func refreshLiveTypingHealth() {
        guard let typer = recording.liveTyper else {
            if recording.liveTyperHealth != nil { recording.liveTyperHealth = nil }
            return
        }
        let status: LiveTypingStatus
        if typer.refusedSecureField {
            status = .noTarget
        } else if typer.isStalled {
            status = .stalled
        } else if !typer.typed.isEmpty || recording.activeTarget?.hasField == true {
            status = .typing
        } else {
            status = .noTarget
        }
        let health = LiveTyperHealth(typer: ObjectIdentifier(typer), status: status)
        if recording.liveTyperHealth != health { recording.liveTyperHealth = health }
        let buffering = typer.isStalled
        if recording.liveBufferNotice != buffering {
            recording.liveBufferNotice = buffering
            onPillVisibilityNeedsUpdate?()
        }
    }

    private func observeLiveTyper(_ typer: LiveTyper) {
        guard typer.onStateChange == nil else { return }
        typer.onStateChange = { [weak self] in self?.refreshLiveTypingHealth() }
    }

    var canToggleTargetLock: Bool {
        dictationState == .listening && recording.activeTarget != nil
    }

    func toggleTargetLock() {
        guard dictationState == .listening, recording.activeTarget != nil else { return }
        recording.isTargetLocked.toggle()
        onPillVisibilityNeedsUpdate?()
    }

    func handleFocusChange(_ event: FocusChangeEvent) {
        guard dictationState == .listening, dictionaryVoiceTarget == nil, selection == nil else { return }
        guard !recording.handoffInProgress else {
            // The tracker won't report this focus again, so handle it once the handoff finishes.
            recording.pendingFocusEvent = event
            return
        }

        let currentPID = recording.activeTarget?.pid
        let currentHasField = recording.activeTarget?.hasField ?? false
        let sameField = InputFieldResolver.isSameLogicalField(event.focusedElement, recording.activeTarget?.element)
        let observed = event.observed(sameAsCurrentField: sameField)

        switch TargetRoutingPolicy.evaluate(
            currentTargetPID: currentPID,
            currentTargetHasField: currentHasField,
            isLocked: recording.isTargetLocked,
            observed: observed
        ) {
        case .keepCurrent(let frontmostMatchesTarget):
            let wasInBackground = recording.isTargetInBackground
            let nowInBackground = (recording.activeTarget != nil && !frontmostMatchesTarget)
            if recording.isTargetInBackground != nowInBackground {
                recording.isTargetInBackground = nowInBackground
                onPillVisibilityNeedsUpdate?()
            }
            if wasInBackground && !nowInBackground,
               !recording.promptRecording, autoPaste, typeWhileSpeaking {
                let segment = recording.liveSegment(of: committedTranscript)
                if !segment.isEmpty {
                    recording.liveTyper?.syncLive(segment, allowShrink: false)
                }
            }

        case .attachToFocusedField:
            let pid = event.application.processIdentifier
            if !recording.promptRecording, let typer = recording.liveTyper, typer.pid == pid, !typer.typed.isEmpty {
                // The typer has been typing at the keyboard focus in this app, which is this field:
                // name it as the target rather than starting over in a new typer.
                recording.activeTarget = DictationTarget(
                    pid: pid,
                    appName: observed.appName,
                    bundleIdentifier: observed.bundleIdentifier,
                    fieldLabel: event.fieldLabel,
                    element: event.focusedElement,
                    isTerminal: event.isTerminal
                )
                recording.isTargetInBackground = false
                pasteDestination = TextInjector.Destination(
                    application: event.application,
                    restoreFromDictate: false,
                    returnToTarget: true,
                    preferredElement: event.focusedElement
                )
                if let element = event.focusedElement {
                    InputFieldResolver.rememberFocusedElement(element, in: pid)
                }
                onPillVisibilityNeedsUpdate?()
            } else {
                startHandoff(to: event, appName: observed.appName)
            }

        case .handoffToFocusedField:
            startHandoff(to: event, appName: observed.appName)
        }
        refreshLiveTypingHealth()
    }

    private func startHandoff(to event: FocusChangeEvent, appName: String) {
        recording.handoffTask?.cancel()
        recording.handoffTask = Task { @MainActor [weak self] in
            await self?.performLiveHandoff(to: event, appName: appName)
            guard !Task.isCancelled, let self, let pending = self.recording.pendingFocusEvent else { return }
            self.recording.pendingFocusEvent = nil
            self.handleFocusChange(pending)
        }
    }

    private func performLiveHandoff(to event: FocusChangeEvent, appName: String) async {
        recording.handoffInProgress = true
        recording.pendingFocusEvent = nil
        // A cancelled handoff belongs to a recording that is gone; it must not touch the next one.
        defer { if !Task.isCancelled { recording.handoffInProgress = false } }

        let oldTyper = recording.liveTyper
        let newApp = event.application
        let newPID = newApp.processIdentifier
        let newElement = event.focusedElement

        recording.activeTarget = DictationTarget(
            pid: newPID,
            appName: appName,
            bundleIdentifier: newApp.bundleIdentifier,
            fieldLabel: event.fieldLabel,
            element: newElement,
            isTerminal: event.isTerminal
        )
        recording.isTargetInBackground = false
        recording.liveBufferNotice = false
        pasteDestination = TextInjector.Destination(
            application: newApp,
            restoreFromDictate: false,
            returnToTarget: true,
            preferredElement: newElement
        )
        onPillVisibilityNeedsUpdate?()

        if recording.promptRecording {
            return
        }

        if let oldTyper {
            await oldTyper.flush()
            guard !Task.isCancelled else { return }
            // Only what the old field actually received stays behind; committed words it hadn't
            // typed yet (queued, or held while it was in the background) go to the new field.
            let segment = recording.liveSegment(of: committedTranscript)
            if let prefix = LiveTypingText.handoffPrefix(
                fullText: committedTranscript, segment: segment, typedSource: oldTyper.typedSource
            ) {
                recording.handoffCommittedPrefix = prefix
            } else if !oldTyper.typedSource.isEmpty, !committedTranscript.isEmpty {
                recording.handoffCommittedPrefix = committedTranscript
            }
        }

        let newTyper = LiveTyper(pid: newPID, autoFocus: false, preferredElement: newElement)
        observeLiveTyper(newTyper)
        recording.liveTyper = newTyper

        guard !Task.isCancelled, dictationState == .listening, recording.liveTyper === newTyper else { return }
        if let newElement {
            InputFieldResolver.rememberFocusedElement(newElement, in: newPID)
        }
        if autoPaste, typeWhileSpeaking {
            let segment = recording.liveSegment(of: committedTranscript)
            if !segment.isEmpty {
                newTyper.syncLive(segment, allowShrink: false)
            }
        }
        refreshLiveTypingHealth()
    }

    /// Prompt mode removed the live text and dropped the typer; turning it back off types the
    /// transcript into the same field again instead of silently switching to paste on stop.
    func resumeLiveTypingAfterPrompt() {
        guard recording.liveTyper == nil, autoPaste, typeWhileSpeaking, selection == nil, dictionaryVoiceTarget == nil,
              pasteDestination != nil else { return }
        let revert = recording.promptRevertTask
        recording.promptRevertTask = nil
        Task { @MainActor [weak self] in
            await revert?.value
            guard let self, self.recording.liveTyper == nil, self.dictationState == .listening, !self.recording.promptRecording,
                  let destination = self.pasteDestination else { return }
            let pid = destination.application.processIdentifier
            let element = self.recording.activeTarget?.pid == pid ? self.recording.activeTarget?.element : destination.preferredElement
            let typer = LiveTyper(pid: pid, autoFocus: element == nil && self.autoFocusField, preferredElement: element)
            self.observeLiveTyper(typer)
            self.recording.liveTyper = typer
            let segment = self.recording.liveSegment(of: self.committedTranscript)
            if !segment.isEmpty {
                typer.syncLive(segment, allowShrink: false)
            }
            self.refreshLiveTypingHealth()
        }
    }

    func typeLive(_ text: String, allowShrink: Bool) {
        guard dictationState == .listening, !recording.promptRecording, autoPaste, typeWhileSpeaking, !recording.handoffInProgress else { return }
        let segment = recording.liveSegment(of: text)
        guard !segment.isEmpty || allowShrink else { return }
        if let typer = recording.liveTyper { observeLiveTyper(typer) }
        recording.liveTyper?.syncLive(segment, allowShrink: allowShrink)
        refreshLiveTypingHealth()
        if let target = recording.activeTarget, target.element == nil, let attachedElement = recording.liveTyper?.targetElement {
            recording.activeTarget = DictationTarget(
                pid: target.pid,
                appName: target.appName,
                bundleIdentifier: target.bundleIdentifier,
                fieldLabel: InputFieldResolver.fieldLabel(for: attachedElement),
                element: attachedElement,
                isTerminal: target.isTerminal
            )
            onPillVisibilityNeedsUpdate?()
        }
    }
}
