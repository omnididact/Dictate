import AppKit
import Sparkle
import SwiftUI

@main
struct DictateMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var settingsWindow: SettingsWindowController?
    private var onboardingWindow: OnboardingWindowController?
    private var floatingPanel: FloatingPanelController?
    private var appState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        LegacyDefaultsMigration.runIfNeeded()
        InputFieldResolver.configureMessagingTimeout()
        _ = Updates.controller
        Updates.reminder.activate()

        let state = AppState()
        self.appState = state

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = DictateBrand.mark
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Dictate"
        }
        self.statusItem = item

        let settings = SettingsWindowController(appState: state)
        self.settingsWindow = settings

        let pop = NSPopover()
        pop.appearance = NSAppearance(named: .darkAqua)
        pop.behavior = .transient
        pop.animates = true
        let menuHost = NSHostingController(
            rootView: MenuBarPopoverView(
                appState: state,
                onOpenSettings: { [weak self] tab in
                    self?.openSettings(tab: tab)
                },
                onClose: { [weak self] in
                    self?.popover?.performClose(nil)
                }
            )
        )
        menuHost.sizingOptions = .preferredContentSize
        pop.contentViewController = menuHost
        self.popover = pop

        let panel = FloatingPanelController(appState: state)
        self.floatingPanel = panel

        state.onOpenSettings = { [weak self] tab in
            self?.openSettings(tab: tab)
        }
        state.onClosePopover = { [weak self] in self?.popover?.performClose(nil) }
        state.onResetPillPosition = { [weak panel] in panel?.resetPosition() }
        state.onPillVisibilityNeedsUpdate = { [weak self] in
            self?.floatingPanel?.updateVisibility()
        }
        state.onMenuBarNeedsUpdate = { [weak self] in
            self?.updateStatusItemAppearance()
        }
        Updates.reminder.onChange = { [weak self] in
            self?.updateStatusItemAppearance()
        }
        updateStatusItemAppearance()

        let onboarding = OnboardingWindowController(appState: state)
        self.onboardingWindow = onboarding
        onboarding.openIfNeeded()
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Dictate", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        appState?.refreshSystemState()
    }

    func applicationWillTerminate(_ notification: Notification) {
        PromptWorker.terminateAllSubprocesses()
        HistoryWriter.shared.flush()
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button, let state = appState else { return }
        let updateVersion = Updates.reminder.availableVersion
        let image = updateVersion == nil ? DictateBrand.mark : DictateBrand.markWithBadge
        if button.image !== image { button.image = image }
        switch state.dictationState {
        case .listening:
            if state.isMicrophoneMuted {
                button.contentTintColor = .systemOrange
                button.toolTip = "Dictate — Muted"
            } else {
                button.contentTintColor = state.promptRecording ? NSColor(DictateTheme.prompt) : .systemRed
                button.toolTip = state.promptRecording ? "Dictate — Recording prompt" : "Dictate — Listening"
            }
        case .transcribing:
            button.contentTintColor = NSColor(DictateTheme.processing)
            button.toolTip = state.modelStatus == .loading ? "Dictate — Waking model…" : "Dictate — Transcribing…"
        case .enhancing(let name):
            button.contentTintColor = NSColor(DictateTheme.prompt)
            button.toolTip = "Dictate — Enhancing with \(name)…"
        case .error(let message):
            button.contentTintColor = .systemRed
            button.toolTip = "Dictate — \(message)"
        case .microphonePermission:
            button.contentTintColor = .systemOrange
            button.toolTip = "Dictate — Allow microphone access"
        case .idle, .completed, .promptReview:
            button.contentTintColor = nil
            button.toolTip = updateVersion.map { "Dictate — Update \($0) available" } ?? "Dictate"
        }
    }

    @objc private func statusItemClicked(_ sender: AnyObject?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover(sender)
        }
    }

    private func showContextMenu() {
        guard let statusItem, let button = statusItem.button, let state = appState else { return }
        if popover?.isShown == true { popover?.performClose(nil) }
        state.rememberApplicationBeforePopover()

        let menu = NSMenu()
        let isListening = state.dictationState == .listening
        let toggleItem = NSMenuItem(
            title: isListening ? "Stop Dictation" : "Start Dictation",
            action: #selector(menuToggleRecording),
            keyEquivalent: ""
        )
        toggleItem.target = self
        toggleItem.isEnabled = state.dictationState != .transcribing && !state.promptActive
        menu.addItem(toggleItem)

        let clipItem = NSMenuItem(
            title: "Enhance Clipboard…",
            action: #selector(menuEnhanceClipboard),
            keyEquivalent: ""
        )
        clipItem.target = self
        clipItem.isEnabled = state.canOpenPrompt
        menu.addItem(clipItem)

        menu.addItem(.separator())

        let modeItem = NSMenuItem(title: "Output Mode", action: nil, keyEquivalent: "")
        let modeMenu = NSMenu()
        for mode in DictationOutputMode.allCases {
            let item = NSMenuItem(title: mode.label, action: #selector(menuSelectOutputMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (state.outputMode == mode) ? .on : .off
            modeMenu.addItem(item)
        }
        modeItem.submenu = modeMenu
        menu.addItem(modeItem)

        let micItem = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
        let micMenu = NSMenu()
        let defaultMic = NSMenuItem(title: "System Default", action: #selector(menuSelectMic(_:)), keyEquivalent: "")
        defaultMic.target = self
        defaultMic.state = (state.selectedInputUID == nil) ? .on : .off
        micMenu.addItem(defaultMic)
        let inputs = AudioRecorder.availableInputDevices()
        if !inputs.isEmpty {
            micMenu.addItem(.separator())
            for dev in inputs {
                let item = NSMenuItem(title: dev.name, action: #selector(menuSelectMic(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = dev.uid
                item.state = (state.selectedInputUID == dev.uid) ? .on : .off
                micMenu.addItem(item)
            }
        }
        micItem.submenu = micMenu
        menu.addItem(micItem)

        let lockItem = NSMenuItem(title: "Lock Target by Default", action: #selector(menuToggleLockDefault), keyEquivalent: "")
        lockItem.target = self
        lockItem.state = state.lockTargetByDefault ? .on : .off
        menu.addItem(lockItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        openItem.target = self
        menu.addItem(openItem)

        let setupItem = NSMenuItem(title: "Set Up Dictate…", action: #selector(menuOpenOnboarding), keyEquivalent: "")
        setupItem.target = self
        menu.addItem(setupItem)

        let updateTitle = Updates.reminder.availableVersion.map { "Install Update \($0)…" } ?? "Check for Updates…"
        let updateItem = NSMenuItem(title: updateTitle, action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        updateItem.target = Updates.controller
        menu.addItem(updateItem)

        let resetItem = NSMenuItem(title: "Reset Pill Position", action: #selector(menuResetPill), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Dictate", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuToggleRecording() { appState?.toggleRecording() }
    @objc private func menuEnhanceClipboard() { appState?.previewClipboard() }
    @objc private func menuSelectOutputMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = DictationOutputMode(rawValue: raw) else { return }
        appState?.outputMode = mode
    }
    @objc private func menuSelectMic(_ sender: NSMenuItem) {
        appState?.selectedInputUID = sender.representedObject as? String
    }
    @objc private func menuToggleLockDefault() {
        appState?.lockTargetByDefault.toggle()
    }
    @objc private func menuOpenSettings() { openSettings(tab: .general) }
    @objc private func menuOpenOnboarding() { onboardingWindow?.open() }
    @objc private func menuResetPill() { floatingPanel?.resetPosition() }

    private func openSettings(tab: SettingsTab?) {
        if popover?.isShown == true {
            popover?.performClose(nil)
        }
        appState?.rememberApplicationBeforePopover()
        settingsWindow?.open(tab: tab)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let popover, let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            appState?.rememberApplicationBeforePopover()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
