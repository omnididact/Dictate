import AppKit

extension AppState {
    func shouldEvaporateCompletion(pasted: Bool) -> Bool {
        pasted || !autoPaste
    }

    var canUndoLastDictation: Bool { undoableInsertion != nil && TextInjector.canAutoPaste }

    func undoLastDictation() {
        if dictationState == .listening { cancelRecording() }
        learning = nil
        if let undoable = undoableInsertion, !undoable.revertInBackgroundIfNative() {
            Task { _ = await undoable.revertAsync(allowAppSwitch: false) }
        }
        setUndoable(nil)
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

    func deliver(_ entry: TranscriptionEntry, destination: TextInjector.Destination?,
                 selection: TextSelectionSnapshot? = nil, submit: Bool = false) async {
        let typer = liveTyper
        liveTyper = nil
        let deliveryText = liveSegment(of: entry.text)
        handoffCommittedPrefix = ""
        let shouldReturnToTarget = destination?.returnToTarget ?? false
        if autoPaste, let typer {
            await typer.ensureFocusBeforeFinalUpdate(activateApp: shouldReturnToTarget)
        }
        let delivery: TextInjector.Delivery
        let allowFinalShrink = session.lastFinishAppliedVoiceCorrection || session.lastFinishRefinedSingleWord
        if deliveryText.isEmpty, typer != nil, !allowFinalShrink {
            delivery = .pasted
        } else if autoPaste, let typer,
                  await typer.updateAsync(
                      to: deliveryText,
                      maxBackspaces: (typer.typed.isEmpty || allowFinalShrink) ? nil : 0,
                      allowShrink: allowFinalShrink
                  ) {
            delivery = .pasted
            setUndoable(typer)
            if learnCorrections, let anchor = typer.editAnchor() { learning = (typer, anchor) }
        } else if autoPaste, let typer, typer.abandoned || !typer.typed.isEmpty {
            copyHandler(entry.text)
            delivery = .focusChanged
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

    func dismissError() {
        guard case .error = dictationState else { return }
        feedbackTask?.cancel()
        feedbackTask = nil
        dictationState = .idle
    }

    func pasteEntry(_ entry: TranscriptionEntry, enhanced: Bool = false) {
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
        liveTyper = nil
        Task {
            let delivery = await deliverHandler(output.text, true, destination, nil, autoFocusField)
            lastDelivery = delivery
            showFeedback(.completed(output, pasted: delivery == .pasted), for: 0.48)
        }
    }

    func setError(_ message: String) {
        showFeedback(.error(message), for: 4.0)
    }

    func showFeedback(_ feedback: DictationState, for seconds: Double) {
        dictationState = feedback
        feedbackTask?.cancel()
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            while !Task.isCancelled, self?.pillHovered == true {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, let self, dictationState == feedback else { return }
            dictationState = .idle
        }
    }
}
