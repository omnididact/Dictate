import AppKit
import SwiftUI

@Observable @MainActor
final class PillPresentation {
    var state: DictationState?
    var offset: CGSize = .zero
    var size = CGSize(width: 48, height: 14)
    var expanded = false
    @ObservationIgnored var onTooltipHover: ((String, CGFloat) -> Void)?
    @ObservationIgnored var onTooltipDismiss: (() -> Void)?
}

final class FloatingHUDPanel: NSPanel {
    var onDoubleClick: ((NSEvent) -> Bool)?
    var onScroll: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, event.clickCount == 2, onDoubleClick?(event) == true { return }
        if event.type == .scrollWheel, onScroll?(event) == true { return }
        super.sendEvent(event)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FloatingPanelController: NSObject, NSWindowDelegate {
    private let panel: FloatingHUDPanel
    private let appState: AppState
    private let presentation = PillPresentation()
    private let hosting: NSHostingView<PillView>
    private let tooltip = PillTooltipController()
    private var manualExpand: Bool?
    private var lastPromptRecording = false
    private var progressTask: Task<Void, Never>?
    private var transitionID = 0
    private let legacyPositionKey = "dictate.pillCenter"
    private let positionKey = "dictate.pillCenterFraction"
    /// Where the user dragged the pill, relative to the visible frame of whichever screen it is on.
    private var preferredFraction: CGPoint?
    private var followScreen: NSScreen?
    private var screenNeedsRefresh = true
    private var automaticFrame: CGRect = .zero
    private var moveTask: Task<Void, Never>?
    private var userDraggedDuringSession = false
    private var isAnimatingFrame = false
    private var cachedAvoidTarget: DictationTarget?
    private var cachedAvoidRect: CGRect?
    private var sessionAnchorFrame: CGRect?
    private nonisolated(unsafe) var screenObserver: NSObjectProtocol?
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    init(appState: AppState) {
        self.appState = appState
        hosting = NSHostingView(rootView: PillView(appState: appState, presentation: presentation))
        if let saved = UserDefaults.standard.string(forKey: positionKey) {
            preferredFraction = NSPointFromString(saved)
        } else if let legacy = UserDefaults.standard.string(forKey: legacyPositionKey) {
            let point = NSPointFromString(legacy)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
                let fraction = PillLayout.fraction(of: point, in: screen.visibleFrame)
                preferredFraction = fraction
                UserDefaults.standard.set(NSStringFromPoint(fraction), forKey: positionKey)
            }
            UserDefaults.standard.removeObject(forKey: legacyPositionKey)
        }
        panel = FloatingHUDPanel(
            contentRect: CGRect(origin: .zero, size: PillLayout.size(for: .idle)),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        super.init()

        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        hosting.sizingOptions = []
        hosting.frame = CGRect(origin: .zero, size: PillLayout.hostedCanvas)
        let container = NSView(frame: hosting.frame)
        container.clipsToBounds = true
        container.addSubview(hosting)
        panel.contentView = container
        panel.delegate = self
        panel.onDoubleClick = { [weak self] event in
            guard let self, !self.appState.history.isEmpty,
                  self.appState.dictationState.isReview == false
            else { return false }
            let margin = PillLayout.glowMargin
            let localX = event.locationInWindow.x - margin
            let localY = event.locationInWindow.y - margin
            let visualW = self.panel.frame.width - margin * 2
            let visualH = self.panel.frame.height - margin * 2
            guard localY > visualH - PillLayout.bar.height,
                  localY <= visualH,
                  abs(localX - visualW / 2) < visualW / 2 - 42
            else { return false }
            self.appState.copyLatest()
            return true
        }
        panel.onScroll = { [weak self] event in
            guard let self, self.appState.dictationState == .listening, event.momentumPhase.isEmpty,
                  abs(event.scrollingDeltaY) > 0.1 else { return false }
            let margin = PillLayout.glowMargin
            let localY = event.locationInWindow.y - margin
            let visualH = self.panel.frame.height - margin * 2
            if self.isTranscriptExpanded && localY < visualH - 40 { return false }
            self.setExpanded(event.scrollingDeltaY > 0)
            return true
        }
        appState.onCollapseTranscript = { [weak self] in self?.setExpanded(false) }
        appState.onToggleTranscriptExpanded = { [weak self] in
            guard let self else { return }
            self.setExpanded(!self.isTranscriptExpanded)
        }
        presentation.onTooltipHover = { [weak self] text, midX in
            guard let self, self.panel.isVisible else { return }
            let screen = self.panel.screen ?? NSScreen.main ?? NSScreen.screens.first
            guard let visible = screen?.visibleFrame else { return }
            self.tooltip.schedule(text: text, anchorXInPill: midX, pillFrame: self.visualPanelFrame, screenVisible: visible)
        }
        presentation.onTooltipDismiss = { [weak self] in
            self?.tooltip.hide()
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.screenNeedsRefresh = true
                self?.updateVisibility()
            }
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            let obs = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.frontmostAppChanged() }
            }
            workspaceObservers.append(obs)
        }
        updateVisibility()
    }

    private var visualPanelFrame: CGRect {
        panel.frame.insetBy(dx: PillLayout.glowMargin, dy: PillLayout.glowMargin)
    }

    private func frontmostAppChanged() {
        appState.refreshAccessibilityStatus()
        screenNeedsRefresh = true
        keepInForegroundIfVisible()
        if appState.dictationState == .idle { updateVisibility() }
    }

    /// The screen showing the frontmost window of `pid`, read from the window server
    /// (no Accessibility round trip, so an unresponsive app can't stall the pill).
    private static func screenOfFrontWindow(pid: pid_t?) -> NSScreen? {
        guard let pid,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let info = list.first(where: { info in
                  (info[kCGWindowOwnerPID as String] as? pid_t) == pid && ((info[kCGWindowLayer as String] as? Int) ?? 0) == 0
              }),
              let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsInfo as CFDictionary)
        else { return nil }
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height ?? 0
        let mid = CGPoint(x: bounds.midX, y: primaryHeight - bounds.midY)
        return NSScreen.screens.first { $0.frame.contains(mid) }
    }

    private func resolveFollowScreen(for state: DictationState?) -> NSScreen? {
        let stale = followScreen.map { screen in !NSScreen.screens.contains { $0 == screen } } ?? true
        let startingSession = state == .listening && presentation.state != .listening
        if stale || startingSession || !panel.isVisible || (state == .idle && screenNeedsRefresh) {
            let pid = appState.activeTarget?.pid ?? TextInjector.frontmostExternalApplication?.processIdentifier
            followScreen = Self.screenOfFrontWindow(pid: pid) ?? NSScreen.main ?? NSScreen.screens.first
            screenNeedsRefresh = false
        }
        return followScreen
    }

    private func announce(_ state: DictationState?) {
        guard let state else { return }
        switch state {
        case .listening:
            AccessibilityAnnouncer.announce(appState.isMicrophoneMuted ? "Listening, muted" : "Listening")
        case .transcribing:
            AccessibilityAnnouncer.announce("Transcribing")
        case .microphonePermission:
            AccessibilityAnnouncer.announce("Dictate needs microphone access")
        case .enhancing(let name):
            AccessibilityAnnouncer.announce("Enhancing with \(name)")
        case .promptReview:
            AccessibilityAnnouncer.announce("Prompt ready to review")
        case .idle, .completed, .error:
            break
        }
    }

    private func keepInForegroundIfVisible() {
        guard panel.isVisible else { return }
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.orderFrontRegardless()
    }

    private var isTranscriptExpanded: Bool {
        PillLayout.shouldShowLiveTranscriptDrawer(
            state: appState.dictationState,
            manualExpand: manualExpand,
            promptRecording: appState.promptRecording,
            showEnhanceStreamInPill: appState.showEnhanceStreamInPill
        )
    }

    private func setExpanded(_ value: Bool) {
        guard isTranscriptExpanded != value else { return }
        manualExpand = value
        updateVisibility()
    }

    func resetPosition() {
        moveTask?.cancel()
        preferredFraction = nil
        UserDefaults.standard.removeObject(forKey: positionKey)
        updateVisibility()
    }

    @objc func updateVisibility() {
        let state = appState.dictationState
        progressTask?.cancel()
        if state == .transcribing, presentation.state == .listening || presentation.state?.isReview == true {
            progressTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let self, appState.dictationState == .transcribing else { return }
                present(.transcribing)
            }
            return
        }
        let visible = PillLayout.isVisible(state: state, autoHide: appState.autoHidePillWhenIdle)
        present(visible ? state : nil)
    }

    private func present(_ state: DictationState?) {
        guard state != nil || panel.isVisible else { return }
        if state == nil || state == .idle {
            sessionAnchorFrame = nil
        }
        let isFollowUpState: Bool = {
            switch state {
            case .transcribing, .enhancing, .promptReview, .completed: true
            default: false
            }
        }()
        let anchorForFollowUp: CGRect? = isFollowUpState
            ? (sessionAnchorFrame ?? (panel.isVisible ? visualPanelFrame : nil))
            : nil

        let anchorScreen = anchorForFollowUp.flatMap { anchor in
            NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) }
        }
        let currentScreen = anchorScreen == nil ? resolveFollowScreen(for: state) : nil
        guard let screen = anchorScreen ?? currentScreen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let center = preferredFraction.map { PillLayout.center(fromFraction: $0, in: visible) }
        if state != .listening {
            manualExpand = nil
            lastPromptRecording = false
            userDraggedDuringSession = false
            cachedAvoidTarget = nil
            cachedAvoidRect = nil
        } else if appState.promptRecording != lastPromptRecording {
            manualExpand = nil
            lastPromptRecording = appState.promptRecording
        }
        let isExpanded = PillLayout.shouldShowLiveTranscriptDrawer(
            state: state,
            manualExpand: manualExpand,
            promptRecording: appState.promptRecording,
            showEnhanceStreamInPill: appState.showEnhanceStreamInPill
        )
        if appState.pillTranscriptExpanded != isExpanded { appState.pillTranscriptExpanded = isExpanded }
        let size: CGSize
        if state == .listening {
            let compact = !appState.isEditingSelection
            size = PillLayout.listeningSize(
                characters: 0,
                expanded: isExpanded,
                compactStream: compact,
                caption: compact && appState.dictionaryVoiceTarget == nil
            )
        } else if case .completed(_, let pasted) = state {
            if appState.shouldEvaporateCompletion(pasted: pasted) {
                size = CGSize(width: 296, height: PillLayout.bar.height)
            } else {
                size = PillLayout.completedSize(appState.completionFeedback(pasted: pasted))
            }
        } else if state == .idle, PillLayout.idleIsWide(appState.modelStatus) {
            size = CGSize(width: PillLayout.idleWideWidth, height: PillLayout.bar.height)
        } else {
            size = PillLayout.size(for: state ?? .idle)
        }

        let avoidRect: CGRect? = {
            guard state == .listening, !userDraggedDuringSession, !appState.isTargetInBackground,
                  let activeTarget = appState.activeTarget, let element = activeTarget.element else {
                cachedAvoidTarget = nil
                cachedAvoidRect = nil
                return nil
            }
            if cachedAvoidTarget != activeTarget {
                cachedAvoidTarget = activeTarget
                cachedAvoidRect = InputFieldResolver.avoidanceRect(for: element, in: activeTarget.pid)
            }
            return cachedAvoidRect
        }()

        let target: CGRect
        if let anchor = anchorForFollowUp {
            target = PillLayout.anchoredFrame(size: size, to: anchor, in: visible)
        } else {
            target = PillLayout.frame(size: size, in: visible, center: center, avoiding: avoidRect)
        }
        if state == .listening {
            sessionAnchorFrame = target
        }
        let canvasAnchorCenter = anchorForFollowUp.map { CGPoint(x: $0.midX, y: $0.midY) } ?? center
        let baseCanvas = PillLayout.frame(size: PillLayout.canvas, in: visible, center: canvasAnchorCenter)
        let canvas = baseCanvas.contains(target)
            ? baseCanvas
            : PillLayout.frame(size: PillLayout.canvas, in: visible, center: CGPoint(x: target.midX, y: target.midY))

        let offset = CGSize(width: target.midX - canvas.midX, height: canvas.midY - target.midY)
        if presentation.state != state {
            appState.pillHovered = false
            announce(state)
        }
        let changed = presentation.state != state || presentation.size != size || presentation.expanded != isExpanded
        let currentVisual = visualPanelFrame
        let positionShifted = panel.isVisible && (abs(currentVisual.midX - target.midX) > 2 || abs(currentVisual.midY - target.midY) > 2)
        if !changed && automaticFrame == target && currentVisual == target && presentation.offset == offset { return }
        if changed || positionShifted || state == nil {
            tooltip.hide()
        }
        transitionID += 1
        let id = transitionID
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let animated = (changed || positionShifted) && !reduceMotion

        if !panel.isVisible {
            guard let state else { return }
            presentation.state = state
            presentation.expanded = isExpanded
            presentation.size = size
            presentation.offset = offset
            setWindowFrame(target, canvas: canvas, animated: false)
            if !reduceMotion {
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.16
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 1
                }
            } else {
                panel.alphaValue = 1
                panel.orderFrontRegardless()
            }
            return
        }

        if state == nil {
            appState.pillHovered = false
            if !reduceMotion {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.14
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    panel.animator().alphaValue = 0
                } completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.transitionID == id else { return }
                        self.panel.orderOut(nil)
                        self.panel.alphaValue = 1
                        self.presentation.state = nil
                        self.presentation.expanded = false
                        self.presentation.size = CGSize(width: 48, height: 14)
                    }
                }
            } else {
                panel.orderOut(nil)
                presentation.state = nil
                presentation.expanded = false
                presentation.size = CGSize(width: 48, height: 14)
            }
            return
        }

        let isCleanEvaporation: Bool = {
            if case .completed(_, let pasted) = state, appState.shouldEvaporateCompletion(pasted: pasted) { return true }
            return false
        }()

        if isCleanEvaporation {
            presentation.state = state
            presentation.expanded = false
            presentation.size = size
            presentation.offset = offset
            setWindowFrame(target, canvas: canvas, animated: false)
            panel.orderFrontRegardless()
            return
        }

        let shiftedCanvas = !baseCanvas.contains(target) || !canvas.contains(currentVisual)
        if shiftedCanvas {
            presentation.state = state
            presentation.expanded = isExpanded
            presentation.size = size
            presentation.offset = offset
            setWindowFrame(target, canvas: canvas, animated: animated)
            panel.orderFrontRegardless()
            return
        }

        if animated {
            let union = currentVisual.union(target)
            let stage = union.intersection(canvas)
            setWindowFrame(stage.isEmpty ? canvas : stage, canvas: canvas)
        }
        withAnimation(animated ? .smooth(duration: 0.22) : nil, completionCriteria: .removed) {
            presentation.state = state
            presentation.expanded = isExpanded
            presentation.size = size
            presentation.offset = offset
        } completion: { [weak self] in
            guard let self, transitionID == id else { return }
            setWindowFrame(target, canvas: canvas)
            panel.orderFrontRegardless()
        }
    }

    private func setWindowFrame(_ visualFrame: CGRect, canvas: CGRect, animated: Bool = false) {
        automaticFrame = visualFrame
        let m = PillLayout.glowMargin
        let expandedFrame = visualFrame.insetBy(dx: -m, dy: -m)
        let expandedCanvas = canvas.insetBy(dx: -m, dy: -m)
        hosting.setFrameOrigin(CGPoint(x: expandedCanvas.minX - expandedFrame.minX, y: expandedCanvas.minY - expandedFrame.minY))
        guard panel.frame != expandedFrame else { return }
        if animated {
            isAnimatingFrame = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(expandedFrame, display: true)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    self?.isAnimatingFrame = false
                }
            }
        } else {
            panel.setFrame(expandedFrame, display: true)
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard !isAnimatingFrame else { return }
        tooltip.hide()
        let frame = visualPanelFrame
        guard frame != automaticFrame, panel.isVisible else { return }
        if appState.dictationState == .listening {
            userDraggedDuringSession = true
            sessionAnchorFrame = frame
        } else if appState.dictationState != .idle {
            sessionAnchorFrame = frame
        }
        transitionID += 1
        guard let screen = panel.screen else { return }
        let visible = screen.visibleFrame
        preferredFraction = PillLayout.fraction(of: PillLayout.snappedCenter(frame: frame, visible: visible), in: visible)
        followScreen = screen
        moveTask?.cancel()
        moveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, let preferredFraction else { return }
            UserDefaults.standard.set(NSStringFromPoint(preferredFraction), forKey: positionKey)
            updateVisibility()
        }
    }
}
