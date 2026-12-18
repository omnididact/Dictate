import AppKit

extension AppState {
    func toggleMicrophoneMute() {
        guard dictationState == .listening else { return }
        session.setMuted(!session.isMuted)
        onMenuBarNeedsUpdate?()
    }

    private func makeTranscriptFormatting(targetBundle: String?) -> TranscriptFormatting {
        let prefix = spokenFormattingPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let appContext = EnhancementContext.resolve(bundle: targetBundle, enabled: contextualEnhance)
        return TranscriptFormatting(
            dictionary: dictionary,
            spokenPrefix: spokenFormattingEnabled ? (prefix.isEmpty ? "literal" : prefix) : nil,
            corrections: voiceCorrections && selection == nil,
            stripShortTrailingPeriod: appContext == .code && selection == nil,
            clipboard: NSPasteboard.general.string(forType: .string)
        )
    }

    func rememberApplicationBeforePopover() {
        previousApplication = TextInjector.frontmostExternalApplication
    }

    func loadAndWarmModel() {
        guard isModelMissing else { return session.warmUp() }
        guard modelDownloadProgress == nil else { return }
        modelDownloadError = nil
        modelDownloadProgress = 0
        let directory = URL(fileURLWithPath: modelPath)
        Task {
            do {
                try await ModelDownload.run(into: directory) { [weak self] progress in
                    guard let self, (progress * 1000).rounded() != ((modelDownloadProgress ?? 0) * 1000).rounded() else { return }
                    modelDownloadProgress = progress
                }
                modelDownloadProgress = nil
                session.warmUp()
            } catch {
                modelDownloadProgress = nil
                modelDownloadError = "Model download failed. \(error.localizedDescription)"
            }
        }
    }

    func toggleRecording() {
        if dictationState == .listening {
            stopAndTranscribe()
        } else {
            startRecording()
        }
    }

    func toggleDictionaryVoice(for id: UUID) {
        if dictationState == .listening {
            if dictionaryVoiceTarget == id { stopAndTranscribe() }
        } else {
            startRecording(destination: .dictionaryAlias(id))
        }
    }

    @discardableResult
    func startRecording(destination: DictationSession.Destination = .transcript, prompt: Bool = false) -> Bool {
        guard dictationState != .listening, dictationState != .transcribing else { return false }
        cancelVoiceCalibration()
        let editing = dictationState.isReview && selection != nil && destination == .transcript && !prompt
        if promptActive && !editing { dismissPrompt() }
        finishLearning()
        feedbackTask?.cancel()
        guard !isModelMissing else {
            loadAndWarmModel()
            return false
        }
        guard isMicrophoneAuthorized() else {
            if editing { dismissPrompt() }
            dictationState = .microphonePermission
            requestMicrophonePermission()
            return false
        }

        let plannedDestination = (!editing && destination == .transcript)
            ? destinationProvider(previousApplication)
            : pasteDestination
        let formatting = makeTranscriptFormatting(targetBundle: plannedDestination?.application.bundleIdentifier)

        let deviceID = selectedInputUID.flatMap { uid in
            AudioRecorder.availableInputDevices().first { $0.uid == uid }?.id
        }
        do {
            guard try session.start(deviceID: deviceID, destination: destination, formatting: formatting) else {
                return false
            }
            handoffCommittedPrefix = ""
            liveBufferNotice = false
            if pauseMediaWhileDictating { mediaController.pauseIfPlaying() }
            keyboard.recordingStarted(
                spaceMuteEnabled: spaceMuteEnabled,
                accessibilityGranted: TextInjector.isAccessibilityGranted,
                returnSubmits: returnSubmits && activationMode == .toggle
            )
            if editing {
                spokenEdit = nil
                liveTyper = nil
                activeTarget = nil
                isTargetLocked = false
                isTargetInBackground = false
            } else if destination == .transcript {
                lastDelivery = nil
                pasteDestination = plannedDestination
                liveTyper = pasteDestination.map { LiveTyper(pid: $0.application.processIdentifier, autoFocus: autoFocusField) }
                var resolvedElement: AXUIElement?
                if let destination = pasteDestination, destination.restoreFromDictate {
                    onClosePopover?()
                    if !prompt, autoPaste, typeWhileSpeaking, NSRunningApplication.current.isActive {
                        NSApp.yieldActivation(to: destination.application)
                        destination.application.activate(from: .current)
                    }
                } else if !prompt, autoPaste, autoFocusField {
                    if case .focused(let element) = liveTyper?.prepareFocus() {
                        resolvedElement = element
                    }
                }
                activeTarget = pasteDestination.map {
                    DictationTarget.from(application: $0.application, element: resolvedElement)
                }
                isTargetLocked = lockTargetByDefault && activeTarget != nil
                isTargetInBackground = false
                if enableFocusTracking {
                    focusTracker.start(initialPID: activeTarget?.pid, initialElement: activeTarget?.element) { [weak self] event in
                        self?.handleFocusChange(event)
                    }
                }
            } else {
                activeTarget = nil
                isTargetLocked = false
                isTargetInBackground = false
            }
            promptRecording = prompt || editing
            syncLivePreviewState()
            if promptRecording {
                liveTyper = nil
                prepareEnhancer()
            }
            dictationState = .listening
            playCue(start: true)
            return true
        } catch {
            if editing { dismissPrompt() }
            setError(error.localizedDescription)
            return false
        }
    }

    func cancelRecording() {
        guard dictationState == .listening else { return }
        promptRecording = false
        syncLivePreviewState()
        focusTracker.stop()
        handoffTask?.cancel()
        handoffTask = nil
        handoffInProgress = false
        handoffCommittedPrefix = ""
        session.cancel()
        let typer = liveTyper
        liveTyper = nil
        if let typer, !typer.typed.isEmpty, !typer.revertInBackgroundIfNative() {
            Task { _ = await typer.revertAsync(allowAppSwitch: false) }
        }
        activeTarget = nil
        isTargetLocked = false
        isTargetInBackground = false
        liveBufferNotice = false
        selection = nil
        spokenEdit = nil
        pasteDestination = nil
        dictationState = .idle
    }

    func stopAndTranscribe(submit: Bool = false) {
        guard dictationState == .listening else { return }
        focusTracker.stop()
        let pendingHandoff = handoffTask
        handoffTask = nil
        let targetSnapshot = activeTarget
        let lockedSnapshot = isTargetLocked
        let destination = pasteDestination.map { base in
            TextInjector.Destination(
                application: base.application,
                restoreFromDictate: base.restoreFromDictate,
                returnToTarget: lockedSnapshot || (targetSnapshot?.hasField == true),
                preferredElement: targetSnapshot?.element ?? base.preferredElement
            )
        }
        let enhance = promptRecording
        pasteDestination = nil
        activeTarget = nil
        isTargetLocked = false
        isTargetInBackground = false
        liveBufferNotice = false
        dictationState = .transcribing
        Task {
            await pendingHandoff?.value
            do {
                let result = try await session.finish()
                promptRecording = false
                syncLivePreviewState()
                switch result {
                case .dictionaryAlias(let id, let alias):
                    if let index = dictionary.firstIndex(where: { $0.id == id }) {
                        dictionary[index].heardAs = alias
                    }
                    dictationState = .idle
                case .transcript(let entry):
                    if enhance, let selection {
                        liveTyper = nil
                        spokenEdit = entry.text
                        pasteDestination = destination
                        enhancePrompt(selection.entry)
                    } else if enhance {
                        liveTyper = nil
                        appendHistory(entry)
                        pasteDestination = destination
                        enhancePrompt(entry)
                    } else {
                        appendHistory(entry)
                        await deliver(entry, destination: destination, submit: submit)
                    }
                case nil:
                    let typer = liveTyper
                    liveTyper = nil
                    if let typer, !typer.typed.isEmpty {
                        _ = await typer.revertAsync(allowAppSwitch: false)
                    }
                    if let selection {
                        pasteDestination = destination
                        showDraft(selection.entry)
                    } else {
                        dictationState = .idle
                    }
                }
            } catch {
                selection = nil
                spokenEdit = nil
                promptRecording = false
                syncLivePreviewState()
                liveTyper = nil
                setError(error.localizedDescription)
            }
        }
    }

    func playCue(start: Bool) {
        if haptics {
            NSHapticFeedbackManager.defaultPerformer.perform(start ? .alignment : .levelChange, performanceTime: .now)
        }
        guard soundCues else { return }
        let soundName = NSSound.Name(start ? "Tink" : "Pop")
        if let sound = NSSound(named: soundName) {
            sound.volume = 0.22
            sound.play()
        }
    }
}
