import AppKit
import Carbon
import Observation

@MainActor
protocol DictationHotkeys: AnyObject {
    var onMainKeyDown: (() -> Void)? { get set }
    var onMainKeyChordUsed: (() -> Void)? { get set }
    var onMainKeyUp: (() -> Void)? { get set }
    var onPromptChordDown: (() -> Void)? { get set }
    var onPromptPressed: (() -> Void)? { get set }
    var onEscapePressed: (() -> Void)? { get set }
    var onReturnPressed: (() -> Void)? { get set }
    /// The Mac is about to sleep or the user switched away from this login session.
    var onSystemSuspend: (() -> Void)? { get set }
    func register(shortcut: DictationShortcut) -> Bool
    func suspend()
    func setEscapeCaptureEnabled(_ enabled: Bool)
    func setReturnCaptureEnabled(_ enabled: Bool)
}

extension DictationHotkeys {
    var onSystemSuspend: (() -> Void)? {
        get { nil }
        set {}
    }
}

extension HotkeyManager: DictationHotkeys {}

@Observable
@MainActor
final class DictationKeyboard {
    enum Action {
        case toggle, startHold, startPromptHold, stopHold, cancel, undo, prompt, submit
    }

    static let promptShortcut = "⌃⇧Space"
    let shortcut: DictationShortcut = .rightOption
    private(set) var isRegistered: Bool
    private(set) var spaceMuteUnavailable = false

    var activationMode: ActivationMode = .toggle
    var onAction: ((Action) -> Bool)?
    /// The dictation key went down; a good moment to start loading an unloaded model.
    var onShortcutDown: (() -> Void)?
    /// Sleep or a user switch: the keyboard state is reset and the app should stop listening.
    var onSystemSuspend: (() -> Void)?
    /// The user typed something else after a dictation, so Undo no longer applies.
    var onUndoInvalidated: (() -> Void)?
    var onMuteChanged: ((Bool) -> Void)?
    var onReviewKey: ((ReviewKeyHandler.Action) -> Void)?

    private let hotkeys: any DictationHotkeys
    private let spaceMute = SpaceMute()
    private let undoKey = UndoKey()
    private let reviewKeys = ReviewKeyHandler()
    private var isRecording = false
    private var isTranscribing = false
    private var isPromptActive = false
    private var holdOwnsRecording = false
    private var pendingTogglePress = false
    private var promptChord = false

    init(hotkeys: any DictationHotkeys = HotkeyManager()) {
        self.hotkeys = hotkeys
        isRegistered = hotkeys.register(shortcut: shortcut)
        hotkeys.onMainKeyDown = { [weak self] in self?.pressShortcut() }
        hotkeys.onMainKeyChordUsed = { [weak self] in self?.cancelChord() }
        hotkeys.onMainKeyUp = { [weak self] in self?.releaseShortcut() }
        hotkeys.onPromptChordDown = { [weak self] in self?.pressPromptChord() }
        hotkeys.onPromptPressed = { [weak self] in _ = self?.onAction?(.prompt) }
        hotkeys.onEscapePressed = { [weak self] in _ = self?.onAction?(.cancel) }
        hotkeys.onReturnPressed = { [weak self] in _ = self?.onAction?(.submit) }
        hotkeys.onSystemSuspend = { [weak self] in self?.systemSuspended() }
        spaceMute.onMuteChanged = { [weak self] in self?.onMuteChanged?($0) }
        undoKey.onUndo = { [weak self] in
            guard let self else { return }
            pendingTogglePress = false
            holdOwnsRecording = false
            _ = onAction?(.undo)
        }
        undoKey.onInvalidate = { [weak self] in self?.onUndoInvalidated?() }
        reviewKeys.onAction = { [weak self] in self?.onReviewKey?($0) }
    }

    private func pressShortcut() {
        onShortcutDown?()
        switch activationMode {
        case .toggle:
            pendingTogglePress = true
        case .hold:
            if !isRecording, onAction?(.startHold) == true { holdOwnsRecording = true }
        }
    }

    private func pressPromptChord() {
        onShortcutDown?()
        promptChord = true
        if activationMode == .toggle {
            pendingTogglePress = true
        } else if !isRecording || holdOwnsRecording {
            if onAction?(.startPromptHold) == true { holdOwnsRecording = true }
        }
    }

    private func cancelChord() {
        pendingTogglePress = false
        if promptChord && holdOwnsRecording {
            holdOwnsRecording = false
            _ = onAction?(.cancel)
        }
        promptChord = false
    }

    private func releaseShortcut() {
        defer { promptChord = false }
        if holdOwnsRecording {
            holdOwnsRecording = false
            pendingTogglePress = false
            _ = onAction?(.stopHold)
            return
        }
        guard pendingTogglePress else { return }
        pendingTogglePress = false
        _ = onAction?(promptChord ? .prompt : .toggle)
    }

    func recordingStarted(spaceMuteEnabled: Bool, accessibilityGranted: Bool, returnSubmits: Bool = false) {
        isRecording = true
        hotkeys.setEscapeCaptureEnabled(true)
        hotkeys.setReturnCaptureEnabled(returnSubmits)
        configureSpaceMute(enabled: spaceMuteEnabled, accessibilityGranted: accessibilityGranted)
    }

    func recordingEnded() {
        promptChord = false
        isRecording = false
        holdOwnsRecording = false
        pendingTogglePress = false
        hotkeys.setEscapeCaptureEnabled(isPromptActive || isTranscribing)
        hotkeys.setReturnCaptureEnabled(false)
        spaceMute.stop()
    }

    /// Keeps Escape captured after the mic closes so a slow transcription can be cancelled.
    func transcriptionStarted() {
        isTranscribing = true
        hotkeys.setEscapeCaptureEnabled(true)
    }

    func transcriptionEnded() {
        isTranscribing = false
        hotkeys.setEscapeCaptureEnabled(isPromptActive || isRecording)
    }

    private func systemSuspended() {
        promptChord = false
        holdOwnsRecording = false
        pendingTogglePress = false
        onSystemSuspend?()
    }

    func setPromptActive(_ active: Bool, review: PromptReview? = nil) {
        isPromptActive = active
        hotkeys.setEscapeCaptureEnabled(active || isRecording || isTranscribing)
        if active, let review, TextInjector.canAutoPaste {
            reviewKeys.start(isDraft: review.isDraft, hasRevision: review.entry.enhanced != nil)
        } else {
            reviewKeys.stop()
        }
    }

    func setUndoAvailable(_ available: Bool) {
        if available { undoKey.start() } else { undoKey.stop() }
    }

    func configureSpaceMute(enabled: Bool, accessibilityGranted: Bool) {
        spaceMute.stop()
        spaceMuteUnavailable = isRecording && enabled && (!accessibilityGranted || !spaceMute.start())
    }
}
