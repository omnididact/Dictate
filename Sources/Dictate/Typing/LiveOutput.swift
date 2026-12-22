import AppKit
import Observation

/// Where one recording's words go and what has landed: the target, the lock, the live typer, the text
/// earlier fields kept, the handoff between fields and the final delivery. A recording gets a new one,
/// so nothing can leak into the next.
@Observable
@MainActor
final class LiveOutput {
    /// Settings read at the moment they apply, since they can change mid-recording.
    struct Options {
        var autoPaste = false
        var typeWhileSpeaking = false
        var autoFocus = false
    }

    struct Environment {
        var options: @MainActor () -> Options = { Options() }
        var copy: (String) -> Void = { _ in }
        var paste: @MainActor (String, Bool, TextInjector.Destination?, TextSelectionSnapshot?, Bool) async
            -> TextInjector.Delivery = { _, _, _, _, _ in .copied }
        /// `nil` means the real field of that process.
        var access: @MainActor (pid_t) -> (any FieldAccess)? = { _ in nil }
        /// The target or buffering changed, so the pill may need to move or resize.
        var changed: @MainActor () -> Void = {}
    }

    struct Status {
        var target: DictationTarget?
        var isLocked = false
        var isInBackground = false
        /// The field stopped taking text, so new words are held until it does or until stop.
        var isBuffering = false
        var typing = LiveTypingStatus.noTarget
        /// Stopping now would only copy the text, not paste it into the target.
        var stopCopies = true
    }

    struct Delivered {
        let delivery: TextInjector.Delivery
        /// The process that received the text, for pressing Return.
        let pid: pid_t?
        /// The live typer, when it put the whole text in and can therefore undo it.
        let typer: LiveTyper?
    }

    /// Paused for a prompt draft: nothing reaches a field, though the target still follows focus.
    private(set) var isPaused: Bool

    /// Words go to fields as they're spoken; false for a dictionary alias, a spoken edit or a prompt paste.
    private let isDictation: Bool
    private let environment: Environment
    private var base: TextInjector.Destination?
    private var target: DictationTarget?
    private var isLocked = false
    private var isInBackground = false
    private var isStopped = false
    private var isBuffering = false
    private var typer: LiveTyper?
    /// What the current typer last reported.
    private var health: LiveTypingStatus?
    private var committed = ""
    /// The committed text that earlier fields already received.
    private var keptPrefix = ""
    @ObservationIgnored private var handoffTask: Task<Void, Never>?
    /// A focus change that arrived during a handoff, handled when it finishes.
    @ObservationIgnored private var pendingFocusEvent: FocusChangeEvent?
    /// Removes live text after a pause; typing waits for it.
    @ObservationIgnored private var revertTask: Task<Void, Never>?
    @ObservationIgnored private var resumeTask: Task<Void, Never>?

    init(
        destination: TextInjector.Destination? = nil,
        isDictation: Bool = false,
        paused: Bool = false,
        lock: Bool = false,
        environment: Environment = Environment()
    ) {
        base = destination
        self.isDictation = isDictation
        isPaused = paused
        self.environment = environment
        guard isDictation, let destination else { return }
        let options = environment.options()
        var element: AXUIElement?
        if !paused {
            let typer = makeTyper(pid: destination.application.processIdentifier, autoFocus: options.autoFocus)
            install(typer)
            if !destination.restoreFromDictate, options.autoPaste, options.autoFocus,
               case .focused(let focused) = typer.prepareFocus() {
                element = focused
            }
        }
        target = DictationTarget.from(application: destination.application, element: element)
        isLocked = lock
    }

    var status: Status {
        guard !isStopped else { return Status() }
        return Status(target: target, isLocked: isLocked, isInBackground: isInBackground,
                      isBuffering: isBuffering, typing: typing, stopCopies: stopCopies)
    }

    /// Mirrors the choice `deliver` and `TextInjector.focusAction` make.
    private var stopCopies: Bool {
        guard let destination else { return true }
        if isInBackground { return !destination.returnToTarget }
        // A password field with focus is never pasted into.
        return typer.map { $0.refusedSecureField && $0.typed.isEmpty } ?? false
    }

    private var typing: LiveTypingStatus {
        guard let typer, let target, target.pid == typer.pid else { return .noTarget }
        if isInBackground { return .stalled }
        return health ?? (target.hasField ? .typing : .noTarget)
    }

    /// Where the words belong now. Frozen once stopped.
    var destination: TextInjector.Destination? {
        guard let base, let target else { return base }
        return TextInjector.Destination(
            application: base.application,
            restoreFromDictate: base.restoreFromDictate,
            returnToTarget: isLocked || target.hasField,
            preferredElement: target.element ?? base.preferredElement
        )
    }

    private var canType: Bool {
        let options = environment.options()
        return isDictation && !isPaused && !isStopped && options.autoPaste && options.typeWhileSpeaking
    }

    // MARK: - Events

    /// The committed transcript changed. `allowShrink` is set for voice corrections.
    func commit(_ text: String, allowShrink: Bool = false) {
        committed = text
        // The handoff types the latest committed text itself when it finishes.
        guard canType, handoffTask == nil else { return }
        let segment = segment(of: text)
        guard !segment.isEmpty || allowShrink else { return }
        typer?.syncLive(segment, allowShrink: allowShrink)
        refreshHealth()
        if let target, target.element == nil, let attached = typer?.targetElement {
            self.target = DictationTarget(
                pid: target.pid,
                appName: target.appName,
                bundleIdentifier: target.bundleIdentifier,
                fieldLabel: InputFieldResolver.fieldLabel(for: attached),
                element: attached,
                isTerminal: target.isTerminal
            )
            environment.changed()
        }
    }

    func focusChanged(_ event: FocusChangeEvent) {
        guard isDictation, !isStopped else { return }
        guard handoffTask == nil else {
            // The tracker won't report this focus again, so handle it once the handoff finishes.
            pendingFocusEvent = event
            return
        }

        let sameField = InputFieldResolver.isSameLogicalField(event.focusedElement, target?.element)
        let observed = event.observed(sameAsCurrentField: sameField)

        switch TargetRoutingPolicy.evaluate(
            currentTargetPID: target?.pid,
            currentTargetHasField: target?.hasField ?? false,
            isLocked: isLocked,
            observed: observed
        ) {
        case .keepCurrent(let frontmostMatchesTarget):
            let wasInBackground = isInBackground
            let nowInBackground = target != nil && !frontmostMatchesTarget
            if isInBackground != nowInBackground {
                isInBackground = nowInBackground
                environment.changed()
            }
            if wasInBackground && !nowInBackground { typeCommitted() }

        case .attachToFocusedField:
            let pid = event.application.processIdentifier
            if !isPaused, let typer, typer.pid == pid, !typer.typed.isEmpty {
                // The typer has been typing at the keyboard focus in this app, which is this field:
                // name it as the target rather than starting over in a new typer.
                retarget(to: event, appName: observed.appName)
                if let element = event.focusedElement {
                    InputFieldResolver.rememberFocusedElement(element, in: pid)
                }
                environment.changed()
            } else {
                handOff(to: event, appName: observed.appName)
            }

        case .handoffToFocusedField:
            handOff(to: event, appName: observed.appName)
        }
        refreshHealth()
    }

    func toggleLock() {
        guard target != nil else { return }
        isLocked.toggle()
        environment.changed()
    }

    /// Prompt mode: takes the live text back out and stops typing.
    func pause() {
        isPaused = true
        guard let typer else { return }
        self.typer = nil
        guard !typer.typed.isEmpty else { return }
        let previous = revertTask
        revertTask = Task {
            await previous?.value
            _ = await typer.revertAsync(allowAppSwitch: false)
        }
    }

    /// Types the transcript into the same field again instead of silently switching to paste on stop.
    func resume() {
        isPaused = false
        guard typer == nil, base != nil, canType else { return }
        resumeTask = Task { @MainActor [weak self] in
            await self?.drain()
            guard let self, typer == nil, !isStopped, !isPaused, let destination else { return }
            let element = destination.preferredElement
            install(makeTyper(pid: destination.application.processIdentifier,
                              autoFocus: element == nil && environment.options().autoFocus,
                              element: element))
            typeCommitted()
            refreshHealth()
        }
    }

    /// Recording ended: the target and lock stay as they are, and later events are ignored.
    func stop() {
        isStopped = true
    }

    /// Takes the live text back out.
    func cancel() {
        isStopped = true
        handoffTask?.cancel()
        // A cancelled handoff never clears itself, and `drain` waits for it to be gone.
        handoffTask = nil
        guard let typer, !typer.typed.isEmpty, !typer.revertInBackgroundIfNative() else { return }
        Task { _ = await typer.revertAsync(allowAppSwitch: false) }
    }

    /// Waits for a handoff or a revert that is still running.
    func settle() async {
        await resumeTask?.value
        await drain()
    }

    /// Stopped with no transcript: removes what was typed.
    func revert() async {
        await settle()
        guard let typer, !typer.typed.isEmpty else { return }
        _ = await typer.revertAsync(allowAppSwitch: false)
    }

    /// Puts the final text where the recording's words belong, typing or pasting only what's missing.
    func deliver(
        _ text: String,
        allowShrink: Bool = false,
        selection: TextSelectionSnapshot? = nil,
        practice: Bool = false
    ) async -> Delivered {
        stop()
        await settle()
        let options = environment.options()
        let destination = destination
        let typer = typer
        let segment = segment(of: text)
        if options.autoPaste, let typer {
            await typer.ensureFocusBeforeFinalUpdate(activateApp: destination?.returnToTarget ?? false)
        }
        let delivery: TextInjector.Delivery
        var complete: LiveTyper?
        if practice {
            // Setup's practice step shows the text itself; don't overwrite the user's clipboard.
            delivery = .copied
        } else if segment.isEmpty, typer != nil, !allowShrink {
            delivery = .pasted
        } else if options.autoPaste, let typer,
                  await typer.updateAsync(
                      to: segment,
                      maxBackspaces: typer.finalBackspaceLimit(for: segment, allowShrink: allowShrink),
                      allowShrink: allowShrink
                  ) {
            delivery = .pasted
            complete = typer
        } else if options.autoPaste, let typer, typer.abandoned || !typer.typed.isEmpty {
            delivery = await deliverUntypedRemainder(of: segment, after: typer, destination: destination)
        } else if options.autoPaste, let typer, typer.refusedSecureField {
            // A password field still has focus: never paste dictation into it.
            environment.copy(segment)
            delivery = .copied
        } else {
            delivery = await environment.paste(segment, options.autoPaste, destination, selection, options.autoFocus)
        }
        return Delivered(delivery: delivery, pid: typer?.pid ?? destination?.application.processIdentifier,
                         typer: complete)
    }

    // MARK: - Typing

    /// Live typing got part of the text in but couldn't finish: paste only what it didn't type,
    /// so nothing is duplicated, and copy that part if pasting isn't possible.
    private func deliverUntypedRemainder(of text: String, after typer: LiveTyper,
                                         destination: TextInjector.Destination?) async -> TextInjector.Delivery {
        let remainder = typer.untypedRemainder(of: text)
        guard !remainder.isEmpty else { return .pasted }
        let result = await environment.paste(remainder, true, destination, nil, false)
        switch result {
        case .pasted, .needsAccessibility:
            return result
        default:
            environment.copy(remainder)
            return typer.typed.isEmpty ? result : .liveTypingStopped
        }
    }

    private func makeTyper(pid: pid_t, autoFocus: Bool, element: AXUIElement? = nil) -> LiveTyper {
        LiveTyper(pid: pid, autoFocus: autoFocus, preferredElement: element, access: environment.access(pid))
    }

    private func install(_ typer: LiveTyper) {
        typer.onStateChange = { [weak self] in self?.refreshHealth() }
        self.typer = typer
        health = nil
    }

    private func typeCommitted() {
        guard canType else { return }
        let segment = segment(of: committed)
        if !segment.isEmpty { typer?.syncLive(segment) }
    }

    private func refreshHealth() {
        guard !isStopped, let typer else { return }
        let status: LiveTypingStatus
        if typer.refusedSecureField {
            status = .noTarget
        } else if typer.isStalled {
            status = .stalled
        } else if !typer.typed.isEmpty || target?.hasField == true {
            status = .typing
        } else {
            status = .noTarget
        }
        if health != status { health = status }
        if isBuffering != typer.isStalled {
            isBuffering = typer.isStalled
            environment.changed()
        }
    }

    // MARK: - Handoff

    private func retarget(to event: FocusChangeEvent, appName: String) {
        target = DictationTarget(
            pid: event.application.processIdentifier,
            appName: appName,
            bundleIdentifier: event.application.bundleIdentifier,
            fieldLabel: event.fieldLabel,
            element: event.focusedElement,
            isTerminal: event.isTerminal
        )
        base = TextInjector.Destination(
            application: event.application,
            restoreFromDictate: false,
            returnToTarget: true,
            preferredElement: event.focusedElement
        )
        isInBackground = false
    }

    /// The target moves at once, so a Stop can't see the old field; only the typer changes later.
    private func handOff(to event: FocusChangeEvent, appName: String) {
        retarget(to: event, appName: appName)
        isBuffering = false
        environment.changed()
        guard !isPaused else { return }
        let old = typer
        handoffTask = Task { @MainActor [weak self] in
            await self?.replaceTyper(old, for: event)
            guard !Task.isCancelled, let self else { return }
            handoffTask = nil
            if let pending = pendingFocusEvent {
                pendingFocusEvent = nil
                focusChanged(pending)
            }
        }
    }

    private func replaceTyper(_ old: LiveTyper?, for event: FocusChangeEvent) async {
        await old?.flush()
        // A pause takes the old field's text back, so nothing was kept there.
        guard !Task.isCancelled, !isPaused, typer === old else { return }
        if let old {
            // Only what the old field actually received stays behind; committed words it hadn't
            // typed yet (queued, or held while it was in the background) go to the new field.
            if let prefix = LiveTypingText.handoffPrefix(
                fullText: committed, segment: segment(of: committed), typedSource: old.typedSource
            ) {
                keptPrefix = prefix
            } else if !old.typedSource.isEmpty, !committed.isEmpty {
                keptPrefix = committed
            }
        }
        let pid = event.application.processIdentifier
        install(makeTyper(pid: pid, autoFocus: false, element: event.focusedElement))
        guard !isStopped else { return }
        if let element = event.focusedElement {
            InputFieldResolver.rememberFocusedElement(element, in: pid)
        }
        typeCommitted()
        refreshHealth()
    }

    private func drain() async {
        while let handoffTask {
            await handoffTask.value
        }
        await revertTask?.value
    }

    /// The part of `fullText` that belongs in the current field.
    private func segment(of fullText: String) -> String {
        guard !keptPrefix.isEmpty else { return fullText }
        if fullText.hasPrefix(keptPrefix) {
            return String(fullText.dropFirst(keptPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let tail = TextInjector.safeAppendOnlySuffix(old: keptPrefix, new: fullText) {
            return tail.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let prefixWords = keptPrefix.split(whereSeparator: \.isWhitespace).count
        return fullText.split(whereSeparator: \.isWhitespace).dropFirst(prefixWords).joined(separator: " ")
    }
}
