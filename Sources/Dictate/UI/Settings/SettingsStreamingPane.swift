import SwiftUI

extension SettingsWindowView {
    var streamingPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            paneHeader("Streaming")

            sectionHeader("Delivery")
            SettingsGroup {
                let showStreamingPace = appState.outputMode == .streamLive
                let showAccessibilityNotice = appState.autoPaste && !appState.hasAutoPastePermission
                SettingsRow(showDivider: showStreamingPace || showAccessibilityNotice) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Output mode")
                        Text(appState.outputMode.description)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.48))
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
                            Text("Streaming pace")
                            Text(appState.streamingCommitMode.description)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.48))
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
                        Button("Open Accessibility Settings to enable typing") {
                            TextInjector.openAccessibilitySettings()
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
                        detailToggle("Auto-focus text field", detail: "Focuses an unmistakable input when none is selected.", isOn: $appState.autoFocusField)
                    }
                    SettingsRow {
                        detailToggle("Lock to starting app by default", detail: "Pins dictation to where you start (toggle anytime on pill).", isOn: $appState.lockTargetByDefault)
                    }
                }
                SettingsRow(showDivider: false) {
                    detailToggle("Voice corrections", detail: "Say “scratch that”, “replace that with”, or “actually make it”.", isOn: $appState.voiceCorrections)
                }
            }
        }
    }
}
