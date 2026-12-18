import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let model: OnboardingModel
    private var window: NSWindow?

    init(appState: AppState) {
        model = OnboardingModel(appState: appState)
        super.init()
        model.onFinish = { [weak self] in self?.window?.close() }
    }

    func openIfNeeded() {
        model.refresh()
        if model.flow.checks.needsSetup { open() }
    }

    func open() {
        let win = ensureWindow()
        model.start()
        if !win.isVisible { win.center() }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.stop()
    }

    private func ensureWindow() -> NSWindow {
        if let window { return window }
        let created = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 680, height: 460),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.contentViewController = NSHostingController(rootView: OnboardingView(model: model))
        created.appearance = NSAppearance(named: .darkAqua)
        created.title = "Set Up Dictate"
        created.titleVisibility = .hidden
        created.titlebarAppearsTransparent = true
        created.isMovableByWindowBackground = true
        created.isOpaque = false
        created.backgroundColor = .black
        created.isReleasedWhenClosed = false
        created.delegate = self
        window = created
        return created
    }
}
