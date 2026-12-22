import AppKit

extension AppState {
    func shouldEvaporateCompletion(pasted: Bool) -> Bool {
        PillFeedback.evaporates(completionFeedback(pasted: pasted), autoPaste: autoPaste)
    }

    func completionFeedback(pasted: Bool) -> PillCompletion {
        PillFeedback.classify(
            pasted: pasted,
            delivery: lastDelivery,
            canUndo: pasted && canUndoLastDictation,
            practice: practiceDictationActive
        )
    }

    var canUndoLastDictation: Bool { undoableInsertion != nil && TextInjector.canAutoPaste }

    func undoLastDictation() {
        if dictationState == .listening { cancelRecording() }
        learning = nil
        guard let undoable = undoableInsertion else { return }
        setUndoable(nil)
        if undoable.revertInBackgroundIfNative() { return }
        Task { [weak self] in
            // Deletes are only sent when the dictated text is confirmed right before the caret.
            let reverted = await undoable.revertAsync(allowAppSwitch: false, requireVerification: true)
            guard !reverted, let self, self.dictationState != .listening, self.dictationState != .transcribing else { return }
            self.setError("Couldn’t undo: the text changed after it was typed.")
        }
    }

    /// The user typed something else after the dictation, so Undo could now delete the wrong text.
    /// Learning keeps watching until the undo window would have ended.
    func invalidateUndo() {
        guard undoableInsertion != nil else { return }
        undoableInsertion = nil
        keyboard.setUndoAvailable(false)
    }

    func setUndoable(_ typer: LiveTyper?) {
        undoableInsertion = typer
        undoExpiry?.cancel()
        keyboard.setUndoAvailable(typer != nil && TextInjector.canAutoPaste)
        guard typer != nil else { return }
        undoExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.finishLearning()
            self?.setUndoable(nil)
        }
    }

    func finishLearning() {
        defer { learning = nil }
        guard learnCorrections, let learning, let edit = learning.typer.correction(since: learning.anchor),
              let rule = learner.observe(original: learning.typer.typed, edited: edit),
              !dictionary.contains(where: { $0.heardAs.lowercased() == rule.heardAs.lowercased() }) else { return }
        dictionary.append(rule)
    }

    func deliver(_ entry: TranscriptionEntry, from recording: ActiveRecording = ActiveRecording(),
                 destination: TextInjector.Destination?,
                 selection: TextSelectionSnapshot? = nil, submit: Bool = false) async {
        let typer = recording.liveTyper
        let deliveryText = recording.liveSegment(of: entry.text)
        let shouldReturnToTarget = destination?.returnToTarget ?? false
        if autoPaste, let typer {
            await typer.ensureFocusBeforeFinalUpdate(activateApp: shouldReturnToTarget)
        }
        let delivery: TextInjector.Delivery
        let allowFinalShrink = session.lastFinishAppliedVoiceCorrection || session.lastFinishRefinedSingleWord
        if practiceDictationActive {
            // Setup's practice step shows the text itself; don't overwrite the user's clipboard.
            delivery = .copied
        } else if deliveryText.isEmpty, typer != nil, !allowFinalShrink {
            delivery = .pasted
        } else if autoPaste, let typer,
                  await typer.updateAsync(
                      to: deliveryText,
                      maxBackspaces: typer.finalBackspaceLimit(for: deliveryText, allowShrink: allowFinalShrink),
                      allowShrink: allowFinalShrink
                  ) {
            delivery = .pasted
            setUndoable(typer)
            if learnCorrections, let anchor = typer.editAnchor() { learning = (typer, anchor) }
        } else if autoPaste, let typer, typer.abandoned || !typer.typed.isEmpty {
            delivery = await deliverUntypedRemainder(of: deliveryText, after: typer, destination: destination)
        } else if autoPaste, let typer, typer.refusedSecureField {
            // A password field still has focus: never paste dictation into it.
            copyHandler(deliveryText)
            delivery = .copied
        } else {
            delivery = await deliverHandler(deliveryText, autoPaste, destination, selection, autoFocusField)
        }
        isAccessibilityGranted = TextInjector.isAccessibilityGranted
        hasAutoPastePermission = TextInjector.canAutoPaste
        lastDelivery = delivery
        let pasted = (delivery == .pasted)
        if submit, pasted, let pid = typer?.pid ?? destination?.application.processIdentifier {
            await TextInjector.pressReturn(in: pid)
        }
        let duration = autoPaste && !pasted ? 2.2 : 0.48
        showFeedback(.completed(entry, pasted: pasted), for: duration)
    }

    /// Live typing got part of the text in but couldn't finish: paste only what it didn't type,
    /// so nothing is duplicated, and copy that part if pasting isn't possible.
    private func deliverUntypedRemainder(of text: String, after typer: LiveTyper,
                                         destination: TextInjector.Destination?) async -> TextInjector.Delivery {
        let remainder = typer.untypedRemainder(of: text)
        guard !remainder.isEmpty else { return .pasted }
        let result = await deliverHandler(remainder, true, destination, nil, false)
        switch result {
        case .pasted, .needsAccessibility:
            return result
        default:
            copyHandler(remainder)
            return typer.typed.isEmpty ? result : .liveTypingStopped
        }
    }

    func dismissError() {
        guard case .error = dictationState else { return }
        feedbackTask?.cancel()
        feedbackTask = nil
        dictationState = .idle
    }

    func pasteEntry(_ entry: TranscriptionEntry, enhanced: Bool = false) {
        // A paste mid-recording would drop the live typer and leave the mic with no way to stop it.
        guard ![.microphonePermission, .listening, .transcribing].contains(dictationState) else { return }
        let text = enhanced ? (entry.enhanced?.text ?? entry.text) : entry.text
        let output = TranscriptionEntry(
            id: entry.id,
            text: text,
            timestamp: entry.timestamp,
            audioDuration: entry.audioDuration,
            inferenceDuration: entry.inferenceDuration
        )
        let destination = destinationProvider(previousApplication)
        onClosePopover?()
        recording.liveTyper = nil
        // The pill's Undo would otherwise revert an earlier dictation, not this paste.
        setUndoable(nil)
        Task {
            let delivery = await deliverHandler(output.text, true, destination, nil, autoFocusField)
            lastDelivery = delivery
            showFeedback(.completed(output, pasted: delivery == .pasted), for: 0.48)
        }
    }

    func setError(_ message: String) {
        showFeedback(.error(message), for: 4.0)
    }

    /// Clears a finished result from the pill right away (for example after Undo).
    func dismissCompletion() {
        guard case .completed = dictationState else { return }
        feedbackTask?.cancel()
        feedbackTask = nil
        dictationState = .idle
    }

    func showFeedback(_ feedback: DictationState, for seconds: Double) {
        var duration = seconds
        switch feedback {
        case .completed(_, let pasted):
            let completion = completionFeedback(pasted: pasted)
            duration = PillFeedback.duration(for: completion, requested: seconds)
            if completion != .practice {
                AccessibilityAnnouncer.announce(PillFeedback.announcement(completion))
            }
        case .error(let message):
            duration = PillFeedback.errorDuration(requested: seconds)
            AccessibilityAnnouncer.announce("Dictate error: \(message)")
        default:
            break
        }
        pillHovered = false
        dictationState = feedback
        feedbackTask?.cancel()
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            var held = 0.0
            while !Task.isCancelled, self?.pillHovered == true, held < PillFeedback.maxHoverHold {
                try? await Task.sleep(for: .milliseconds(250))
                held += 0.25
            }
            guard !Task.isCancelled, let self, dictationState == feedback else { return }
            dictationState = .idle
        }
    }
}
