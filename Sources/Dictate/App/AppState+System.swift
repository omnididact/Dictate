import AppKit
import ServiceManagement

extension AppState {
    var launchAtLogin: Bool {
        get { launchAtLoginEnabled }
        set {
            launchAtLoginError = nil
            var failure: (any Error)?
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                failure = error
            }
            refreshLaunchAtLogin(failure: failure)
        }
    }

    var launchAtLoginNeedsApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    func refreshLaunchAtLogin(failure: (any Error)? = nil) {
        let status = SMAppService.mainApp.status
        launchAtLoginEnabled = status == .enabled
        if status == .requiresApproval {
            launchAtLoginError = "Allow Dictate in System Settings › General › Login Items."
        } else if let failure {
            let path = Bundle.main.bundleURL.path
            let inApplications = path.hasPrefix("/Applications/")
                || path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path + "/")
            launchAtLoginError = inApplications
                ? "Couldn’t change Open at login: \(failure.localizedDescription)"
                : "Move Dictate to the Applications folder to open it at login."
        } else if status == .enabled {
            launchAtLoginError = nil
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func refreshSystemState() {
        availableInputs = AudioRecorder.availableInputDevices()
        refreshAccessibilityStatus()
        availablePromptProviders = Set(PromptProvider.allCases.filter { $0.executable != nil })
        if dictationState == .microphonePermission && isMicrophoneAuthorized() {
            dictationState = .idle
        }
        refreshLaunchAtLogin()
        if autoPaste && !hasAutoPastePermission && accessibilityPollTask == nil {
            watchAccessibility(every: .seconds(5), attempts: 24)
        }
        onMenuBarNeedsUpdate?()
    }

    /// Cheap re-check of the Accessibility and event-posting permissions.
    func refreshAccessibilityStatus() {
        let granted = TextInjector.isAccessibilityGranted
        let canPaste = TextInjector.canAutoPaste
        if isAccessibilityGranted != granted { isAccessibilityGranted = granted }
        if hasAutoPastePermission != canPaste { hasAutoPastePermission = canPaste }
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

    /// The pill's "Allow microphone" action: ask macOS if it hasn't asked yet, otherwise open Settings.
    func fixMicrophonePermission() {
        if AudioRecorder.microphoneAuthorization == .notDetermined {
            requestMicrophonePermission()
        } else {
            openMicrophoneSettings()
        }
    }

    func dismissMicrophonePrompt() {
        guard dictationState == .microphonePermission else { return }
        dictationState = .idle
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
        watchAccessibility(every: .seconds(1), attempts: 30)
    }

    /// Opens Privacy & Security › Accessibility and watches for the switch to turn on.
    func openAccessibilitySettings() {
        TextInjector.openAccessibilitySettings()
        watchAccessibility(every: .seconds(1), attempts: 60)
    }

    private func watchAccessibility(every interval: Duration, attempts: Int) {
        accessibilityPollTask?.cancel()
        accessibilityPollTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.accessibilityPollTask = nil } }
            for _ in 0..<attempts {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                refreshAccessibilityStatus()
                if isAccessibilityGranted && hasAutoPastePermission {
                    onMenuBarNeedsUpdate?()
                    return
                }
            }
        }
    }
}
