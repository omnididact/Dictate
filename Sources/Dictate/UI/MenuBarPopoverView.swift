import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var appState: AppState
    let onOpenSettings: (SettingsTab) -> Void
    let onClose: () -> Void

    private var statusText: String {
        switch appState.dictationState {
        case .listening:
            return appState.isMicrophoneMuted ? "Muted" : "Listening"
        case .transcribing:
            return "Transcribing…"
        case .enhancing(let name):
            return "Enhancing · \(name)"
        case .error:
            return "Attention needed"
        case .microphonePermission:
            return "Allow microphone"
        case .idle, .completed, .promptReview:
            switch appState.modelStatus {
            case .downloading(let progress): return "Downloading model · \(Int(progress * 100))%"
            case .ready: return "Ready"
            case .loading: return "Loading voice model…"
            case .standby: return "Ready · model loads when you start"
            case .error: return appState.modelDownloadError != nil ? "Model download failed" : "Voice model error"
            }
        }
    }

    private var statusColor: Color {
        switch appState.dictationState {
        case .listening:
            return appState.isMicrophoneMuted ? DictateTheme.attention : DictateTheme.recording
        case .transcribing:
            return DictateTheme.processing
        case .enhancing:
            return DictateTheme.prompt
        case .error, .microphonePermission:
            return DictateTheme.attention
        case .idle, .completed, .promptReview:
            switch appState.modelStatus {
            case .ready: return Color(red: 0.43, green: 0.91, blue: 0.72)
            case .downloading, .loading: return DictateTheme.processing
            case .standby: return .white.opacity(0.45)
            case .error: return DictateTheme.failure
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                DictateBrandIcon(size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dictate")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                            .shadow(color: statusColor.opacity(0.65), radius: 3)
                        Text(statusText)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.66))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 8)

            if appState.autoPaste && !appState.hasAutoPastePermission {
                accessibilityWarning
            }
            if let version = Updates.reminder.availableVersion {
                MenuBarRowButton(symbol: "arrow.down.circle.fill", title: "Update to Dictate \(version)", badge: "New") {
                    onClose()
                    Updates.showAvailableUpdate()
                }
            }
            if case .error = appState.modelStatus {
                MenuBarRowButton(
                    symbol: "arrow.clockwise",
                    title: appState.modelDownloadError != nil ? "Retry model download"
                        : appState.canRedownloadModel ? "Download voice model again" : "Reload voice model"
                ) {
                    onClose()
                    if appState.canRedownloadModel { appState.redownloadModel() } else { appState.loadAndWarmModel() }
                }
            }

            if appState.canRetryRecording {
                MenuBarRowButton(symbol: "arrow.clockwise", title: "Retry last recording") {
                    onClose()
                    appState.retryHeldRecording()
                }
            }

            let isListening = appState.dictationState == .listening
            MenuBarRowButton(
                symbol: isListening ? "stop.circle" : "mic",
                title: isListening ? "Stop dictation" : "Start dictation",
                trailing: appState.shortcut.displayLabel,
                disabled: appState.dictationState == .transcribing || appState.promptActive
            ) {
                onClose()
                appState.toggleRecording()
            }

            MenuBarRowButton(
                symbol: "sparkles",
                title: "Enhance prompt",
                trailing: DictationKeyboard.promptShortcut,
                disabled: appState.promptActive || appState.dictationState == .transcribing ||
                    (appState.dictationState == .listening && !appState.canSwitchToPrompt)
            ) {
                onClose()
                appState.togglePromptRecording()
            }

            MenuBarRowButton(
                symbol: "doc.on.clipboard",
                title: "Enhance clipboard",
                disabled: !appState.canOpenPrompt
            ) {
                onClose()
                appState.previewClipboard()
            }

            if appState.canUndoLastDictation {
                MenuBarRowButton(
                    symbol: "arrow.uturn.backward",
                    title: "Undo last paste",
                    trailing: appState.shortcut.undoLabel
                ) {
                    onClose()
                    appState.undoLastDictation()
                }
            }

            Menu {
                Picker("Output", selection: $appState.outputMode) {
                    ForEach(DictationOutputMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                MenuBarRowLabel(symbol: "waveform", title: "Output", badge: shortOutputLabel(appState.outputMode))
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Output: \(appState.outputMode.label)")

            menuDivider

            MenuBarRowButton(
                symbol: "clock",
                title: "Recent history",
                trailing: appState.history.isEmpty ? nil : "\(appState.history.count)"
            ) {
                onClose()
                onOpenSettings(.history)
            }

            MenuBarRowButton(
                symbol: "gearshape",
                title: "Settings…",
                trailing: "⌘,"
            ) {
                onClose()
                onOpenSettings(.general)
            }

            menuDivider

            MenuBarRowButton(
                symbol: "arrow.counterclockwise",
                title: "Reset pill position"
            ) {
                onClose()
                appState.onResetPillPosition?()
            }

            MenuBarRowButton(
                symbol: "xmark",
                title: "Quit Dictate",
                trailing: "⌘Q"
            ) {
                NSApp.terminate(nil)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 7)
        .frame(width: 236)
        .background(DictateTheme.surface.opacity(0.38))
        .environment(\.colorScheme, .dark)
        .onAppear {
            appState.refreshSystemState()
        }
    }

    private var menuDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.09))
            .frame(height: 0.75)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
    }

    private func shortOutputLabel(_ mode: DictationOutputMode) -> String {
        switch mode {
        case .streamLive: "Stream"
        case .pasteOnStop: "On Stop"
        case .copyOnly: "Copy"
        }
    }

    private var accessibilityWarning: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(DictateTheme.attention)
            Text("Typing disabled — grant Accessibility")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Fix") {
                onClose()
                appState.openAccessibilitySettings()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(DictateTheme.attention.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(.bottom, 4)
    }
}

private struct MenuBarRowLabel: View {
    let symbol: String
    let title: String
    let badge: String
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .symbolRenderingMode(.monochrome)
                .fontWeight(.medium)
                .frame(width: 13, height: 13)
                .foregroundStyle(.white.opacity(0.78))
            Text(title)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(.white.opacity(0.92))
            Spacer(minLength: 6)
            Text(badge)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DictateTheme.processing)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.62))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovered ? Color.white.opacity(0.11) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

private struct MenuBarRowButton: View {
    let symbol: String
    let title: String
    var trailing: String? = nil
    var badge: String? = nil
    var disabled: Bool = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .symbolRenderingMode(.monochrome)
                    .fontWeight(.medium)
                    .frame(width: 13, height: 13)
                    .foregroundStyle(.white.opacity(disabled ? 0.30 : 0.78))

                Text(title)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.white.opacity(disabled ? 0.36 : 0.92))

                Spacer(minLength: 6)

                if let badge {
                    Text(badge)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DictateTheme.processing)
                } else if let trailing {
                    Text(trailing)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.white.opacity(0.62))
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered && !disabled ? Color.white.opacity(0.11) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovered = $0 }
    }
}
