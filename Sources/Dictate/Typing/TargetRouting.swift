import AppKit
import ApplicationServices
import Foundation

struct DictationTarget: Equatable {
    let pid: pid_t
    let appName: String
    let bundleIdentifier: String?
    let fieldLabel: String?
    let element: AXUIElement?
    let isTerminal: Bool

    var hasField: Bool { element != nil || isTerminal }

    static func == (lhs: DictationTarget, rhs: DictationTarget) -> Bool {
        lhs.pid == rhs.pid &&
        lhs.appName == rhs.appName &&
        lhs.bundleIdentifier == rhs.bundleIdentifier &&
        lhs.fieldLabel == rhs.fieldLabel &&
        lhs.isTerminal == rhs.isTerminal &&
        sameElement(lhs.element, rhs.element)
    }

    static func sameElement(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (lhs?, rhs?): return CFEqual(lhs, rhs)
        default: return false
        }
    }

    @MainActor
    static func from(
        application: NSRunningApplication,
        element: AXUIElement? = nil
    ) -> DictationTarget {
        let pid = application.processIdentifier
        let name = application.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let appName = (name?.isEmpty == false ? name! : "App")
        let isTerminal = InputFieldResolver.isDirectKeyboardApp(bundleIdentifier: application.bundleIdentifier)
        let resolvedElement: AXUIElement? = {
            if let element { return element }
            if let focused = LiveTyper.focusedElement(in: pid),
               InputFieldResolver.isAlreadyTextInput(focused),
               !InputFieldResolver.isSecureElement(focused) {
                return focused
            }
            return nil
        }()
        let label = resolvedElement.flatMap { InputFieldResolver.fieldLabel(for: $0) }
        return DictationTarget(
            pid: pid,
            appName: appName,
            bundleIdentifier: application.bundleIdentifier,
            fieldLabel: label,
            element: resolvedElement,
            isTerminal: isTerminal
        )
    }
}

struct ObservedFocus: Equatable, Sendable {
    let pid: pid_t
    let appName: String
    let bundleIdentifier: String?
    let hasTextInput: Bool
    let isSecureInput: Bool
    let isAddressBar: Bool
    let isTerminal: Bool
    let fieldLabel: String?
    let sameAsCurrentField: Bool
    let isInitialAppActivation: Bool
    let userInteractedRecently: Bool

    init(
        pid: pid_t,
        appName: String,
        bundleIdentifier: String?,
        hasTextInput: Bool,
        isSecureInput: Bool,
        isAddressBar: Bool,
        isTerminal: Bool,
        fieldLabel: String?,
        sameAsCurrentField: Bool,
        isInitialAppActivation: Bool,
        userInteractedRecently: Bool = true
    ) {
        self.pid = pid
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.hasTextInput = hasTextInput
        self.isSecureInput = isSecureInput
        self.isAddressBar = isAddressBar
        self.isTerminal = isTerminal
        self.fieldLabel = fieldLabel
        self.sameAsCurrentField = sameAsCurrentField
        self.isInitialAppActivation = isInitialAppActivation
        self.userInteractedRecently = userInteractedRecently
    }
}

enum TargetRoutingAction: Equatable, Sendable {
    case keepCurrent(frontmostMatchesTarget: Bool)
    case handoffToFocusedField
    case attachToFocusedField
}

enum TargetRoutingPolicy {
    static func evaluate(
        currentTargetPID: pid_t?,
        currentTargetHasField: Bool,
        isLocked: Bool,
        observed: ObservedFocus
    ) -> TargetRoutingAction {
        let sameApp = (currentTargetPID == observed.pid)

        if isLocked, currentTargetPID != nil {
            return .keepCurrent(frontmostMatchesTarget: sameApp)
        }

        if observed.isSecureInput {
            return .keepCurrent(frontmostMatchesTarget: sameApp)
        }

        if sameApp && observed.sameAsCurrentField && currentTargetHasField {
            return .keepCurrent(frontmostMatchesTarget: true)
        }

        if observed.hasTextInput {
            if sameApp && currentTargetHasField && !observed.userInteractedRecently {
                return .keepCurrent(frontmostMatchesTarget: true)
            }
            if !sameApp && currentTargetHasField && observed.isAddressBar && observed.isInitialAppActivation {
                return .keepCurrent(frontmostMatchesTarget: false)
            }
            if currentTargetPID == nil || !currentTargetHasField {
                return .attachToFocusedField
            }
            return .handoffToFocusedField
        }

        return .keepCurrent(frontmostMatchesTarget: sameApp)
    }
}

@MainActor
struct FocusChangeEvent {
    let application: NSRunningApplication
    let focusedElement: AXUIElement?
    let hasTextInput: Bool
    let isSecureInput: Bool
    let isAddressBar: Bool
    let isTerminal: Bool
    let fieldLabel: String?
    let isInitialAppActivation: Bool
    let userInteractedRecently: Bool

    init(
        application: NSRunningApplication,
        focusedElement: AXUIElement?,
        hasTextInput: Bool,
        isSecureInput: Bool,
        isAddressBar: Bool,
        isTerminal: Bool,
        fieldLabel: String?,
        isInitialAppActivation: Bool,
        userInteractedRecently: Bool = true
    ) {
        self.application = application
        self.focusedElement = focusedElement
        self.hasTextInput = hasTextInput
        self.isSecureInput = isSecureInput
        self.isAddressBar = isAddressBar
        self.isTerminal = isTerminal
        self.fieldLabel = fieldLabel
        self.isInitialAppActivation = isInitialAppActivation
        self.userInteractedRecently = userInteractedRecently
    }

    func observed(sameAsCurrentField: Bool) -> ObservedFocus {
        let name = application.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ObservedFocus(
            pid: application.processIdentifier,
            appName: (name?.isEmpty == false ? name! : "App"),
            bundleIdentifier: application.bundleIdentifier,
            hasTextInput: hasTextInput,
            isSecureInput: isSecureInput,
            isAddressBar: isAddressBar,
            isTerminal: isTerminal,
            fieldLabel: fieldLabel,
            sameAsCurrentField: sameAsCurrentField,
            isInitialAppActivation: isInitialAppActivation,
            userInteractedRecently: userInteractedRecently
        )
    }
}

@MainActor
final class FocusTracker {
    private let pollInterval: Duration = .milliseconds(600)
    private nonisolated(unsafe) var activationObserver: NSObjectProtocol?
    private nonisolated(unsafe) var axObserver: AXObserver?
    private var observedPID: pid_t?
    private var pollTask: Task<Void, Never>?
    private var handler: ((FocusChangeEvent) -> Void)?
    private var lastPID: pid_t?
    private var lastElement: AXUIElement?
    private var lastHadTextInput = false
    private var startedAt: ContinuousClock.Instant?

    deinit {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        if let axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(axObserver), .commonModes)
        }
    }

    func start(initialPID: pid_t?, initialElement: AXUIElement?, onChange: @escaping (FocusChangeEvent) -> Void) {
        stop()
        handler = onChange
        lastPID = initialPID
        lastElement = initialElement
        lastHadTextInput = initialElement != nil
        startedAt = .now

        if let pid = initialPID ?? TextInjector.frontmostExternalApplication?.processIdentifier {
            InputFieldResolver.enableAccessibility(
                for: pid, bundleIdentifier: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            )
            attachAXObserver(for: pid)
        }

        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sample(force: true)
            }
        }

        let interval = pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                self.sample(force: false)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        detachAXObserver()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        handler = nil
        lastPID = nil
        lastElement = nil
        lastHadTextInput = false
        startedAt = nil
    }

    private func attachAXObserver(for pid: pid_t) {
        guard observedPID != pid else { return }
        detachAXObserver()
        guard TextInjector.isAccessibilityGranted else { return }

        var observer: AXObserver?
        let status = AXObserverCreate(pid, { _, _, _, refcon in
            guard let refcon else { return }
            let tracker = Unmanaged<FocusTracker>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated {
                tracker.sample(force: false)
            }
        }, &observer)
        guard status == .success, let observer else { return }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let added = AXObserverAddNotification(
            observer,
            appElement,
            kAXFocusedUIElementChangedNotification as CFString,
            refcon
        )
        guard added == .success || added == .notificationAlreadyRegistered else { return }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        axObserver = observer
        observedPID = pid
    }

    private func detachAXObserver() {
        if let axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(axObserver), .commonModes)
            self.axObserver = nil
        }
        observedPID = nil
    }

    private func sample(force: Bool) {
        guard let handler,
              let frontmost = TextInjector.frontmostExternalApplication else { return }
        let pid = frontmost.processIdentifier
        let appChanged = (pid != lastPID)
        if appChanged || observedPID != pid {
            InputFieldResolver.enableAccessibility(for: pid, bundleIdentifier: frontmost.bundleIdentifier)
            attachAXObserver(for: pid)
        }

        let focused = TextInjector.isAccessibilityGranted ? LiveTyper.focusedElement(in: pid) : nil
        if !force, !appChanged, DictationTarget.sameElement(focused, lastElement) { return }
        let isSecure = focused.map(InputFieldResolver.isSecureElement) ?? false
        let hasTextInput = focused.map { InputFieldResolver.isAlreadyTextInput($0) && !isSecure } ?? false
        let elementChanged = !InputFieldResolver.isSameLogicalField(focused, lastElement)

        guard force || appChanged || elementChanged || hasTextInput != lastHadTextInput else { return }

        lastPID = pid
        lastElement = focused
        lastHadTextInput = hasTextInput

        let isAddressBar = focused.map(InputFieldResolver.isAddressBarElement) ?? false
        let isTerminal = InputFieldResolver.isDirectKeyboardApp(bundleIdentifier: frontmost.bundleIdentifier)
        let label = hasTextInput ? focused.flatMap(InputFieldResolver.fieldLabel) : nil

        let elapsedSinceStart: Double = startedAt.map { start in
            let d = start.duration(to: .now)
            return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        } ?? 0
        let maxInteractionAge = min(1.5, max(0, elapsedSinceStart - 0.35))
        let sinceClick = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDown)
        let sinceKey = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
        let userInteractedRecently = maxInteractionAge > 0 && (sinceClick < maxInteractionAge || sinceKey < maxInteractionAge)

        handler(FocusChangeEvent(
            application: frontmost,
            focusedElement: focused,
            hasTextInput: hasTextInput,
            isSecureInput: isSecure,
            isAddressBar: isAddressBar,
            isTerminal: isTerminal,
            fieldLabel: label,
            isInitialAppActivation: appChanged,
            userInteractedRecently: userInteractedRecently
        ))
    }
}
