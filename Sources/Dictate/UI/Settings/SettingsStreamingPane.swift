import SwiftUI

extension SettingsWindowView {
    var streamingPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            paneHeader("Output")

            sectionHeader("Delivery")
            SettingsGroup {
                let showStreamingPace = appState.outputMode == .streamLive
                let showAccessibilityNotice = appState.autoPaste && !appState.hasAutoPastePermission
                SettingsRow(showDivider: showStreamingPace || showAccessibilityNotice) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Output mode")
                        Text(outputModeDetail(appState.outputMode))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.64))
                    }
                    Spacer()
                    Picker("", selection: $appState.outputMode) {
                        ForEach(DictationOutputMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }

                if showStreamingPace {
                    SettingsRow(showDivider: showAccessibilityNotice) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Typing pace")
                            Text(paceDetail(appState.streamingCommitMode))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.64))
                        }
                        Spacer()
                        Picker("", selection: $appState.streamingCommitMode) {
                            ForEach(StreamingCommitMode.allCases) { pace in
                                Text(pace.label).tag(pace)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }

                if showAccessibilityNotice {
                    SettingsRow(showDivider: false) {
                        Button("Typing is off — open Accessibility settings to allow it") {
                            appState.openAccessibilitySettings()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(DictateTheme.attention)
                    }
                }
            }

            sectionHeader("Targeting & editing")
            SettingsGroup {
                if appState.autoPaste {
                    SettingsRow {
                        detailToggle("Auto-focus text field", detail: "If no text box is selected, Dictate clicks into the obvious one, such as a chat box.", isOn: $appState.autoFocusField)
                    }
                    SettingsRow {
                        detailToggle("Lock to starting app by default", detail: "Keeps typing into the app where you started, even if you click elsewhere. Change it anytime with the lock on the pill.", isOn: $appState.lockTargetByDefault)
                    }
                }
                SettingsRow(showDivider: false) {
                    detailToggle("Voice corrections", detail: "Say “scratch that”, “replace that with”, or “actually make it”.", isOn: $appState.voiceCorrections)
                }
            }
        }
    }

    private func outputModeDetail(_ mode: DictationOutputMode) -> String {
        switch mode {
        case .streamLive: "Words appear in the text box as you speak."
        case .pasteOnStop: "Shows your words in the pill, then pastes everything when you stop."
        case .copyOnly: "Copies to the clipboard. Dictate never types into other apps."
        }
    }

    private func paceDetail(_ pace: StreamingCommitMode) -> String {
        switch pace {
        case .wordByWord: "Types each word shortly after you say it."
        case .bySentence: "Waits for the end of each sentence, for more accurate text."
        }
    }
}
