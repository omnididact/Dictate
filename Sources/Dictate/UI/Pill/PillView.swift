import SwiftUI

struct PillView: View {
    let appState: AppState
    let presentation: PillPresentation
    @State private var copiedID: UUID?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let buttonSize: CGFloat = 26
    private static let iconSize: CGFloat = 12
    private static let edgeInset: CGFloat = 10
    private static let sectionGap: CGFloat = 9
    private static let clusterGap: CGFloat = 5
    private static let footerInset: CGFloat = 13

    var body: some View {
        let size = presentation.size
        let evaporatingEntryID: UUID? = {
            if case .completed(let entry, let pasted) = presentation.state,
               appState.shouldEvaporateCompletion(pasted: pasted) {
                return entry.id
            }
            return nil
        }()

        ZStack {
            if let entryID = evaporatingEntryID {
                PillPulseExhaleView(pillSize: size)
                    .id(entryID)
                    .allowsHitTesting(false)
            } else {
                ZStack {
                    if case .promptReview(let review) = presentation.state {
                        PromptReviewView(appState: appState, review: review)
                            .frame(width: PillLayout.canvas.width, height: PillLayout.canvas.height)
                            .transition(.opacity)
                    } else if let state = presentation.state {
                        VStack(spacing: 0) {
                            let barHeight: CGFloat = {
                                if case .error = state { return size.height }
                                return PillLayout.bar.height
                            }()
                            mainBar(for: state, height: barHeight)
                                .frame(width: size.width, height: barHeight)

                            if state == .listening && presentation.expanded {
                                expandedTranscript
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .transition(.opacity)
                            }
                        }
                        .frame(width: size.width, height: size.height, alignment: .top)
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .top)
                .allowsHitTesting(presentation.state == appState.dictationState)
                .font(DictateTheme.text)
                .lineLimit(1)
                .foregroundStyle(.white)
                .background { BlackGlass() }
                .overlay {
                    if presentation.state == .listening && !appState.isMicrophoneMuted {
                        let rimTint = appState.isBufferingLiveOutput
                            ? DictateTheme.attention.opacity(0.36)
                            : Color(red: 0.68, green: 0.84, blue: 1.0).opacity(0.20)
                        DictateTheme.shape
                            .strokeBorder(
                                LinearGradient(
                                    colors: [.clear, .clear, rimTint],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.9
                            )
                            .allowsHitTesting(false)
                    }
                }
                .clipShape(DictateTheme.shape)
                .contentShape(DictateTheme.shape)
                .shadow(color: .black.opacity(0.56), radius: 10, x: 0, y: 5)
                .background {
                    PrismaticUnderShadowGlow(appState: appState, size: size, state: presentation.state)
                        .allowsHitTesting(false)
                }
                .onHover { appState.pillHovered = $0 }
            }
        }
        .opacity(presentation.state == nil ? 0 : 1)
        .offset(presentation.offset)
        .frame(width: PillLayout.hostedCanvas.width, height: PillLayout.hostedCanvas.height)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func mainBar(for state: DictationState, height: CGFloat) -> some View {
        HStack(spacing: Self.sectionGap) {
            leading(for: state)
                .frame(width: Self.buttonSize, height: Self.buttonSize)

            center(for: state)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .id(state.phase)
                .transition(.opacity)

            trailing(for: state)
        }
        .padding(.horizontal, Self.edgeInset)
        .frame(height: height)
        .coordinateSpace(name: "pillBar")
    }

    @ViewBuilder private func leading(for state: DictationState) -> some View {
        switch state {
        case .idle, .completed:
            recordButton
        case .listening:
            stopButton
        case .enhancing:
            statusIcon("sparkles", color: DictateTheme.prompt)
                .symbolEffect(.pulse, isActive: !reduceMotion)
        case .promptReview:
            EmptyView()
        case .transcribing:
            statusIcon("waveform", color: DictateTheme.processing)
                .symbolEffect(.pulse, isActive: !reduceMotion)
        case .microphonePermission:
            statusIcon("mic.slash.fill", color: DictateTheme.attention)
        case .error:
            statusIcon("exclamationmark.triangle.fill", color: DictateTheme.failure)
        }
    }

    @ViewBuilder private func trailing(for state: DictationState) -> some View {
        switch state {
        case .idle:
            HStack(spacing: Self.clusterGap) {
                promptButton
                pillButton("slider.horizontal.3", "History and settings") {
                    appState.onOpenSettings?(.general)
                }
            }
        case .listening:
            HStack(spacing: Self.clusterGap) {
                if appState.selection == nil && appState.dictionaryVoiceTarget == nil {
                    muteButton
                    if appState.canToggleTargetLock {
                        targetLockIconButton
                    }
                    expandButton
                } else if appState.selection != nil && (presentation.expanded || appState.showEnhanceStreamInPill) {
                    expandButton
                }
                if appState.canSwitchToPrompt {
                    promptButton
                }
            }
        case .enhancing:
            pillButton("xmark", "Cancel enhancement (Esc)", iconScale: 0.90) {
                appState.dismissPrompt()
            }
        case .transcribing:
            Color.clear.frame(width: Self.buttonSize, height: Self.buttonSize)
        case .promptReview:
            EmptyView()
        case .completed(let entry, let pasted):
            HStack(spacing: Self.clusterGap) {
                if pasted && appState.canUndoLastDictation {
                    undoButton
                }
                let copied = copiedID == entry.id
                pillButton(
                    copied ? "checkmark" : "doc.on.doc",
                    "Copy transcript",
                    color: copied ? DictateTheme.success : .white.opacity(0.88)
                ) {
                    appState.copyEntry(entry)
                    copiedID = entry.id
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        if copiedID == entry.id { copiedID = nil }
                    }
                }
            }
        case .microphonePermission:
            pillButton("gearshape", "Open microphone settings") {
                appState.openMicrophoneSettings()
            }
        case .error:
            HStack(spacing: Self.clusterGap) {
                recordButton
                pillButton("xmark", "Dismiss error", iconScale: 0.88) {
                    appState.dismissError()
                }
            }
        }
    }

    @ViewBuilder private func center(for state: DictationState) -> some View {
        switch state {
        case .idle:
            shortcut
                .frame(maxWidth: .infinity, alignment: .center)
                .dragHandle()
        case .listening:
            recording
        case .enhancing(let name):
            Text("Enhancing with \(name)…")
                .frame(maxWidth: .infinity, alignment: .leading)
                .dragHandle()
        case .promptReview:
            EmptyView()
        case .transcribing:
            Text(appState.modelStatus == .loading ? "Waking model…" : "Transcribing…")
                .frame(maxWidth: .infinity, alignment: .center)
                .dragHandle()
        case .completed(let entry, let pasted):
            let status: String = {
                if copiedID == entry.id { return "Copied" }
                if appState.lastDelivery == .clipboardChanged { return "Saved" }
                if pasted { return "Pasted" }
                if appState.lastDelivery == .focusChanged { return "Copied · focus moved" }
                return "Copied"
            }()
            let hasUndo = pasted && appState.canUndoLastDictation
            let fallbackCopy = !pasted && appState.autoPaste
            HStack(spacing: 5) {
                pillSymbol(fallbackCopy ? "doc.on.clipboard" : "checkmark.circle.fill", size: 12.5)
                Text(status)
                    .fontWeight(.semibold)
            }
            .foregroundStyle(fallbackCopy ? DictateTheme.attention : DictateTheme.success)
            .frame(maxWidth: .infinity, alignment: hasUndo ? .leading : .center)
            .dragHandle()
        case .microphonePermission:
            Text("Allow microphone")
                .frame(maxWidth: .infinity, alignment: .leading)
                .dragHandle()
        case .error(let message):
            Text(verbatim: message)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dragHandle()
                .help(message)
        }
    }

    private var recording: some View {
        let showLabel = presentation.expanded || appState.selection != nil
        let labelText: String = {
            if appState.selection != nil { return "Speak your edit" }
            if appState.promptRecording { return "Enhance draft" }
            return "Live transcript"
        }()
        return HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                HStack(spacing: 8) {
                    LiquidGlassHarmonicsWaveform(appState: appState, fillsWidth: !showLabel)
                    if showLabel {
                        Text(labelText)
                            .fontWeight(.medium)
                            .foregroundStyle(.white.opacity(0.88))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .opacity(appState.isMicrophoneMuted ? 0 : 1)
                .accessibilityHidden(appState.isMicrophoneMuted)

                if appState.isMicrophoneMuted {
                    HStack(spacing: 5) {
                        pillSymbol("mic.slash.fill", size: Self.iconSize)
                        Text("Muted")
                            .fontWeight(.medium)
                    }
                    .foregroundStyle(DictateTheme.attention)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: appState.isMicrophoneMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dragHandle()

            if appState.isBufferingLiveOutput && !appState.isMicrophoneMuted {
                Circle()
                    .fill(DictateTheme.attention)
                    .frame(width: 6, height: 6)
                    .shadow(color: DictateTheme.attention.opacity(0.65), radius: 3)
                    .pillHoverTooltip("Buffering — click a text field or stop to copy", presentation: presentation)
                    .accessibilityLabel("Buffering dictation")
            }

            RecordingTime(appState: appState)
        }
    }

    private var expandedTranscript: some View {
        VStack(spacing: 0) {
            hairlineDivider
            ScrollView {
                let placeholder = appState.promptRecording ? "Listening for prompt…" : "Listening…"
                Text(verbatim: appState.liveTranscript.isEmpty ? placeholder : appState.liveTranscript)
                    .foregroundStyle(appState.liveTranscript.isEmpty ? .white.opacity(0.55) : .white.opacity(0.94))
                    .lineLimit(nil)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Self.footerInset)
                    .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
        }
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(.white.opacity(0.09))
            .frame(height: 0.5)
            .padding(.horizontal, Self.footerInset)
    }

    private var stopButton: some View {
        Button {
            presentation.onTooltipDismiss?()
            appState.stopAndTranscribe()
        } label: {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [.white.opacity(0.96), Color(white: 0.76)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 9.5, height: 9.5)
                .shadow(color: .white.opacity(0.25), radius: 2, y: 0.5)
        }
        .buttonStyle(PillCircleButtonStyle(size: Self.buttonSize, fixedCircle: true, elevatedGlass: true))
        .accessibilityLabel("Stop and transcribe")
        .pillHoverTooltip("Stop and transcribe", presentation: presentation)
    }

    private var recordButton: some View {
        pillButton("mic.fill", "Start dictation", color: .white.opacity(0.90)) {
            appState.toggleRecording()
        }
    }

    private var promptButton: some View {
        let active = appState.promptRecording
        let help = active ? "Use plain dictation" : "Enhance prompt with \(appState.promptProvider.name)"
        return pillButton(
            "sparkles",
            help,
            color: active ? .black : DictateTheme.prompt,
            solidFill: active ? DictateTheme.prompt : nil
        ) {
            appState.togglePromptRecording()
        }
        .accessibilityValue(active ? "On" : "Off")
    }

    private var muteButton: some View {
        let muted = appState.isMicrophoneMuted
        return pillButton(
            muted ? "mic.slash.fill" : "mic.fill",
            muted ? "Unmute microphone" : "Mute microphone",
            color: muted ? DictateTheme.attention : .white.opacity(0.84),
            tint: muted ? DictateTheme.attention : nil
        ) {
            appState.toggleMicrophoneMute()
        }
    }

    private var targetLockIconButton: some View {
        let locked = appState.isTargetLocked
        let buffered = appState.isTargetInBackground
        let appName = appState.activeTarget?.appName ?? "app"
        let tip: String = {
            if locked {
                return buffered
                    ? "Locked to \(appName) (buffered) · Click to follow"
                    : "Locked to \(appName) · Click to follow"
            }
            if buffered {
                return "Buffered for \(appName) · Click to lock"
            }
            return "Following clicked fields (\(appName)) · Click to lock"
        }()
        let highlighted = locked || buffered
        return pillButton(
            locked ? "lock.fill" : "lock.open",
            tip,
            color: highlighted ? DictateTheme.attention : .white.opacity(0.84),
            iconScale: 0.94,
            tint: highlighted ? DictateTheme.attention : nil
        ) {
            appState.toggleTargetLock()
        }
        .accessibilityLabel(locked ? "Locked to \(appName)" : "Following clicked text fields")
    }

    private var expandButton: some View {
        pillButton(
            presentation.expanded ? "chevron.down" : "chevron.up",
            presentation.expanded ? "Collapse transcript" : "Expand live transcript",
            color: .white.opacity(0.84),
            iconScale: 0.88
        ) {
            appState.onToggleTranscriptExpanded?()
        }
    }

    private var undoButton: some View {
        Button {
            presentation.onTooltipDismiss?()
            appState.undoLastDictation()
        } label: {
            HStack(spacing: 4) {
                pillSymbol("arrow.uturn.backward", size: 10.5)
                Text("Undo")
                    .font(.system(size: 11, weight: .semibold))
            }
            .fixedSize()
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 9)
        }
        .buttonStyle(PillCircleButtonStyle(size: Self.buttonSize, fixedCircle: false))
        .accessibilityLabel("Undo last dictation")
        .pillHoverTooltip("Undo last dictation (Right ⌥ + ⌫)", presentation: presentation)
    }

    @ViewBuilder private var shortcut: some View {
        switch appState.modelStatus {
        case .loading:
            Text("Loading").foregroundStyle(DictateTheme.processing)
        case .downloading(let progress):
            Text("\(Int(progress * 100))%").foregroundStyle(DictateTheme.processing)
        case .error(let message):
            Text("Error").foregroundStyle(DictateTheme.failure).help(message)
        case .ready, .standby:
            Text(appState.isHotkeyRegistered ? appState.shortcut.displayLabel : "Ready")
                .fontWeight(.semibold)
        }
    }

    private func statusIcon(_ symbol: String, color: Color) -> some View {
        pillSymbol(symbol, size: 13)
            .foregroundStyle(color)
            .frame(width: Self.buttonSize, height: Self.buttonSize)
    }

    private func pillSymbol(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name)
            .resizable()
            .scaledToFit()
            .symbolRenderingMode(.monochrome)
            .fontWeight(.medium)
            .frame(width: size, height: size)
    }

    private func pillButton(
        _ symbol: String,
        _ label: String,
        color: Color = .white.opacity(0.88),
        iconScale: CGFloat = 1.0,
        tint: Color? = nil,
        solidFill: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            presentation.onTooltipDismiss?()
            action()
        } label: {
            pillSymbol(symbol, size: Self.iconSize * iconScale)
                .foregroundStyle(color)
        }
        .buttonStyle(PillCircleButtonStyle(size: Self.buttonSize, fixedCircle: true, tint: tint, solidFill: solidFill))
        .accessibilityLabel(label)
        .pillHoverTooltip(label, presentation: presentation)
    }
}

private struct PillHoverTooltipModifier: ViewModifier {
    let text: String
    let presentation: PillPresentation
    @State private var midX: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .named("pillBar")).midX
            } action: { midX = $0 }
            .onHover { hovering in
                if hovering {
                    presentation.onTooltipHover?(text, midX)
                } else {
                    presentation.onTooltipDismiss?()
                }
            }
    }
}

private extension View {
    func pillHoverTooltip(_ text: String, presentation: PillPresentation) -> some View {
        modifier(PillHoverTooltipModifier(text: text, presentation: presentation))
    }
}

private struct PillCircleButtonStyle: ButtonStyle {
    let size: CGFloat
    var fixedCircle: Bool = true
    var tint: Color? = nil
    var solidFill: Color? = nil
    var elevatedGlass: Bool = false
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let baseFill: LinearGradient = {
            if let solidFill {
                let op = configuration.isPressed ? 0.80 : hovered ? 0.92 : 1.0
                return LinearGradient(colors: [solidFill.opacity(op), solidFill.opacity(op * 0.88)], startPoint: .top, endPoint: .bottom)
            }
            if let tint {
                let top = configuration.isPressed ? 0.34 : hovered ? 0.26 : 0.18
                let bot = configuration.isPressed ? 0.24 : hovered ? 0.16 : 0.10
                return LinearGradient(colors: [tint.opacity(top), tint.opacity(bot)], startPoint: .top, endPoint: .bottom)
            }
            if elevatedGlass {
                let top = configuration.isPressed ? 0.40 : hovered ? 0.34 : 0.25
                let bot = configuration.isPressed ? 0.22 : hovered ? 0.16 : 0.08
                return LinearGradient(colors: [.white.opacity(top), Color(white: 0.55).opacity(bot)], startPoint: .top, endPoint: .bottom)
            }
            let top = configuration.isPressed ? 0.32 : hovered ? 0.24 : 0.16
            let bot = configuration.isPressed ? 0.18 : hovered ? 0.11 : 0.04
            return LinearGradient(colors: [.white.opacity(top), Color(white: 0.72).opacity(bot)], startPoint: .top, endPoint: .bottom)
        }()

        let strokeTop: Color = tint?.opacity(0.52) ?? .white.opacity(elevatedGlass ? 0.50 : (solidFill != nil ? 0.40 : 0.32))
        let strokeBottom: Color = tint?.opacity(0.18) ?? .white.opacity(elevatedGlass ? 0.12 : 0.08)

        configuration.label
            .frame(width: fixedCircle ? size : nil, height: size)
            .background {
                Capsule().fill(baseFill)
                Capsule().strokeBorder(
                    LinearGradient(colors: [strokeTop, strokeBottom], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.75
                )
            }
            .contentShape(Capsule())
            .onHover { hovered = $0 }
    }
}

private extension View {
    func dragHandle() -> some View {
        frame(maxWidth: .infinity, minHeight: 32)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
    }
}

private extension DictationState {
    enum Phase { case idle, permission, recording, progress, result, error, enhancing, review }

    var phase: Phase {
        switch self {
        case .idle: .idle
        case .microphonePermission: .permission
        case .listening: .recording
        case .transcribing: .progress
        case .completed: .result
        case .error: .error
        case .enhancing: .enhancing
        case .promptReview: .review
        }
    }
}

private struct RecordingTime: View {
    let appState: AppState

    var body: some View {
        let seconds = appState.recordingSeconds
        Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.65))
            .fixedSize()
    }
}
