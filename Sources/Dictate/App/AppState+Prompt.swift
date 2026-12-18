import AppKit

extension AppState {
    var isSelectedProviderAvailable: Bool { availablePromptProviders.contains(promptProvider) }
    var promptModel: String {
        get { promptModels[promptProvider.rawValue] ?? promptProvider.defaultModel }
        set { promptModels[promptProvider.rawValue] = newValue }
    }
    var promptModelChoices: [String] {
        let models = promptProvider.models
        return models.contains(promptModel) ? models : models + [promptModel]
    }
    var promptEffort: String {
        get { promptEfforts[promptProvider.rawValue] ?? PromptProvider.defaultEffort }
        set { promptEfforts[promptProvider.rawValue] = newValue }
    }

    var promptActive: Bool {
        switch dictationState {
        case .enhancing, .promptReview: true
        default: false
        }
    }

    var canSwitchToPrompt: Bool {
        selection == nil && dictionaryVoiceTarget == nil
    }

    func enablePromptModeWhileListening() {
        promptRecording = true
        syncLivePreviewState()
        if let typer = liveTyper {
            liveTyper = nil
            if !typer.typed.isEmpty {
                Task { _ = await typer.revertAsync(allowAppSwitch: false) }
            }
        }
        prepareEnhancer()
        onPillVisibilityNeedsUpdate?()
        onMenuBarNeedsUpdate?()
    }

    func togglePromptRecording() {
        if dictationState == .listening {
            guard canSwitchToPrompt else { return }
            if promptRecording {
                promptRecording = false
                syncLivePreviewState()
                onPillVisibilityNeedsUpdate?()
                onMenuBarNeedsUpdate?()
            } else {
                enablePromptModeWhileListening()
            }
        } else if canOpenPrompt && !openSelectionIfAvailable() {
            startRecording(prompt: true)
        }
    }

    func promptShortcut() {
        switch dictationState {
        case .listening:
            guard selection != nil || canSwitchToPrompt else { return }
            enablePromptModeWhileListening()
            stopAndTranscribe()
        case .enhancing, .transcribing:
            break
        case .promptReview(let review):
            if review.failure == nil { confirmPrompt() }
        default:
            if !openSelectionIfAvailable() { startRecording(prompt: true) }
        }
    }

    @discardableResult
    func openSelectionIfAvailable(required: Bool = false) -> Bool {
        guard let target = destinationProvider(previousApplication),
              let selected = TextSelectionSnapshot.capture(in: target.application) else {
            if required { setError("Select text first, or use the clipboard.") }
            return false
        }
        if dictationState == .listening { cancelRecording() }
        guard selected.text.count <= PromptEnhancer.maxCharacters else {
            setError(PromptError.tooLong.localizedDescription)
            return true
        }
        preparePrompt()
        selection = selected
        showDraft(selected.entry)
        return true
    }

    func showDraft(_ entry: TranscriptionEntry) {
        let review = PromptReview(entry: entry, failure: nil)
        keyboard.setPromptActive(true, review: review)
        showOriginalPrompt = false
        dictationState = .promptReview(review)
        prepareEnhancer()
    }

    var canOpenPrompt: Bool {
        dictationState != .listening && dictationState != .transcribing && !promptActive
    }

    func previewClipboard() {
        previewClipboard(text: NSPasteboard.general.string(forType: .string))
    }

    func previewClipboard(text: String?) {
        guard canOpenPrompt else { return }
        do {
            let draft = try PromptReview.clipboardDraft(text)
            presentPrompt(draft)
        } catch {
            setError(error.localizedDescription)
        }
    }

    func openPrompt(_ entry: TranscriptionEntry) {
        guard canOpenPrompt else { return }
        if entry.enhanced == nil {
            preparePrompt()
            enhancePrompt(entry)
        } else {
            presentPrompt(PromptReview(entry: entry, failure: nil))
        }
    }

    private func presentPrompt(_ review: PromptReview) {
        preparePrompt()
        keyboard.setPromptActive(true, review: review)
        showOriginalPrompt = false
        dictationState = .promptReview(review)
        if review.isDraft { prepareEnhancer() }
    }

    private func preparePrompt() {
        selection = nil
        spokenEdit = nil
        feedbackTask?.cancel()
        pasteDestination = destinationProvider(previousApplication)
        liveTyper = nil
        lastDelivery = nil
        onClosePopover?()
    }

    func confirmPrompt() {
        guard case .promptReview(let review) = dictationState else { return }
        if review.isDraft {
            enhancePrompt(review.entry)
        } else {
            acceptPrompt(copyOnly: !autoPaste)
        }
    }

    func retryPrompt() {
        guard case .promptReview(let review) = dictationState else { return }
        enhancePrompt(review.entry)
    }

    private var enhancer: PromptEnhancer {
        let context: EnhancementContext = spokenEdit != nil || (selection != nil && promptRecording)
            ? .voiceEdit : .resolve(bundle: pasteDestination?.application.bundleIdentifier, enabled: contextualEnhance)
        return PromptEnhancer(provider: promptProvider, style: promptStyle, context: context,
                              model: promptModels[promptProvider.rawValue], effort: promptEfforts[promptProvider.rawValue])
    }

    func prepareEnhancer() {
        guard promptEnhancerOverride == nil else { return }
        let service = enhancer
        Task { await service.prepare() }
    }

    func enhancePrompt(_ entry: TranscriptionEntry) {
        enhancement?.cancel()
        let service = enhancer
        let instruction = spokenEdit
        let override = promptEnhancerOverride
        let models = promptModels, efforts = promptEfforts
        let canFallback = fallbackPromptProvider && (override != nil || availablePromptProviders.contains(service.provider.alternate))
        keyboard.setPromptActive(true, review: nil)
        showOriginalPrompt = false
        dictationState = .enhancing(service.provider.name)
        enhancement = Task { [weak self] in
            func run(_ provider: PromptProvider) async throws -> String {
                if let override {
                    return try await override(provider, service.style, service.context, entry.text, instruction)
                }
                let svc = PromptEnhancer(provider: provider, style: service.style, context: service.context,
                                         model: models[provider.rawValue], effort: efforts[provider.rawValue])
                return try await svc.enhance(entry.text, instruction: instruction)
            }

            do {
                let (usedProvider, text): (PromptProvider, String)
                do {
                    text = try await run(service.provider)
                    usedProvider = service.provider
                } catch {
                    guard !Task.isCancelled, canFallback, let self else { throw error }
                    let alt = service.provider.alternate
                    self.dictationState = .enhancing("\(alt.name) (fallback)")
                    text = try await run(alt)
                    usedProvider = alt
                }
                guard !Task.isCancelled, let self else { return }
                var updated = entry
                updated.enhanced = PromptRevision(text: text, provider: usedProvider, style: service.style)
                if let index = history.firstIndex(where: { $0.id == entry.id }) {
                    history[index] = updated
                    saveHistory()
                }
                let review = PromptReview(entry: updated, failure: nil)
                keyboard.setPromptActive(true, review: review)
                dictationState = .promptReview(review)
                prepareEnhancer()
            } catch {
                guard !Task.isCancelled, let self else { return }
                let message = (error as? PromptError)?.localizedDescription ?? "Could not start the prompt editor."
                let review = PromptReview(entry: entry, failure: message)
                keyboard.setPromptActive(true, review: review)
                dictationState = .promptReview(review)
            }
        }
    }

    func dismissPrompt() {
        guard promptActive else { return }
        enhancement?.cancel()
        enhancement = nil
        selection = nil
        spokenEdit = nil
        keyboard.setPromptActive(false)
        pasteDestination = nil
        liveTyper = nil
        dictationState = .idle
    }

    func acceptPrompt(copyOnly: Bool) {
        guard case .promptReview(let review) = dictationState, !review.isDraft else { return }
        liveTyper = nil
        let source = review.entry
        let output = TranscriptionEntry(text: review.text(original: showOriginalPrompt),
                                        audioDuration: source.audioDuration, inferenceDuration: source.inferenceDuration)
        let destination = pasteDestination
        let selected = selection
        selection = nil
        spokenEdit = nil
        pasteDestination = nil
        keyboard.setPromptActive(false)
        if copyOnly || !autoPaste {
            copyEntry(output)
            lastDelivery = .copied
            showFeedback(.completed(output, pasted: false), for: 0.48)
        } else {
            setUndoable(nil)
            dictationState = .transcribing
            Task { await deliver(output, destination: destination, selection: selected) }
        }
    }
}
