import AppKit

/// What the pill shows for one state, derived from app state. `PillView` draws it and
/// `FloatingPanelController` sizes and places the window from the same value.
struct PillContent: Equatable {
    enum Tone: Equatable { case muted, attention, processing, prompt, failure }

    /// The round slot on the left.
    enum Leading: Equatable {
        case record, stop
        case icon(String, Tone, pulses: Bool = false)
    }

    /// The buttons on the right, in order.
    enum Control: Equatable {
        case record, settings, expand, undo, fixAccessibility
        /// `provider` is nil when no prompt provider is installed.
        case prompt(provider: PromptProvider?, active: Bool)
        case mute(muted: Bool)
        case lock(locked: Bool, buffered: Bool, app: String)
        case copy(TranscriptionEntry)
        case cancelEnhancement, stopTranscribing, allowMicrophone, dismissMicrophone, dismissError
    }

    /// The line under the compact listening bar saying where the words are going.
    struct Caption: Equatable {
        var text: String
        var tone = Tone.muted
        /// The target app, shown as its icon.
        var app: pid_t?
    }

    var size: CGSize
    var leading: Leading?
    var controls: [Control] = []
    /// Beside the waveform, when the bar is expanded or a spoken edit is recording.
    var label: String?
    var caption: Caption?
    /// Set while live text is being held back; the hint for the buffering dot.
    var bufferingHint: String?
    var completion: PillCompletion?
    /// A finished result that skips its status row and exhales.
    var evaporates = false
    /// The field the pill should not cover.
    var avoid: DictationTarget?
}

extension AppState {
    func pillContent(for state: DictationState, expanded: Bool) -> PillContent {
        var content = PillContent(size: PillLayout.size(for: state))
        switch state {
        case .idle:
            if PillLayout.idleIsWide(modelStatus) {
                content.size = CGSize(width: PillLayout.idleWideWidth, height: PillLayout.bar.height)
            }
            content.leading = .record
            content.controls = [pillPromptControl, .settings]
        case .listening:
            addListening(to: &content, expanded: expanded)
        case .transcribing:
            content.leading = .icon("waveform", .processing, pulses: true)
            content.controls = [.stopTranscribing]
        case .enhancing:
            content.leading = .icon("sparkles", .prompt, pulses: true)
            content.controls = [.cancelEnhancement]
        case .promptReview:
            break
        case .microphonePermission:
            content.leading = .icon("mic.slash.fill", .attention)
            content.controls = [.allowMicrophone, .dismissMicrophone]
        case .error:
            content.leading = .icon("exclamationmark.triangle.fill", .failure)
            content.controls = [.record, .dismissError]
        case .completed(let entry, let pasted):
            let completion = completionFeedback(pasted: pasted)
            content.completion = completion
            content.evaporates = shouldEvaporateCompletion(pasted: pasted)
            content.size = content.evaporates
                ? CGSize(width: 296, height: PillLayout.bar.height)
                : PillLayout.completedSize(completion)
            content.leading = .record
            if completion == .pasted(undoable: true) { content.controls.append(.undo) }
            if case .failed(_, let fix) = completion {
                content.leading = .icon("doc.on.clipboard", .attention)
                if fix == .accessibility { content.controls.append(.fixAccessibility) }
            }
            content.controls.append(.copy(entry))
        }
        return content
    }

    private var pillPromptControl: PillContent.Control {
        .prompt(provider: availablePromptProviders.isEmpty ? nil : promptProvider, active: promptRecording)
    }

    private func addListening(to content: inout PillContent, expanded: Bool) {
        let editing = isEditingSelection
        let plain = !editing && dictionaryVoiceTarget == nil
        content.size = PillLayout.listeningSize(
            characters: 0, expanded: expanded, compactStream: !editing, caption: plain
        )
        content.leading = .stop
        if plain {
            content.controls.append(.mute(muted: isMicrophoneMuted))
            if dictationState == .listening, let target = activeTarget {
                content.controls.append(.lock(locked: isTargetLocked, buffered: isTargetInBackground, app: target.appName))
            }
            content.controls.append(.expand)
        } else if editing && (expanded || showEnhanceStreamInPill) {
            content.controls.append(.expand)
        }
        if canSwitchToPrompt && !availablePromptProviders.isEmpty { content.controls.append(pillPromptControl) }

        if editing {
            content.label = "Speak your edit"
        } else if expanded {
            content.label = modelStatus == .loading ? "Loading model…"
                : promptRecording ? "Enhance draft" : "Live transcript"
        }
        if plain && !expanded { content.caption = pillCaption }
        if dictationState == .listening, !promptRecording, plain, autoPaste,
           output.status.isInBackground || output.status.isBuffering {
            content.bufferingHint = pasteTarget.map { "Buffering — stop to paste into \($0)" }
                ?? "Buffering — click a text field or stop to copy"
        }
        if !isTargetInBackground, let target = activeTarget, target.element != nil { content.avoid = target }
    }

    /// The app Stop will paste into; nil when the text will only be copied.
    private var pasteTarget: String? {
        guard hasAutoPastePermission, !output.status.stopCopies else { return nil }
        return activeTarget?.appName
    }

    private var pillCaption: PillContent.Caption {
        if modelStatus == .loading { return .init(text: "Loading model… keep talking", tone: .processing) }
        if promptRecording {
            return .init(text: "Prompt draft · you review it before it’s inserted", tone: .prompt)
        }
        if !autoPaste { return .init(text: "Copy only · text goes to the clipboard") }
        let typing = dictationState == .listening && typeWhileSpeaking && livePreviewEnabled
            ? output.status.typing : .inactive
        switch typing {
        case .stalled:
            return .init(text: pasteTarget.map { "Not typing — will paste into \($0) on stop" }
                ?? "Not typing — click a text field (text will be copied)", tone: .attention)
        case .noTarget:
            return .init(text: pasteTarget.map { "No text field — will paste into \($0) on stop" }
                ?? "No text field — will copy on stop", tone: .attention)
        case .typing, .inactive: break
        }
        if dictationState == .listening && session.streamingStalled {
            return .init(text: "Still working — text will appear when ready", tone: .attention)
        }
        if let target = activeTarget {
            let field = target.fieldLabel.flatMap { $0.isEmpty ? nil : " · \($0)" } ?? ""
            let lock = isTargetLocked ? " (locked)" : ""
            return .init(text: "\(target.appName)\(field)\(lock)", app: target.pid)
        }
        return .init(text: outputMode == .streamLive
            ? "Click a text field to type into it" : "Pastes into the focused field when you stop")
    }
}
