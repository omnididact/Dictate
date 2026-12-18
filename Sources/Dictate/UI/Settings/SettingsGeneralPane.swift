import SwiftUI

extension SettingsWindowView {
    var generalPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            paneHeader("General")

            HStack(spacing: 15) {
                DictateBrandIcon(size: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Dictate")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Fast, local voice dictation for Mac.")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.62))
                    let isListening = appState.dictationState == .listening
                    Button {
                        appState.toggleRecording()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isListening ? "stop.fill" : "play.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(isListening ? "Stop dictation" : "Test dictation")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background {
                            Capsule().fill(DictateTheme.processing).opacity(0.28)
                            Capsule().strokeBorder(Color.white.opacity(0.36), lineWidth: 0.75)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(appState.dictationState == .transcribing || appState.promptActive)
                    .padding(.top, 4)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white.opacity(0.038))
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
            }

            sectionHeader("Startup")
            SettingsGroup {
                SettingsRow {
                    Toggle("Open at login", isOn: $appState.launchAtLogin)
                        .toggleStyle(NativeDarkSwitch())
                }
                if let loginError = appState.launchAtLoginError {
                    SettingsRow {
                        Text(loginError)
                            .font(.system(size: 11))
                            .foregroundStyle(DictateTheme.attention)
                    }
                }
                SettingsRow(showDivider: false) {
                    Toggle("Hide pill when idle", isOn: $appState.autoHidePillWhenIdle)
                        .toggleStyle(NativeDarkSwitch())
                }
            }

            sectionHeader("Updates")
            SettingsGroup {
                SettingsRow(showDivider: false) {
                    Toggle("Install updates automatically", isOn: $appState.installUpdatesAutomatically)
                        .toggleStyle(NativeDarkSwitch())
                    Spacer()
                    Button("Check Now") { Updates.controller.checkForUpdates(nil) }
                        .controlSize(.small)
                }
            }

            sectionHeader("Floating pill")
            SettingsGroup {
                SettingsRow {
                    Text("Pill position")
                    Spacer()
                    Button("Reset to default") {
                        appState.onResetPillPosition?()
                    }
                    .controlSize(.small)
                }
                SettingsRow {
                    Toggle("Subtle sound cues", isOn: $appState.soundCues)
                        .toggleStyle(NativeDarkSwitch())
                }
                SettingsRow(showDivider: false) {
                    Toggle("Trackpad haptics", isOn: $appState.haptics)
                        .toggleStyle(NativeDarkSwitch())
                }
            }
        }
    }
}
