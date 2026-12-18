import Foundation

enum IdleUnloadOption: Int, CaseIterable, Identifiable, Sendable {
    case never = 0
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .never: return "Never"
        case .oneMinute: return "1 min"
        case .fiveMinutes: return "5 min"
        case .fifteenMinutes: return "15 min"
        }
    }

    var duration: Duration? {
        rawValue > 0 ? .seconds(rawValue) : nil
    }
}

enum DictationOutputMode: String, CaseIterable, Identifiable, Sendable {
    case streamLive = "stream"
    case pasteOnStop = "paste"
    case copyOnly = "copy"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .streamLive: return "Stream live"
        case .pasteOnStop: return "Paste on stop"
        case .copyOnly: return "Copy only"
        }
    }

    var description: String {
        switch self {
        case .streamLive:
            return "Streams words directly into the active field as you speak — strictly append-only."
        case .pasteOnStop:
            return "Shows live words in the pill, then inserts the full transcript once when you stop."
        case .copyOnly:
            return "Copies transcripts to the clipboard without typing or pasting into other apps."
        }
    }
}

extension AppState {
    var outputMode: DictationOutputMode {
        get {
            if !autoPaste { return .copyOnly }
            return (typeWhileSpeaking && livePreviewEnabled) ? .streamLive : .pasteOnStop
        }
        set {
            switch newValue {
            case .streamLive:
                autoPaste = true
                livePreviewEnabled = true
                typeWhileSpeaking = true
            case .pasteOnStop:
                autoPaste = true
                typeWhileSpeaking = false
            case .copyOnly:
                autoPaste = false
                typeWhileSpeaking = false
            }
        }
    }

    func syncLivePreviewState() {
        session.livePreviewEnabled = livePreviewEnabled || (promptRecording && showEnhanceStreamInPill)
    }

    var activeVoiceGateDB: Double {
        proximityMode.gateParameters(calibratedVoiceDB: calibratedVoiceDB).gateDB
    }

    func syncVoiceGate() {
        let params = proximityMode.gateParameters(calibratedVoiceDB: calibratedVoiceDB)
        session.voiceGatePower = params.minPower
        session.voiceFloorMultiplier = params.floorMultiplier
    }

    func startVoiceCalibration() {
        guard !isCalibratingVoice, dictationState != .listening, dictationState != .transcribing else { return }
        guard isMicrophoneAuthorized() else {
            requestMicrophonePermission()
            calibrationMessage = "Allow microphone access to calibrate."
            return
        }
        let deviceID = selectedInputUID.flatMap { uid in
            AudioRecorder.availableInputDevices().first { $0.uid == uid }?.id
        }
        isCalibratingVoice = true
        calibrationProgress = 0
        calibrationLevel = 0
        calibrationMessage = nil
        calibrationTask?.cancel()
        calibrationTask = Task { [weak self] in
            do {
                let measured = try await AudioRecorder.calibrateVoice(deviceID: deviceID, duration: .seconds(3)) { [weak self] progress, level in
                    Task { @MainActor [weak self] in
                        self?.calibrationProgress = progress
                        self?.calibrationLevel = level
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.isCalibratingVoice = false
                self.calibrationProgress = 0
                self.calibrationLevel = 0
                if let measured {
                    self.calibratedVoiceDB = measured
                    self.proximityMode = .calibrated
                    let gateDB = Int(self.activeVoiceGateDB.rounded())
                    self.calibrationMessage = "Calibrated at \(Int(measured.rounded())) dB (gate: \(gateDB) dB)."
                } else {
                    self.calibrationMessage = "No voice detected. Speak normally during calibration and try again."
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.isCalibratingVoice = false
                self.calibrationProgress = 0
                self.calibrationLevel = 0
                self.calibrationMessage = error.localizedDescription
            }
        }
    }

    func cancelVoiceCalibration() {
        calibrationTask?.cancel()
        calibrationTask = nil
        isCalibratingVoice = false
        calibrationProgress = 0
        calibrationLevel = 0
    }

    enum Keys {
        static let holdSpaceToMute = "dictate.holdSpaceToMute"
        static let seenOnboardingWelcome = "dictate.onboarding.seenWelcome"
        static let returnSubmits = "dictate.returnSubmits"
        static let dictionary = "dictate.dictionary"
        static let spokenFormatting = "dictate.spokenFormatting"
        static let formattingPrefix = "dictate.formattingPrefix"
        static let activationMode = "dictate.activationMode"
        static let autoPaste = "dictate.autoPaste"
        static let autoFocusField = "dictate.autoFocusField"
        static let lockTargetByDefault = "dictate.lockTargetByDefault"
        static let soundCues = "dictate.soundCues"
        static let installUpdatesAutomatically = "SUAutomaticallyUpdate"
        static let typeWhileSpeaking = "dictate.typeWhileSpeaking"
        static let streamingCommitMode = "dictate.streamingCommitMode"
        static let autoHidePill = "dictate.autoHidePill"
        static let livePreviewEnabled = "dictate.livePreviewEnabled"
        static let idleUnloadSeconds = "dictate.idleUnloadSeconds"
        static let selectedInputUID = "dictate.selectedInputUID"
        static let proximityMode = "dictate.proximityMode"
        static let calibratedVoiceDB = "dictate.calibratedVoiceDB"
        static let promptProvider = "dictate.promptProvider"
        static let promptStyle = "dictate.promptStyle"
        static let promptModels = "dictate.promptModels"
        static let promptEfforts = "dictate.promptEfforts"
        static let fallbackProvider = "dictate.fallbackProvider"
        static let showEnhanceStreamInPill = "dictate.showEnhanceStreamInPill"
        static let pauseMedia = "dictate.pauseMedia"
        static let context = "dictate.context"
        static let corrections = "dictate.corrections"
        static let learn = "dictate.learn"
        static let pause = "dictate.pause"
        static let haptics = "dictate.haptics"
        static let history = "dictate.history"
    }

    var spaceMuteEnabled: Bool { holdSpaceToMute && activationMode == .toggle }

    func updateSpaceMute() {
        keyboard.configureSpaceMute(enabled: spaceMuteEnabled, accessibilityGranted: TextInjector.isAccessibilityGranted)
    }
}
