import AppKit

/// The last health the current live typer reported, tied to that typer.
struct LiveTyperHealth: Equatable {
    let typer: ObjectIdentifier
    let status: LiveTypingStatus
}

extension AppState {
    var isStreamingStalled: Bool {
        dictationState == .listening && !promptRecording && session.streamingStalled
    }

    var isBufferingLiveOutput: Bool {
        dictationState == .listening
            && !promptRecording
            && dictionaryVoiceTarget == nil
            && selection == nil
            && autoPaste
            && (isTargetInBackground || liveBufferNotice)
    }

    /// What live typing is doing, for the pill. Derived from recording state, so it reads
    /// `.inactive` as soon as recording stops or is cancelled.
    var liveTypingStatus: LiveTypingStatus {
        guard dictationState == .listening, !promptRecording, autoPaste, typeWhileSpeaking, livePreviewEnabled,
              dictionaryVoiceTarget == nil, selection == nil else { return .inactive }
        guard let typer = liveTyper, let target = activeTarget, target.pid == typer.pid else { return .noTarget }
        if isTargetInBackground { return .stalled }
        if let health = liveTyperHealth, health.typer == ObjectIdentifier(typer) { return health.status }
        return target.hasField ? .typing : .noTarget
    }

    func refreshLiveTypingHealth() {
        guard let typer = liveTyper else {
            if liveTyperHealth != nil { liveTyperHealth = nil }
            return
        }
        let status: LiveTypingStatus
        if typer.refusedSecureField {
            status = .noTarget
        } else if typer.isStalled {
            status = .stalled
        } else if !typer.typed.isEmpty || activeTarget?.hasField == true {
            status = .typing
        } else {
            status = .noTarget
        }
        let health = LiveTyperHealth(typer: ObjectIdentifier(typer), status: status)
        if liveTyperHealth != health { liveTyperHealth = health }
        let buffering = typer.isStalled
        if liveBufferNotice != buffering {
            liveBufferNotice = buffering
            onPillVisibilityNeedsUpdate?()
        }
    }

    private func observeLiveTyper(_ typer: LiveTyper) {
        guard typer.onStateChange == nil else { return }
        typer.onStateChange = { [weak self] in self?.refreshLiveTypingHealth() }
    }

    var canToggleTargetLock: Bool {
        dictationState == .listening && activeTarget != nil
    }

    func toggleTargetLock() {
        guard dictationState == .listening, activeTarget != nil else { return }
        isTargetLocked.toggle()
        onPillVisibilityNeedsUpdate?()
    }

    func handleFocusChange(_ event: FocusChangeEvent) {
        guard dictationState == .listening, dictionaryVoiceTarget == nil, selection == nil else { return }
        guard !handoffInProgress else {
            // The tracker won't report this focus again, so handle it once the handoff finishes.
            pendingFocusEvent = event
            return
        }

        let currentPID = activeTarget?.pid
        let currentHasField = activeTarget?.hasField ?? false
        let sameField = InputFieldResolver.isSameLogicalField(event.focusedElement, activeTarget?.element)
        let observed = event.observed(sameAsCurrentField: sameField)

        switch TargetRoutingPolicy.evaluate(
            currentTargetPID: currentPID,
            currentTargetHasField: currentHasField,
            isLocked: isTargetLocked,
            observed: observed
        ) {
        case .keepCurrent(let frontmostMatchesTarget):
            let wasInBackground = isTargetInBackground
            let nowInBackground = (activeTarget != nil && !frontmostMatchesTarget)
            if isTargetInBackground != nowInBackground {
                isTargetInBackground = nowInBackground
                onPillVisibilityNeedsUpdate?()
            }
            if wasInBackground && !nowInBackground,
               !promptRecording, autoPaste, typeWhileSpeaking {
                let segment = liveSegment(of: committedTranscript)
                if !segment.isEmpty {
                    liveTyper?.syncLive(segment, allowShrink: false)
                }
            }

        case .attachToFocusedField:
            let pid = event.application.processIdentifier
            if !promptRecording, let typer = liveTyper, typer.pid == pid, !typer.typed.isEmpty {
                // The typer has been typing at the keyboard focus in this app, which is this field:
                // name it as the target rather than starting over in a new typer.
                activeTarget = DictationTarget(
                    pid: pid,
                    appName: observed.appName,
                    bundleIdentifier: observed.bundleIdentifier,
                    fieldLabel: event.fieldLabel,
                    element: event.focusedElement,
                    isTerminal: event.isTerminal
                )
                isTargetInBackground = false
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
        handoffTask?.cancel()
        handoffTask = Task { @MainActor [weak self] in
            await self?.performLiveHandoff(to: event, appName: appName)
            guard !Task.isCancelled, let self, let pending = self.pendingFocusEvent else { return }
            self.pendingFocusEvent = nil
            self.handleFocusChange(pending)
        }
    }

    func liveSegment(of fullText: String) -> String {
        guard !handoffCommittedPrefix.isEmpty else { return fullText }
        if fullText.hasPrefix(handoffCommittedPrefix) {
            return String(fullText.dropFirst(handoffCommittedPrefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let tail = TextInjector.safeAppendOnlySuffix(old: handoffCommittedPrefix, new: fullText) {
            return tail.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let prefixWords = handoffCommittedPrefix.split(whereSeparator: \.isWhitespace).count
        return fullText.split(whereSeparator: \.isWhitespace).dropFirst(prefixWords).joined(separator: " ")
    }

    private func performLiveHandoff(to event: FocusChangeEvent, appName: String) async {
        handoffInProgress = true
        pendingFocusEvent = nil
        defer { handoffInProgress = false }

        let oldTyper = liveTyper
        let newApp = event.application
        let newPID = newApp.processIdentifier
        let newElement = event.focusedElement

        activeTarget = DictationTarget(
            pid: newPID,
            appName: appName,
            bundleIdentifier: newApp.bundleIdentifier,
            fieldLabel: event.fieldLabel,
            element: newElement,
            isTerminal: event.isTerminal
        )
        isTargetInBackground = false
        liveBufferNotice = false
        pasteDestination = TextInjector.Destination(
            application: newApp,
            restoreFromDictate: false,
            returnToTarget: true,
            preferredElement: newElement
        )
        onPillVisibilityNeedsUpdate?()

        if promptRecording {
            return
        }

        if let oldTyper {
            await oldTyper.flush()
            // Only what the old field actually received stays behind; committed words it hadn't
            // typed yet (queued, or held while it was in the background) go to the new field.
            let segment = liveSegment(of: committedTranscript)
            if let prefix = LiveTypingText.handoffPrefix(
                fullText: committedTranscript, segment: segment, typedSource: oldTyper.typedSource
            ) {
                handoffCommittedPrefix = prefix
            } else if !oldTyper.typedSource.isEmpty, !committedTranscript.isEmpty {
                handoffCommittedPrefix = committedTranscript
            }
        }

        let newTyper = LiveTyper(pid: newPID, autoFocus: false, preferredElement: newElement)
        observeLiveTyper(newTyper)
        liveTyper = newTyper

        guard !Task.isCancelled, dictationState == .listening, liveTyper === newTyper else { return }
        if let newElement {
            InputFieldResolver.rememberFocusedElement(newElement, in: newPID)
        }
        if autoPaste, typeWhileSpeaking {
            let segment = liveSegment(of: committedTranscript)
            if !segment.isEmpty {
                newTyper.syncLive(segment, allowShrink: false)
            }
        }
        refreshLiveTypingHealth()
    }

    /// Prompt mode removed the live text and dropped the typer; turning it back off types the
    /// transcript into the same field again instead of silently switching to paste on stop.
    func resumeLiveTypingAfterPrompt() {
        guard liveTyper == nil, autoPaste, typeWhileSpeaking, selection == nil, dictionaryVoiceTarget == nil,
              pasteDestination != nil else { return }
        let revert = promptRevertTask
        promptRevertTask = nil
        Task { @MainActor [weak self] in
            await revert?.value
            guard let self, self.liveTyper == nil, self.dictationState == .listening, !self.promptRecording,
                  let destination = self.pasteDestination else { return }
            let pid = destination.application.processIdentifier
            let element = self.activeTarget?.pid == pid ? self.activeTarget?.element : destination.preferredElement
            let typer = LiveTyper(pid: pid, autoFocus: element == nil && self.autoFocusField, preferredElement: element)
            self.observeLiveTyper(typer)
            self.liveTyper = typer
            let segment = self.liveSegment(of: self.committedTranscript)
            if !segment.isEmpty {
                typer.syncLive(segment, allowShrink: false)
            }
            self.refreshLiveTypingHealth()
        }
    }

    func typeLive(_ text: String, allowShrink: Bool) {
        guard dictationState == .listening, !promptRecording, autoPaste, typeWhileSpeaking, !handoffInProgress else { return }
        let segment = liveSegment(of: text)
        guard !segment.isEmpty || allowShrink else { return }
        if let typer = liveTyper { observeLiveTyper(typer) }
        liveTyper?.syncLive(segment, allowShrink: allowShrink)
        refreshLiveTypingHealth()
        if let target = activeTarget, target.element == nil, let attachedElement = liveTyper?.targetElement {
            activeTarget = DictationTarget(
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
