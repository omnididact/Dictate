import SwiftUI

extension SettingsWindowView {
    var generalPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            paneHeader("General")

            if appState.autoPaste && !appState.hasAutoPastePermission {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(DictateTheme.attention)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Typing is off")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("Dictate needs Accessibility permission to type into other apps. Until then, text is only copied. Already on? Select Dictate in the list, click −, then add it again.")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.72))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("Fix") { appState.openAccessibilitySettings() }
                        .controlSize(.small)
                }
                .padding(12)
                .background(DictateTheme.attention.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(DictateTheme.attention.opacity(0.35), lineWidth: 0.75)
                }
            }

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
                            Text(isListening ? "Stop dictation" : "Dictate into last app")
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
                    .help("Starts dictation for the app you used before opening Settings. Press \(appState.shortcut.displayLabel) in any app to dictate there.")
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
                            .fixedSize(horizontal: false, vertical: true)
                        if appState.launchAtLoginNeedsApproval {
                            Spacer()
                            Button("Open Login Items") { appState.openLoginItemsSettings() }
                                .controlSize(.small)
                        }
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
