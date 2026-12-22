import AppKit
import Foundation
import Observation
import ServiceManagement

/// What live typing is doing right now, for the pill to show.
/// Set by the live-typing code, read by the UI.
enum LiveTypingStatus: Equatable, Sendable {
    /// Not recording, or not in Stream live mode.
    case inactive
    /// Text is reaching the target field.
    case typing
    /// No text field to type into; the text will be copied on stop.
    case noTarget
    /// The target stopped accepting text (focus moved, field re-rendered, write failed).
    /// New text is held and delivered on stop.
    case stalled
}

@Observable
@MainActor
final class AppState {
    var dictationState: DictationState = .idle {
        didSet {
            if oldValue != dictationState {
                onPillVisibilityNeedsUpdate?()
                onMenuBarNeedsUpdate?()
            }
        }
    }
    var history: [TranscriptionEntry] = []
    var availableInputs: [AudioInputDevice] = []
    var isAccessibilityGranted: Bool = TextInjector.isAccessibilityGranted
    var hasAutoPastePermission = TextInjector.canAutoPaste
    var availablePromptProviders: Set<PromptProvider> = []
    /// Where the current recording's words go; replaced whole for each recording.
    var output = LiveOutput()
    var launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    /// True while onboarding's "Try it" step is on screen, so the pill treats that dictation as practice.
    var practiceDictationActive = false
    /// Mirrors whether the pill's live transcript drawer is open (set by the pill controller).
    var pillTranscriptExpanded = false
    /// A dictation asked for while the previous one was still transcribing; it starts as soon as that ends.
    var pendingStart: PendingStart?
    /// The running `session.finish()`; Escape cancels it while the state is `.transcribing`.
    var finishTask: Task<Void, Never>?
    var lastDelivery: TextInjector.Delivery?
    var modelDownloadProgress: Double?
    var modelDownloadError: String?
    var launchAtLoginError: String?
    var learner = VocabularyLearner()
    var learning: (typer: LiveTyper, anchor: LiveTyper.EditAnchor)?
    /// The open Enhanced prompt review. Setting it is the only thing that switches the keyboard's prompt keys.
    var review: PromptReview? {
        didSet {
            guard review != nil || oldValue != nil else { return }
            if review == nil { closingReview = oldValue }
            keyboard.setPromptActive(review != nil, review: review?.isEnhancing == false ? review : nil)
        }
    }
    /// The review that just ended. The pill still draws it while it moves to the next state.
    private(set) var closingReview: PromptReview?
    var enhancement: Task<Void, Never>?
    var previousApplication: NSRunningApplication?
    var undoableInsertion: LiveTyper?
    var undoExpiry: Task<Void, Never>?
    var accessibilityPollTask: Task<Void, Never>?
    var feedbackTask: Task<Void, Never>?
    var pillHovered = false
    var isCalibratingVoice = false
    var calibrationProgress: Double = 0
    var calibrationLevel: Float = 0
    var calibrationMessage: String?
    var calibrationTask: Task<Void, Never>?
    var microphoneRequestInProgress = false

    let useFileHistoryStorage: Bool
    let defaults: UserDefaults
    let session: DictationSession
    let keyboard: DictationKeyboard
    let mediaController = MediaController()
    let focusTracker = FocusTracker()
    let enableFocusTracking: Bool
    let isMicrophoneAuthorized: () -> Bool
    let promptEnhancerOverride: (@Sendable (PromptProvider, PromptStyle, EnhancementContext, String, String?) async throws -> String)?
    let copyHandler: (String) -> Void
    let destinationProvider: @MainActor (NSRunningApplication?) -> TextInjector.Destination?
    let selectionProvider: @MainActor (NSRunningApplication) -> TextSelectionSnapshot?
    let deliverHandler: @MainActor (String, Bool, TextInjector.Destination?, TextSelectionSnapshot?, Bool) async -> TextInjector.Delivery

    var onCollapseTranscript: (() -> Void)?
    var onToggleTranscriptExpanded: (() -> Void)?
    var onResetPillPosition: (() -> Void)?
    var onMenuBarNeedsUpdate: (() -> Void)?
    var onOpenSettings: ((SettingsTab?) -> Void)?
    var onClosePopover: (() -> Void)?
    var onPillVisibilityNeedsUpdate: (() -> Void)?

    var activeTarget: DictationTarget? { output.status.target }
    var isTargetLocked: Bool { output.status.isLocked }
    var isTargetInBackground: Bool { output.status.isInBackground }
    var promptRecording: Bool { output.isPaused }
    var modelStatus: ModelStatus {
        if let modelDownloadProgress { return .downloading(modelDownloadProgress) }
        if let modelDownloadError { return .error(modelDownloadError) }
        return session.modelStatus
    }
    var isModelMissing: Bool { !modelPath.isEmpty && !ModelDownload.isComplete(URL(fileURLWithPath: modelPath)) }
    var modelPath: String { session.modelPath }
    var waveformLevels: [Float] { session.waveformLevels }
    var audioSpectrum: AudioSpectrum { session.audioSpectrum }
    var recordingSeconds: Int { session.recordingSeconds }
    var liveTranscript: String { session.liveTranscript }
    var committedTranscript: String { session.committedTranscript }
    var shortcut: DictationShortcut { keyboard.shortcut }
    var isHotkeyRegistered: Bool { keyboard.isRegistered }
    var isMicrophoneMuted: Bool { session.isMuted }
    var spaceMuteUnavailable: Bool { keyboard.spaceMuteUnavailable }
    var dictionaryVoiceTarget: UUID? {
        if case .dictionaryAlias(let id) = session.destination { return id }
        return nil
    }

    var promptProvider: PromptProvider {
        didSet { defaults.set(promptProvider.rawValue, forKey: Keys.promptProvider) }
    }
    var promptStyle: PromptStyle {
        didSet { defaults.set(promptStyle.rawValue, forKey: Keys.promptStyle) }
    }
    var promptModels: [String: String] {
        didSet { defaults.set(promptModels, forKey: Keys.promptModels) }
    }
    var promptEfforts: [String: String] {
        didSet { defaults.set(promptEfforts, forKey: Keys.promptEfforts) }
    }
    var fallbackPromptProvider: Bool {
        didSet { defaults.set(fallbackPromptProvider, forKey: Keys.fallbackProvider) }
    }
    var showEnhanceStreamInPill: Bool {
        didSet {
            defaults.set(showEnhanceStreamInPill, forKey: Keys.showEnhanceStreamInPill)
            syncLivePreviewState()
            onPillVisibilityNeedsUpdate?()
        }
    }
    var pauseMediaWhileDictating: Bool {
        didSet { defaults.set(pauseMediaWhileDictating, forKey: Keys.pauseMedia) }
    }
    var contextualEnhance: Bool {
        didSet { defaults.set(contextualEnhance, forKey: Keys.context) }
    }
    var voiceCorrections: Bool {
        didSet { defaults.set(voiceCorrections, forKey: Keys.corrections) }
    }
    var learnCorrections: Bool {
        didSet {
            defaults.set(learnCorrections, forKey: Keys.learn)
            if !learnCorrections { learning = nil; learner = VocabularyLearner() }
        }
    }
    var pauseDelay: Double {
        didSet {
            defaults.set(pauseDelay, forKey: Keys.pause)
            session.silenceTimeout = pauseDelay
        }
    }
    var haptics: Bool {
        didSet { defaults.set(haptics, forKey: Keys.haptics) }
    }
    var activationMode: ActivationMode {
        didSet {
            defaults.set(activationMode.rawValue, forKey: Keys.activationMode)
            keyboard.activationMode = activationMode
            updateSpaceMute()
        }
    }

    var holdSpaceToMute: Bool {
        didSet {
            defaults.set(holdSpaceToMute, forKey: Keys.holdSpaceToMute)
            updateSpaceMute()
        }
    }
    var returnSubmits: Bool {
        didSet { defaults.set(returnSubmits, forKey: Keys.returnSubmits) }
    }
    var dictionary: [DictionaryEntry] {
        didSet {
            if let data = try? JSONEncoder().encode(dictionary) {
                defaults.set(data, forKey: Keys.dictionary)
            }
        }
    }

    var spokenFormattingEnabled: Bool {
        didSet { defaults.set(spokenFormattingEnabled, forKey: Keys.spokenFormatting) }
    }

    var spokenFormattingPrefix: String {
        didSet { defaults.set(spokenFormattingPrefix, forKey: Keys.formattingPrefix) }
    }

    var autoPaste: Bool {
        didSet {
            defaults.set(autoPaste, forKey: Keys.autoPaste)
        }
    }

    var autoFocusField: Bool {
        didSet { defaults.set(autoFocusField, forKey: Keys.autoFocusField) }
    }

    var lockTargetByDefault: Bool {
        didSet { defaults.set(lockTargetByDefault, forKey: Keys.lockTargetByDefault) }
    }

    var typeWhileSpeaking: Bool {
        didSet { defaults.set(typeWhileSpeaking, forKey: Keys.typeWhileSpeaking) }
    }

    var streamingCommitMode: StreamingCommitMode {
        didSet {
            defaults.set(streamingCommitMode.rawValue, forKey: Keys.streamingCommitMode)
            session.streamingCommitMode = streamingCommitMode
        }
    }

    var installUpdatesAutomatically: Bool {
        didSet {
            defaults.set(installUpdatesAutomatically, forKey: Keys.installUpdatesAutomatically)
        }
    }

    var soundCues: Bool {
        didSet {
            defaults.set(soundCues, forKey: Keys.soundCues)
        }
    }

    var autoHidePillWhenIdle: Bool {
        didSet {
            defaults.set(autoHidePillWhenIdle, forKey: Keys.autoHidePill)
            onPillVisibilityNeedsUpdate?()
        }
    }

    var livePreviewEnabled: Bool {
        didSet {
            defaults.set(livePreviewEnabled, forKey: Keys.livePreviewEnabled)
            syncLivePreviewState()
        }
    }

    var idleUnloadOption: IdleUnloadOption {
        didSet {
            defaults.set(idleUnloadOption.rawValue, forKey: Keys.idleUnloadSeconds)
            session.idleUnloadDelay = idleUnloadOption.duration
        }
    }

    var selectedInputUID: String? {
        didSet {
            defaults.set(selectedInputUID, forKey: Keys.selectedInputUID)
        }
    }

    var proximityMode: MicProximityMode {
        didSet {
            defaults.set(proximityMode.rawValue, forKey: Keys.proximityMode)
            syncVoiceGate()
        }
    }

    var calibratedVoiceDB: Double? {
        didSet {
            if let calibratedVoiceDB {
                defaults.set(calibratedVoiceDB, forKey: Keys.calibratedVoiceDB)
            } else {
                defaults.removeObject(forKey: Keys.calibratedVoiceDB)
            }
            syncVoiceGate()
        }
    }

    convenience init() {
        self.init(
            defaults: .standard,
            session: DictationSession(),
            keyboard: DictationKeyboard(),
            autoWarmUp: true,
            enableFocusTracking: true
        )
    }

    init(
        defaults: UserDefaults = .standard,
        session: DictationSession,
        keyboard: DictationKeyboard,
        autoWarmUp: Bool = false,
        enableFocusTracking: Bool = false,
        isMicrophoneAuthorized: @escaping () -> Bool = { AudioRecorder.microphoneAuthorization == .authorized },
        promptEnhancerOverride: (@Sendable (PromptProvider, PromptStyle, EnhancementContext, String, String?) async throws -> String)? = nil,
        copyHandler: @escaping (String) -> Void = { TextInjector.copyToClipboard($0) },
        destinationProvider: @escaping @MainActor (NSRunningApplication?) -> TextInjector.Destination? = { TextInjector.destination(previousApplication: $0) },
        selectionProvider: @escaping @MainActor (NSRunningApplication) -> TextSelectionSnapshot? = { AppState.editableSelection(in: $0) },
        deliverHandler: @escaping @MainActor (String, Bool, TextInjector.Destination?, TextSelectionSnapshot?, Bool) async -> TextInjector.Delivery = {
            await TextInjector.deliver($0, autoPaste: $1, destination: $2, selection: $3, autoFocus: $4)
        }
    ) {
        self.defaults = defaults
        self.useFileHistoryStorage = (defaults === UserDefaults.standard)
        self.session = session
        self.keyboard = keyboard
        self.enableFocusTracking = enableFocusTracking
        self.isMicrophoneAuthorized = isMicrophoneAuthorized
        self.promptEnhancerOverride = promptEnhancerOverride
        self.copyHandler = copyHandler
        self.destinationProvider = destinationProvider
        self.selectionProvider = selectionProvider
        self.deliverHandler = deliverHandler
        self.promptProvider = PromptProvider(rawValue: defaults.string(forKey: Keys.promptProvider) ?? "") ?? .codex
        self.promptStyle = PromptStyle(rawValue: defaults.string(forKey: Keys.promptStyle) ?? "") ?? .code
        self.promptModels = defaults.dictionary(forKey: Keys.promptModels) as? [String: String] ?? [:]
        self.promptEfforts = defaults.dictionary(forKey: Keys.promptEfforts) as? [String: String] ?? [:]
        self.fallbackPromptProvider = defaults.object(forKey: Keys.fallbackProvider) as? Bool ?? true
        self.showEnhanceStreamInPill = defaults.object(forKey: Keys.showEnhanceStreamInPill) as? Bool ?? false
        self.pauseMediaWhileDictating = defaults.bool(forKey: Keys.pauseMedia)
        self.contextualEnhance = defaults.object(forKey: Keys.context) as? Bool ?? true
        self.voiceCorrections = defaults.object(forKey: Keys.corrections) as? Bool ?? true
        self.learnCorrections = defaults.bool(forKey: Keys.learn)
        self.pauseDelay = defaults.double(forKey: Keys.pause)
        self.haptics = defaults.object(forKey: Keys.haptics) as? Bool ?? true
        self.holdSpaceToMute = defaults.bool(forKey: Keys.holdSpaceToMute)
        self.returnSubmits = defaults.object(forKey: Keys.returnSubmits) as? Bool ?? true
        self.dictionary = defaults.data(forKey: Keys.dictionary)
            .flatMap { try? JSONDecoder().decode([DictionaryEntry].self, from: $0) } ?? []
        self.spokenFormattingEnabled = defaults.bool(forKey: Keys.spokenFormatting)
        self.spokenFormattingPrefix = defaults.string(forKey: Keys.formattingPrefix) ?? "literal"
        self.activationMode = ActivationMode(rawValue: defaults.string(forKey: Keys.activationMode) ?? "") ?? .toggle
        self.autoPaste = defaults.object(forKey: Keys.autoPaste) as? Bool ?? true
        self.autoFocusField = defaults.object(forKey: Keys.autoFocusField) as? Bool ?? true
        self.lockTargetByDefault = defaults.bool(forKey: Keys.lockTargetByDefault)
        self.typeWhileSpeaking = defaults.object(forKey: Keys.typeWhileSpeaking) as? Bool ?? true
        self.streamingCommitMode = defaults.string(forKey: Keys.streamingCommitMode)
            .flatMap(StreamingCommitMode.init(rawValue:)) ?? .wordByWord
        self.soundCues = defaults.object(forKey: Keys.soundCues) as? Bool ?? true
        self.installUpdatesAutomatically = defaults.bool(forKey: Keys.installUpdatesAutomatically)
        self.autoHidePillWhenIdle = defaults.object(forKey: Keys.autoHidePill) as? Bool ?? false
        self.livePreviewEnabled = defaults.object(forKey: Keys.livePreviewEnabled) as? Bool ?? true
        let savedUnload = defaults.object(forKey: Keys.idleUnloadSeconds) as? Int
        self.idleUnloadOption = savedUnload.flatMap(IdleUnloadOption.init(rawValue:)) ?? .never
        self.selectedInputUID = defaults.string(forKey: Keys.selectedInputUID)
        let savedCalibratedDB = defaults.object(forKey: Keys.calibratedVoiceDB) as? Double
        self.calibratedVoiceDB = savedCalibratedDB
        let savedProximity = defaults.string(forKey: Keys.proximityMode).flatMap(MicProximityMode.init(rawValue:))
        if savedProximity == .calibrated, savedCalibratedDB == nil {
            self.proximityMode = .balanced
        } else {
            self.proximityMode = savedProximity ?? .balanced
        }

        self.history = Self.loadHistory(defaults: defaults, fromFile: useFileHistoryStorage)

        self.session.livePreviewEnabled = self.livePreviewEnabled
        self.session.streamingCommitMode = self.streamingCommitMode
        self.session.idleUnloadDelay = self.idleUnloadOption.duration
        syncVoiceGate()
        configureCallbacks()
        if autoWarmUp {
            loadAndWarmModel()
            Task { @MainActor [weak self] in
                guard let self else { return }
                let providers = await Task.detached(priority: .utility) {
                    Set(PromptProvider.allCases.filter { $0.executable != nil })
                }.value
                let inputs = AudioRecorder.availableInputDevices()
                self.availablePromptProviders = providers
                self.availableInputs = inputs
                if self.defaults.string(forKey: Keys.promptProvider) == nil,
                   !providers.contains(self.promptProvider),
                   let fallback = PromptProvider.allCases.first(where: { providers.contains($0) }) {
                    self.promptProvider = fallback
                }
            }
        } else {
            self.availablePromptProviders = Set(PromptProvider.allCases.filter { $0.executable != nil })
            self.availableInputs = AudioRecorder.availableInputDevices()
        }
    }

    private func configureCallbacks() {
        keyboard.activationMode = activationMode
        session.silenceTimeout = pauseDelay
        session.onPause = { [weak self] in
            guard let self, activationMode == .toggle, dictionaryVoiceTarget == nil else { return }
            stopAndTranscribe()
        }
        session.onAudioDeviceLost = { [weak self] in
            guard let self, dictationState == .listening else { return }
            stopAndTranscribe()
        }
        keyboard.onShortcutDown = { [weak self] in self?.session.prewarm() }
        keyboard.onSystemSuspend = { [weak self] in self?.handleSystemSuspend() }
        keyboard.onUndoInvalidated = { [weak self] in self?.invalidateUndo() }
        session.onPreviewChanged = { [weak self] in
            guard let self, pillTranscriptExpanded else { return }
            onPillVisibilityNeedsUpdate?()
        }
        keyboard.onAction = { [weak self] action in
            guard let self else { return false }
            switch action {
            case .toggle:
                toggleRecording()
            case .startHold:
                return startRecording()
            case .startPromptHold:
                if dictationState == .listening {
                    guard canSwitchToPrompt else { return false }
                    enablePromptModeWhileListening()
                    return true
                }
                if dictationState != .transcribing, !promptActive, canSwitchToPrompt, openSelectionIfAvailable() { return false }
                return startRecording(prompt: true)
            case .stopHold:
                stopAndTranscribe()
            case .submit:
                stopAndTranscribe(submit: true)
            case .prompt:
                promptShortcut()
            case .cancel:
                if promptActive { dismissPrompt() } else { cancelRecording() }
            case .undo:
                undoLastDictation()
            }
            return false
        }
        keyboard.onMuteChanged = { [weak self] muted in
            self?.session.setMuted(muted)
            self?.onMenuBarNeedsUpdate?()
        }
        keyboard.onReviewKey = { [weak self] action in
            guard let self, let review = shownReview else { return }
            switch action {
            case .confirm:
                if review.failure == nil { confirmPrompt() }
            case .toggleOriginal:
                if review.entry.enhanced != nil { self.review?.showOriginal.toggle() }
            case .copy:
                if !review.isDraft { acceptPrompt(copyOnly: true) }
            case .retry:
                if !review.isDraft { retryPrompt() }
            }
        }
        session.onCommittedTranscript = { [weak self] in self?.output.commit($0) }
        session.onCommittedVoiceCorrection = { [weak self] in self?.output.commit($0, allowShrink: true) }
        session.onCaptureEnded = { [weak self] in
            guard let self else { return }
            keyboard.recordingEnded()
            mediaController.resumeIfPaused()
            if dictationState == .transcribing { playCue(start: false) }
        }
    }
}
