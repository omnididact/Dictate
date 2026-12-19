import SwiftUI

extension SettingsWindowView {
    var voicePane: some View {
        VStack(alignment: .leading, spacing: 14) {
            paneHeader("Voice & shortcuts")

            sectionHeader("Capture")
            SettingsGroup {
                SettingsRow {
                    ShortcutRecorderView(keyboard: appState.keyboard)
                }
                if !appState.isHotkeyRegistered {
                    SettingsRow {
                        Text("The \(appState.shortcut.displayLabel) shortcut is unavailable. Use the microphone button on the pill to dictate.")
                            .font(.system(size: 11))
                            .foregroundStyle(DictateTheme.attention)
                    }
                }
                SettingsRow(showDivider: appState.activationMode == .toggle) {
                    Text("Shortcut behavior")
                    Spacer()
                    Picker("", selection: $appState.activationMode) {
                        ForEach(ActivationMode.allCases) { mode in
                            Text(mode == .toggle ? "Press to start, press to stop" : "Hold to talk").tag(mode)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if appState.activationMode == .toggle {
                    SettingsRow {
                        Toggle("Press Return to finish and send", isOn: $appState.returnSubmits)
                            .toggleStyle(NativeDarkSwitch())
                    }
                    SettingsRow {
                        Toggle("Hold Space to mute", isOn: $appState.holdSpaceToMute)
                            .toggleStyle(NativeDarkSwitch())
                    }
                    if appState.holdSpaceToMute && !appState.isAccessibilityGranted {
                        SettingsRow {
                            Button("Grant Accessibility for Space to mute") { appState.requestAccessibility() }
                                .buttonStyle(.plain)
                                .foregroundStyle(DictateTheme.attention)
                        }
                    } else if appState.holdSpaceToMute && appState.spaceMuteUnavailable {
                        SettingsRow {
                            Text("Space to mute needs Input Monitoring permission in System Settings.")
                                .font(.system(size: 11))
                                .foregroundStyle(DictateTheme.attention)
                        }
                    }
                    SettingsRow(showDivider: false) {
                        Text("Stop after silence")
                        Spacer()
                        Picker("", selection: $appState.pauseDelay) {
                            Text("Off").tag(0.0)
                            ForEach([1.5, 2.0, 3.0, 5.0], id: \.self) { seconds in
                                Text("\(seconds.formatted()) seconds").tag(seconds)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }

            sectionHeader("Microphone & isolation")
            SettingsGroup {
                SettingsRow {
                    Text("Microphone")
                    Spacer()
                    Picker("", selection: $appState.selectedInputUID) {
                        Text("System Default").tag(String?.none)
                        if let uid = appState.selectedInputUID,
                           !appState.availableInputs.contains(where: { $0.uid == uid }) {
                            Text("Unavailable (Default)").tag(Optional(uid))
                        }
                        ForEach(appState.availableInputs) { dev in
                            Text(dev.name).tag(Optional(dev.uid))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 210, alignment: .trailing)
                }

                SettingsRow {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Background noise filter")
                                Text(appState.proximityMode.description)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.white.opacity(0.64))
                            }
                            Spacer()
                            Picker("", selection: $appState.proximityMode) {
                                ForEach(MicProximityMode.allCases) { mode in
                                    if mode != .calibrated || appState.calibratedVoiceDB != nil {
                                        Text(mode.label).tag(mode)
                                    }
                                }
                            }
                            .labelsHidden()
                            .fixedSize()

                            Button(appState.isCalibratingVoice ? "Stop" : "Calibrate") {
                                if appState.isCalibratingVoice {
                                    appState.cancelVoiceCalibration()
                                } else {
                                    appState.startVoiceCalibration()
                                }
                            }
                            .controlSize(.small)
                            .disabled(appState.dictationState == .listening || appState.dictationState == .transcribing)
                        }

                        if appState.isCalibratingVoice {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Speak normally for 3 seconds…")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.white.opacity(0.84))
                                    Spacer()
                                    Text("\(Int((appState.calibrationProgress * 100).rounded()))%")
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                                GeometryReader { bar in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(.white.opacity(0.10))
                                        Capsule()
                                            .fill(DictateTheme.processing)
                                            .frame(width: max(4, bar.size.width * CGFloat(appState.calibrationLevel)))
                                            .animation(.easeOut(duration: 0.08), value: appState.calibrationLevel)
                                    }
                                }
                                .frame(height: 5)
                            }
                        } else if let msg = appState.calibrationMessage {
                            Text(msg)
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.58))
                        }
                    }
                }

                SettingsRow(showDivider: false) {
                    Toggle("Pause media while dictating", isOn: $appState.pauseMediaWhileDictating)
                        .toggleStyle(NativeDarkSwitch())
                }
            }
        }
    }
}
