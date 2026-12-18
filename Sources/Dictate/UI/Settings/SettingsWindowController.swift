import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController {
    private let appState: AppState
    private let navigation = SettingsNavigationState()
    private var window: NSWindow?

    init(appState: AppState) {
        self.appState = appState
    }

    func open(tab: SettingsTab?) {
        if let tab {
            navigation.selectedTab = tab
        }
        let win = ensureWindow()
        if !win.isVisible {
            win.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window { return existing }

        let hosting = NSHostingController(
            rootView: SettingsWindowView(appState: appState, navigation: navigation)
        )
        let created = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 680, height: 500),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.contentViewController = hosting
        created.appearance = NSAppearance(named: .darkAqua)
        created.title = "Dictate Settings"
        created.titleVisibility = .hidden
        created.titlebarAppearsTransparent = true
        created.isMovableByWindowBackground = true
        created.isOpaque = false
        created.backgroundColor = .black
        created.isReleasedWhenClosed = false
        created.setFrameAutosaveName("DictateSettingsWindow")
        window = created
        return created
    }
}
