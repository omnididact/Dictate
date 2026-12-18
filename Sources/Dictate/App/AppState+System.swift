import AppKit
import ServiceManagement

extension AppState {
    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            launchAtLoginError = nil
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                launchAtLoginError = "Move Dictate to Applications to enable launch at login."
            }
        }
    }

    func refreshSystemState() {
        availableInputs = AudioRecorder.availableInputDevices()
        isAccessibilityGranted = TextInjector.isAccessibilityGranted
        hasAutoPastePermission = TextInjector.canAutoPaste
        availablePromptProviders = Set(PromptProvider.allCases.filter { $0.executable != nil })
        if dictationState == .microphonePermission && isMicrophoneAuthorized() {
            dictationState = .idle
        }
        onMenuBarNeedsUpdate?()
    }

    func requestMicrophonePermission() {
        guard AudioRecorder.microphoneAuthorization == .notDetermined,
              !microphoneRequestInProgress else { return }
        microphoneRequestInProgress = true
        NSApp.activate(ignoringOtherApps: true)
        Task {
            let granted = await AudioRecorder.requestMicrophoneAccess()
            microphoneRequestInProgress = false
            if granted { refreshSystemState() }
        }
    }

    func openMicrophoneSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        NSWorkspace.shared.open(url)
    }

    func revealModelInFinder() {
        let url = URL(fileURLWithPath: modelPath)
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let parent = url.deletingLastPathComponent()
            if fm.fileExists(atPath: parent.path) {
                NSWorkspace.shared.open(parent)
            }
        }
    }

    func requestAccessibility() {
        TextInjector.requestAccessibilityPrompt()
        accessibilityPollTask?.cancel()
        accessibilityPollTask = Task { [weak self] in
            for _ in 0..<30 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                let granted = TextInjector.isAccessibilityGranted
                let canPaste = TextInjector.canAutoPaste
                if isAccessibilityGranted != granted { isAccessibilityGranted = granted }
                if hasAutoPastePermission != canPaste { hasAutoPastePermission = canPaste }
                if granted && canPaste {
                    onMenuBarNeedsUpdate?()
                    return
                }
            }
        }
    }
}
