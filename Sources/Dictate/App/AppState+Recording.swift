import AppKit

extension AppState {
    struct PendingStart: Equatable {
        let destination: DictationSession.Destination
        let prompt: Bool
    }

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
            clipboard: dictionaryUsesClipboard ? NSPasteboard.general.string(forType: .string) : nil
        )
    }

    /// Reading the pasteboard can be slow (another app may have to provide the data), so only do it
    /// when a dictionary entry actually expands `{clipboard}`.
    private var dictionaryUsesClipboard: Bool {
        dictionary.contains { $0.spelling.contains("{clipboard}") }
    }

    /// The selected mic from the cached device list; enumerating Core Audio devices on every start is slow.
    private func selectedInputDeviceID(refresh: Bool) -> AudioInputDevice.ID? {
        guard let uid = selectedInputUID else { return nil }
        if !refresh, let cached = availableInputs.first(where: { $0.uid == uid }) {
            return cached.id
        }
        availableInputs = AudioRecorder.availableInputDevices()
        return availableInputs.first { $0.uid == uid }?.id
    }

    func rememberApplicationBeforePopover() {
        previousApplication = TextInjector.frontmostExternalApplication
    }

    func loadAndWarmModel() {
        guard isModelMissing else { return session.warmUp() }
        downloadModel(into: URL(fileURLWithPath: modelPath)) { [weak self] in
            self?.session.warmUp()
        }
    }

    /// True when the model files are all present but the model failed to load, so they may be damaged.
    var canRedownloadModel: Bool {
        guard modelDownloadProgress == nil, case .error = session.modelStatus else { return false }
        return !isModelMissing
    }

    /// Moves the current model folder aside, downloads a fresh copy, and loads it.
    /// The old folder is deleted once the new one is in place.
    func redownloadModel() {
        guard modelDownloadProgress == nil, !modelPath.isEmpty,
              dictationState != .listening, dictationState != .transcribing else { return }
        let fm = FileManager.default
        let directory = URL(fileURLWithPath: modelPath)
        let aside = directory.appendingPathExtension("damaged")
        try? fm.removeItem(at: aside)
        if fm.fileExists(atPath: directory.path) {
            do {
                try fm.moveItem(at: directory, to: aside)
            } catch {
                modelDownloadError = "Couldn’t replace the model. \(error.localizedDescription)"
                return
            }
        }
        downloadModel(into: directory) { [weak self] in
            try? FileManager.default.removeItem(at: aside)
            self?.session.reloadModel()
        }
    }

    private func downloadModel(into directory: URL, onSuccess: @escaping @MainActor () -> Void) {
        guard modelDownloadProgress == nil else { return }
        modelDownloadError = nil
        modelDownloadProgress = 0
        Task {
            do {
                try await ModelDownload.run(into: directory) { [weak self] progress in
                    guard let self, (progress * 1000).rounded() != ((modelDownloadProgress ?? 0) * 1000).rounded() else { return }
                    modelDownloadProgress = progress
                }
                modelDownloadProgress = nil
                onSuccess()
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
        if dictationState == .transcribing {
            return toggleQueuedStart(PendingStart(destination: destination, prompt: prompt))
        }
        guard dictationState != .listening else { return false }
        cancelVoiceCalibration()
        let editing = dictationState.isReview && selection != nil && destination == .transcript && !prompt
        if promptActive && !editing { dismissPrompt() }
        finishLearning()
        feedbackTask?.cancel()
        guard session.modelStatus == .ready || !isModelMissing else {
            loadAndWarmModel()
            return false
        }
        guard isMicrophoneAuthorized() else {
            if editing { dismissPrompt() }
            dictationState = .microphonePermission
            requestMicrophonePermission()
            return false
        }

        // Open the mic first so the first syllable isn't lost; the target and formatting are
        // resolved right after, before any audio reaches the recognizer.
        let deviceID = selectedInputDeviceID(refresh: false)
        let placeholder = TranscriptFormatting(dictionary: [], spokenPrefix: nil)
        do {
            let started: Bool
            do {
                started = try session.start(deviceID: deviceID, destination: destination, formatting: placeholder)
            } catch let firstError where selectedInputUID != nil {
                // The cached device ID can go stale when a mic reconnects; look it up again once.
                let refreshed = selectedInputDeviceID(refresh: true)
                guard refreshed != deviceID else { throw firstError }
                started = try session.start(deviceID: refreshed, destination: destination, formatting: placeholder)
            }
            guard started else { return false }
            let plannedDestination = (!editing && destination == .transcript)
                ? destinationProvider(previousApplication)
                : pasteDestination
            session.updateFormatting(makeTranscriptFormatting(targetBundle: plannedDestination?.application.bundleIdentifier))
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

    /// A press while the last dictation is still transcribing queues the next one (or un-queues it).
    private func toggleQueuedStart(_ start: PendingStart) -> Bool {
        if pendingStart != nil {
            pendingStart = nil
            return false
        }
        pendingStart = start
        if haptics {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
        return true
    }

    private func startQueuedRecordingIfNeeded() {
        guard let queued = pendingStart else { return }
        pendingStart = nil
        guard dictationState != .listening, dictationState != .transcribing, !promptActive else { return }
        startRecording(destination: queued.destination, prompt: queued.prompt)
    }

    /// The Mac is going to sleep or the user switched accounts: stop listening and keep the text
    /// on the clipboard and in History instead of typing into an app nobody is looking at.
    func handleSystemSuspend() {
        pendingStart = nil
        if dictationState == .listening {
            stopAndTranscribe(copyOnly: true)
        }
    }

    func cancelRecording() {
        if dictationState == .transcribing {
            pendingStart = nil
            finishTask?.cancel()
            return
        }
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

    func stopAndTranscribe(submit: Bool = false, copyOnly: Bool = false) {
        if dictationState == .transcribing, pendingStart != nil {
            // A hold released before its queued recording could start: nothing was recorded.
            pendingStart = nil
            return
        }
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
        let previewText = dictionaryVoiceTarget != nil ? ""
            : session.previewCandidate.isEmpty ? session.liveTranscript : session.previewCandidate
        pasteDestination = nil
        activeTarget = nil
        isTargetLocked = false
        isTargetInBackground = false
        liveBufferNotice = false
        dictationState = .transcribing
        keyboard.transcriptionStarted()
        // Close the mic now, even if a live-typing handoff is still finishing.
        session.stopCapture()
        finishTask = Task {
            await pendingHandoff?.value
            let result: DictationSession.Outcome?
            do {
                result = try await session.finish()
            } catch is CancellationError {
                endFinishing()
                session.cancel()
                keepCancelledTranscription(previewText)
                return
            } catch DictationSession.Failure.modelLoadTimedOut {
                endFinishing()
                abandonRecordingState()
                setError(DictationSession.Failure.modelLoadTimedOut.localizedDescription)
                retryHeldRecording()
                startQueuedRecordingIfNeeded()
                return
            } catch {
                endFinishing()
                abandonRecordingState()
                saveHeardText(previewText)
                setError(Self.keptRecordingMessage(error))
                startQueuedRecordingIfNeeded()
                return
            }
            endFinishing()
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
                } else if copyOnly {
                    liveTyper = nil
                    appendHistory(entry)
                    copyHandler(entry.text)
                    lastDelivery = .copied
                    showFeedback(.completed(entry, pasted: false), for: 2.2)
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
            startQueuedRecordingIfNeeded()
        }
    }

    /// The transcription is no longer cancellable; Escape goes back to its normal meaning.
    private func endFinishing() {
        finishTask = nil
        keyboard.transcriptionEnded()
    }

    private func abandonRecordingState() {
        selection = nil
        spokenEdit = nil
        promptRecording = false
        syncLivePreviewState()
        liveTyper = nil
    }

    /// Escape during transcription: keep whatever the live preview had (already-typed text stays put)
    /// on the clipboard and in History rather than losing it.
    private func keepCancelledTranscription(_ previewText: String) {
        abandonRecordingState()
        guard let entry = saveHeardText(previewText) else {
            dictationState = .idle
            return
        }
        lastDelivery = .copied
        showFeedback(.completed(entry, pasted: false), for: 2.2)
    }

    @discardableResult
    private func saveHeardText(_ previewText: String) -> TranscriptionEntry? {
        let text = previewText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let entry = TranscriptionEntry(text: text, audioDuration: 0, inferenceDuration: 0)
        appendHistory(entry)
        copyHandler(text)
        return entry
    }

    private static func keptRecordingMessage(_ error: any Error) -> String {
        "\(error.localizedDescription) Your recording was kept. Retry it from the menu bar."
    }

    var canRetryRecording: Bool {
        session.hasHeldRecording && dictationState != .listening && dictationState != .transcribing && !promptActive
    }

    /// The session keeps the audio of a recording it couldn't transcribe; transcribe it once the model
    /// is ready and leave the text on the clipboard and in History.
    func retryHeldRecording() {
        Task {
            let outcome: DictationSession.Outcome?
            do {
                outcome = try await session.finishHeldRecording()
            } catch {
                guard dictationState != .listening, dictationState != .transcribing, !promptActive else { return }
                setError(Self.keptRecordingMessage(error))
                return
            }
            guard let outcome else { return }
            switch outcome {
            case .dictionaryAlias(let id, let alias):
                if let index = dictionary.firstIndex(where: { $0.id == id }) {
                    dictionary[index].heardAs = alias
                }
            case .transcript(let entry):
                appendHistory(entry)
                copyHandler(entry.text)
                guard dictationState != .listening, dictationState != .transcribing, !promptActive else { return }
                lastDelivery = .copied
                showFeedback(.completed(entry, pasted: false), for: 2.2)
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
