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
        let content = presentation.state.map { appState.pillContent(for: $0, expanded: presentation.expanded) }
        let evaporatingEntryID: UUID? = {
            if case .completed(let entry, _) = presentation.state, content?.evaporates == true { return entry.id }
            return nil
        }()

        ZStack {
            if let entryID = evaporatingEntryID {
                PillPulseExhaleView(pillSize: size)
                    .id(entryID)
                    .allowsHitTesting(false)
            } else {
                ZStack {
                    if presentation.state == .promptReview, let review = appState.review ?? appState.closingReview {
                        PromptReviewView(appState: appState, review: review)
                            .frame(width: PillLayout.canvas.width, height: PillLayout.canvas.height)
                            .transition(.opacity)
                    } else if let state = presentation.state, let content {
                        VStack(spacing: 0) {
                            let barHeight: CGFloat = {
                                switch state {
                                case .error, .completed: return size.height
                                default: return PillLayout.bar.height
                                }
                            }()
                            mainBar(for: state, content, height: barHeight)
                                .frame(width: size.width, height: barHeight)

                            if state == .listening && presentation.expanded {
                                expandedTranscript
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .transition(.opacity)
                            } else if let caption = content.caption, size.height > PillLayout.bar.height {
                                captionLine(caption)
                                    .frame(height: PillLayout.captionHeight, alignment: .top)
                                    .offset(y: -4)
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
                .overlay {
                    if presentation.state == .listening && !appState.isMicrophoneMuted {
                        let rimTint = content?.bufferingHint != nil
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
                // The shadow sits on the static glass only, so animating content isn't re-shadowed every frame.
                .background {
                    BlackGlass()
                        .shadow(color: .black.opacity(0.56), radius: 10, x: 0, y: 5)
                }
                .contentShape(DictateTheme.shape)
                .background {
                    PrismaticUnderShadowGlow(appState: appState, size: size, state: presentation.state)
                        .allowsHitTesting(false)
                }
                .onHover { appState.pillHovered = $0 }
                .onDisappear { appState.pillHovered = false }
            }
        }
        .onChange(of: PillLayout.idleIsWide(appState.modelStatus)) { _, _ in
            appState.onPillVisibilityNeedsUpdate?()
        }
        .onChange(of: appState.isMicrophoneMuted) { _, muted in
            guard appState.dictationState == .listening else { return }
            AccessibilityAnnouncer.announce(muted ? "Microphone muted" : "Microphone on")
        }
        .opacity(presentation.state == nil ? 0 : 1)
        .offset(presentation.offset)
        .frame(width: PillLayout.hostedCanvas.width, height: PillLayout.hostedCanvas.height)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func mainBar(for state: DictationState, _ content: PillContent, height: CGFloat) -> some View {
        HStack(spacing: Self.sectionGap) {
            leading(content.leading)
                .frame(width: Self.buttonSize, height: Self.buttonSize)

            center(for: state, content)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .id(state.phase)
                .transition(.opacity)

            HStack(spacing: Self.clusterGap) {
                ForEach(Array(content.controls.enumerated()), id: \.offset) { _, control in
                    button(for: control)
                }
            }
        }
        .padding(.horizontal, Self.edgeInset)
        .frame(height: height)
        .coordinateSpace(name: "pillBar")
    }

    @ViewBuilder private func leading(_ leading: PillContent.Leading?) -> some View {
        switch leading {
        case .record:
            recordButton
        case .stop:
            stopButton
        case .icon(let symbol, let tone, let pulses):
            statusIcon(symbol, color: color(tone))
                .symbolEffect(.pulse, isActive: pulses && !reduceMotion)
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder private func button(for control: PillContent.Control) -> some View {
        switch control {
        case .record:
            recordButton
        case .prompt(let provider, let active):
            promptButton(provider: provider, active: active)
        case .settings:
            pillButton("slider.horizontal.3", "History and settings") {
                appState.onOpenSettings?(.history)
            }
        case .mute(let muted):
            muteButton(muted: muted)
        case .lock(let locked, let buffered, let app):
            lockButton(locked: locked, buffered: buffered, appName: app)
        case .expand:
            expandButton
        case .cancelEnhancement:
            pillButton("xmark", "Cancel enhancement (Esc)", iconScale: 0.90) {
                appState.dismissPrompt()
            }
        case .stopTranscribing:
            pillButton("xmark", "Stop transcribing and copy what was heard (Esc)", iconScale: 0.90) {
                appState.cancelRecording()
            }
        case .undo:
            undoButton
        case .fixAccessibility:
            textButton("Fix", help: "Open Accessibility settings so Dictate can paste") {
                appState.openAccessibilitySettings()
                appState.dismissCompletion()
            }
        case .copy(let entry):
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
        case .allowMicrophone:
            pillButton("gearshape", "Allow microphone access") {
                appState.fixMicrophonePermission()
            }
        case .dismissMicrophone:
            pillButton("xmark", "Dismiss", iconScale: 0.88) {
                appState.dismissMicrophonePrompt()
            }
        case .dismissError:
            pillButton("xmark", "Dismiss error", iconScale: 0.88) {
                appState.dismissError()
            }
        }
    }

    private func color(_ tone: PillContent.Tone) -> Color {
        switch tone {
        case .muted: .white.opacity(0.62)
        case .attention: DictateTheme.attention
        case .processing: DictateTheme.processing
        case .prompt: DictateTheme.prompt
        case .failure: DictateTheme.failure
        }
    }

    @ViewBuilder private func center(for state: DictationState, _ content: PillContent) -> some View {
        switch state {
        case .idle:
            shortcut
                .frame(maxWidth: .infinity, alignment: .center)
                .dragHandle()
        case .listening:
            recording(content)
        case .enhancing(let name):
            Text("Enhancing with \(name)…")
                .frame(maxWidth: .infinity, alignment: .leading)
                .dragHandle()
        case .promptReview:
            EmptyView()
        case .transcribing:
            Text(appState.modelStatus == .loading ? "Loading model…" : "Transcribing…")
                .frame(maxWidth: .infinity, alignment: .center)
                .dragHandle()
        case .completed(let entry, _):
            let completion = content.completion ?? .copied
            if case .failed(let message, _) = completion, copiedID != entry.id {
                Text(verbatim: message)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(DictateTheme.attention)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dragHandle()
                    .accessibilityLabel(message)
            } else {
                let status = copiedID == entry.id ? "Copied" : PillFeedback.statusText(completion)
                HStack(spacing: 5) {
                    pillSymbol("checkmark.circle.fill", size: 12.5)
                    Text(status)
                        .fontWeight(.semibold)
                }
                .foregroundStyle(DictateTheme.success)
                .frame(maxWidth: .infinity, alignment: completion == .pasted(undoable: true) ? .leading : .center)
                .dragHandle()
            }
        case .microphonePermission:
            Text("Allow microphone")
                .frame(maxWidth: .infinity, alignment: .leading)
                .dragHandle()
                .task {
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled else { return }
                    appState.dismissMicrophonePrompt()
                }
        case .error(let message):
            Text(verbatim: message)
                .font(.system(size: message.count > 80 ? 11 : 12, weight: .medium))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dragHandle()
                .pillHoverTooltip(message.count > 100 ? message : "", presentation: presentation)
        }
    }

    private func recording(_ content: PillContent) -> some View {
        HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                HStack(spacing: 8) {
                    LiquidGlassHarmonicsWaveform(appState: appState, fillsWidth: content.label == nil)
                    if let label = content.label {
                        Text(label)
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

            if let hint = content.bufferingHint, !appState.isMicrophoneMuted,
               presentation.expanded || presentation.size.height <= PillLayout.bar.height {
                Circle()
                    .fill(DictateTheme.attention)
                    .frame(width: 6, height: 6)
                    .shadow(color: DictateTheme.attention.opacity(0.65), radius: 3)
                    .pillHoverTooltip(hint, presentation: presentation)
                    .accessibilityLabel("Buffering dictation")
            }

            RecordingTime(appState: appState)
        }
    }

    private var expandedTranscript: some View {
        VStack(spacing: 0) {
            hairlineDivider
            ScrollView {
                let placeholder: String = {
                    if appState.promptRecording { return "Listening for prompt…" }
                    if appState.voiceCorrections { return "Listening… Say “scratch that” to remove the last sentence." }
                    return "Listening…"
                }()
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

    private func captionLine(_ caption: PillContent.Caption) -> some View {
        let icon = caption.app.flatMap(AppIconCache.icon(for:))
        let text = caption.app != nil && icon == nil ? "→ \(caption.text)" : caption.text
        return HStack(spacing: 4) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 13, height: 13)
                    .accessibilityHidden(true)
            }
            Text(verbatim: text)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.85)
                .foregroundStyle(color(caption.tone))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, Self.edgeInset + Self.buttonSize + Self.sectionGap)
        .padding(.trailing, Self.edgeInset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(icon == nil ? text : "Typing into \(text)")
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

    @ViewBuilder private func promptButton(provider: PromptProvider?, active: Bool) -> some View {
        if let provider {
            let help = active ? "Use plain dictation" : "Enhance prompt with \(provider.name)"
            pillButton(
                "sparkles",
                help,
                color: active ? .black : DictateTheme.prompt,
                solidFill: active ? DictateTheme.prompt : nil
            ) {
                appState.togglePromptRecording()
            }
            .accessibilityValue(active ? "On" : "Off")
        } else {
            pillButton(
                "sparkles",
                "Enhance prompt needs Codex or Claude Code · Open settings",
                color: .white.opacity(0.32)
            ) {
                appState.onOpenSettings?(.enhance)
            }
        }
    }

    private func muteButton(muted: Bool) -> some View {
        pillButton(
            muted ? "mic.slash.fill" : "mic.fill",
            muted ? "Unmute microphone" : "Mute microphone",
            color: muted ? DictateTheme.attention : .white.opacity(0.84),
            tint: muted ? DictateTheme.attention : nil
        ) {
            appState.toggleMicrophoneMute()
        }
    }

    private func lockButton(locked: Bool, buffered: Bool, appName: String) -> some View {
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
            appState.dismissCompletion()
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
        .pillHoverTooltip("Undo last dictation (\(appState.shortcut.undoLabel))", presentation: presentation)
    }

    private func textButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button {
            presentation.onTooltipDismiss?()
            action()
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .fixedSize()
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 10)
        }
        .buttonStyle(PillCircleButtonStyle(size: Self.buttonSize, fixedCircle: false, tint: DictateTheme.attention))
        .accessibilityLabel(help)
        .pillHoverTooltip(help, presentation: presentation)
    }

    @ViewBuilder private var shortcut: some View {
        switch appState.modelStatus {
        case .loading:
            Text("Loading model…").foregroundStyle(DictateTheme.processing)
        case .downloading(let progress):
            Text("Downloading model \(Int(progress * 100))%")
                .monospacedDigit()
                .foregroundStyle(DictateTheme.processing)
        case .error(let message):
            Button {
                presentation.onTooltipDismiss?()
                appState.model.retry()
            } label: {
                HStack(spacing: 5) {
                    pillSymbol("exclamationmark.triangle.fill", size: 11)
                    Text(appState.model.downloadError != nil ? "Download failed · Retry" : "Model error · Retry")
                        .fontWeight(.semibold)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(DictateTheme.failure)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Voice model failed: \(message). Retry")
            .pillHoverTooltip(message, presentation: presentation)
        case .ready, .standby:
            if appState.isHotkeyRegistered {
                Text(appState.activationMode == .hold ? "Hold \(appState.shortcut.displayLabel)" : appState.shortcut.displayLabel)
                    .fontWeight(.semibold)
                    .minimumScaleFactor(0.8)
            } else {
                Text("Ready").fontWeight(.semibold)
            }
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
                guard !text.isEmpty else { return }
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

/// Small app icons for the pill's destination line, kept per process so redraws don't refetch them.
@MainActor
enum AppIconCache {
    private static var icons: [pid_t: NSImage] = [:]

    static func icon(for pid: pid_t) -> NSImage? {
        if let icon = icons[pid] { return icon }
        guard let app = NSRunningApplication(processIdentifier: pid), let icon = app.icon else { return nil }
        if icons.count > 32 { icons.removeAll() }
        icons[pid] = icon
        return icon
    }
}
