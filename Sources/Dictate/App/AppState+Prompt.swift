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
        get { promptProvider.validEffort(promptEfforts[promptProvider.rawValue]) }
        set { promptEfforts[promptProvider.rawValue] = newValue }
    }
    var promptEffortChoices: [String] { promptProvider.efforts }

    var promptActive: Bool {
        switch dictationState {
        case .enhancing, .promptReview: true
        default: false
        }
    }

    /// The review whose text is on screen, so it can be acted on.
    var shownReview: PromptReview? {
        dictationState == .promptReview ? review : nil
    }

    /// The open review is on a selection, so a recording now is a spoken edit of it.
    var isEditingSelection: Bool { review?.selection != nil }

    var canSwitchToPrompt: Bool {
        !isEditingSelection && dictionaryVoiceTarget == nil
    }

    func enablePromptModeWhileListening() {
        output.pause()
        syncLivePreviewState()
        prepareEnhancer()
        onPillVisibilityNeedsUpdate?()
        onMenuBarNeedsUpdate?()
    }

    func togglePromptRecording() {
        if dictationState == .listening {
            guard canSwitchToPrompt else { return }
            if promptRecording {
                output.resume()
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
            guard isEditingSelection || canSwitchToPrompt else { return }
            enablePromptModeWhileListening()
            stopAndTranscribe()
        case .enhancing, .transcribing:
            break
        case .promptReview:
            if review?.failure == nil { confirmPrompt() }
        default:
            if !openSelectionIfAvailable() { startRecording(prompt: true) }
        }
    }

    @discardableResult
    func openSelectionIfAvailable(required: Bool = false) -> Bool {
        guard let target = destinationProvider(previousApplication),
              !InputFieldResolver.isDirectKeyboardApp(bundleIdentifier: target.application.bundleIdentifier),
              let selected = selectionProvider(target.application) else {
            if required { setError("Select text first, or use the clipboard.") }
            return false
        }
        if dictationState == .listening { cancelRecording() }
        guard selected.text.count <= PromptEnhancer.maxCharacters else {
            setError(PromptError.tooLong.localizedDescription)
            return true
        }
        let destination = preparePrompt()
        show(PromptReview(origin: .selection(selected), destination: destination, entry: selected.entry))
        return true
    }

    /// A selection only takes over the prompt shortcut when it sits in a text field the user can edit,
    /// not in a terminal, a read-only view or a web page body.
    static func editableSelection(in application: NSRunningApplication) -> TextSelectionSnapshot? {
        guard let selected = TextSelectionSnapshot.capture(in: application),
              isEditableSelection(selected.element) else { return nil }
        return selected
    }

    private static func isEditableSelection(_ element: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else { return false }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        let textRoles: Set<String> = [kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String]
        if let role = role as? String, textRoles.contains(role) { return true }
        var names: CFArray?
        AXUIElementCopyAttributeNames(element, &names)
        return (names as? [String])?.contains("AXEditableAncestor") == true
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
            var draft = try PromptReview.clipboardDraft(text)
            draft.destination = preparePrompt()
            show(draft)
        } catch {
            setError(error.localizedDescription)
        }
    }

    func openPrompt(_ entry: TranscriptionEntry) {
        guard canOpenPrompt else { return }
        let review = PromptReview(origin: .prompt, destination: preparePrompt(), entry: entry)
        if entry.enhanced == nil {
            enhance(review)
        } else {
            show(review)
        }
    }

    func show(_ next: PromptReview) {
        review = next
        dictationState = .promptReview
        if next.isDraft { prepareEnhancer() }
    }

    /// Clears the way for a new review and returns where its accepted text should go.
    private func preparePrompt() -> TextInjector.Destination? {
        feedbackTask?.cancel()
        lastDelivery = nil
        onClosePopover?()
        return destinationProvider(previousApplication)
    }

    func confirmPrompt() {
        guard let review = shownReview else { return }
        if review.isDraft {
            enhance(review)
        } else {
            acceptPrompt(copyOnly: false)
        }
    }

    func retryPrompt() {
        guard let review = shownReview else { return }
        enhance(review)
    }

    private var enhancer: PromptEnhancer {
        let spoken = review?.selection != nil && (review?.spokenEdit != nil || promptRecording)
        let context: EnhancementContext = spoken
            ? .voiceEdit : .resolve(bundle: (output.destination ?? review?.destination)?.application.bundleIdentifier,
                                    enabled: contextualEnhance)
        return PromptEnhancer(provider: promptProvider, style: promptStyle, context: context,
                              model: promptModels[promptProvider.rawValue], effort: promptEfforts[promptProvider.rawValue])
    }

    func prepareEnhancer() {
        guard promptEnhancerOverride == nil else { return }
        let service = enhancer
        Task { await service.prepare() }
    }

    /// Stops the pre-launched CLI once no rewrite can follow.
    func discardWarmEnhancer() {
        guard promptEnhancerOverride == nil else { return }
        Task { await PromptWorker.shared.discard() }
    }

    /// Replaces the open review with `next` and rewrites its entry.
    func enhance(_ next: PromptReview) {
        enhancement?.cancel()
        var pending = next
        pending.isEnhancing = true
        pending.showOriginal = false
        pending.failure = nil
        review = pending
        let entry = pending.entry
        let service = enhancer
        let instruction = pending.spokenEdit
        let override = promptEnhancerOverride
        let models = promptModels, efforts = promptEfforts
        let canFallback = fallbackPromptProvider && (override != nil || availablePromptProviders.contains(service.provider.alternate))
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
                    guard !Task.isCancelled, canFallback, (error as? PromptError)?.allowsFallback == true,
                          let self else { throw error }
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
                var done = pending
                done.entry = updated
                done.isEnhancing = false
                review = done
                dictationState = .promptReview
            } catch {
                guard !Task.isCancelled, let self else { return }
                let message = (error as? PromptError)?.localizedDescription ?? "Could not start the prompt editor."
                var failed = pending
                failed.failure = message
                failed.isEnhancing = false
                review = failed
                dictationState = .promptReview
            }
        }
    }

    func dismissPrompt() {
        guard promptActive else { return }
        finishReview(.dismissed)
    }

    func acceptPrompt(copyOnly: Bool) {
        guard let outcome = shownReview?.accept(copyOnly: copyOnly || !autoPaste) else { return }
        finishReview(outcome)
    }

    /// The one way a review ends with an outcome.
    private func finishReview(_ outcome: PromptReview.Outcome) {
        review = nil
        discardWarmEnhancer()
        switch outcome {
        case .dismissed:
            enhancement?.cancel()
            enhancement = nil
            dictationState = .idle
        case .copy(let entry):
            copyEntry(entry)
            lastDelivery = .copied
            showFeedback(.completed(entry, pasted: false), for: 0.48)
        case .replace(let entry, let selection, let destination):
            paste(entry, to: destination, replacing: selection)
        case .insert(let entry, let destination):
            paste(entry, to: destination, replacing: nil)
        }
    }

    private func paste(_ entry: TranscriptionEntry, to destination: TextInjector.Destination?,
                       replacing selection: TextSelectionSnapshot?) {
        setUndoable(nil)
        dictationState = .transcribing
        let output = makeOutput(destination: destination)
        Task { await deliver(entry, through: output, selection: selection) }
    }
}
