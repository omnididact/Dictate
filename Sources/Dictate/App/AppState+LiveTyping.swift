import AppKit

extension AppState {
    var isBufferingLiveOutput: Bool {
        dictationState == .listening
            && !promptRecording
            && dictionaryVoiceTarget == nil
            && selection == nil
            && autoPaste
            && (isTargetInBackground || liveBufferNotice)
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
        guard dictationState == .listening, dictionaryVoiceTarget == nil, selection == nil, !handoffInProgress else { return }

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
            activeTarget = DictationTarget(
                pid: event.application.processIdentifier,
                appName: observed.appName,
                bundleIdentifier: observed.bundleIdentifier,
                fieldLabel: event.fieldLabel,
                element: event.focusedElement,
                isTerminal: event.isTerminal
            )
            isTargetInBackground = false
            liveBufferNotice = false
            pasteDestination = TextInjector.Destination(
                application: event.application,
                restoreFromDictate: false,
                returnToTarget: true,
                preferredElement: event.focusedElement
            )
            if !promptRecording {
                liveTyper = LiveTyper(
                    pid: event.application.processIdentifier,
                    autoFocus: false,
                    preferredElement: event.focusedElement
                )
                if autoPaste, typeWhileSpeaking {
                    let segment = liveSegment(of: committedTranscript)
                    if !segment.isEmpty {
                        liveTyper?.syncLive(segment, allowShrink: false)
                    }
                }
            }
            if let element = event.focusedElement {
                InputFieldResolver.rememberFocusedElement(element, in: event.application.processIdentifier)
            }
            onPillVisibilityNeedsUpdate?()

        case .handoffToFocusedField:
            handoffTask?.cancel()
            handoffTask = Task { @MainActor [weak self] in
                await self?.performLiveHandoff(to: event, appName: observed.appName)
            }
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
            if !oldTyper.typed.isEmpty, !committedTranscript.isEmpty {
                handoffCommittedPrefix = committedTranscript
            }
        }

        let newTyper = LiveTyper(pid: newPID, autoFocus: false, preferredElement: newElement)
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
    }

    func typeLive(_ text: String, allowShrink: Bool) {
        guard dictationState == .listening, !promptRecording, autoPaste, typeWhileSpeaking, !handoffInProgress else { return }
        let segment = liveSegment(of: text)
        guard !segment.isEmpty || allowShrink else { return }
        liveTyper?.syncLive(segment, allowShrink: allowShrink)
        let nowBuffering = liveTyper?.abandoned == true
        if liveBufferNotice != nowBuffering {
            liveBufferNotice = nowBuffering
        }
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
