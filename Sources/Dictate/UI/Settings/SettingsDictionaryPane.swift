import SwiftUI

extension SettingsWindowView {
    var dictionaryPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            paneHeader("Dictionary")

            sectionHeader("Learning & formatting")
            SettingsGroup {
                SettingsRow {
                    detailToggle("Learn corrections", detail: "When you fix the same word soon after dictating it, Dictate remembers the fix.", isOn: $appState.learnCorrections)
                }
                SettingsRow(showDivider: appState.spokenFormattingEnabled) {
                    Toggle("Spoken formatting", isOn: $appState.spokenFormattingEnabled)
                        .toggleStyle(NativeDarkSwitch())
                }
                if appState.spokenFormattingEnabled {
                    SettingsRow(showDivider: false) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Command prefix")
                                Spacer()
                                TextField("literal", text: $appState.spokenFormattingPrefix)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 120)
                            }
                            DisclosureGroup("Available spoken commands") {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Layout: new line, new paragraph, tab, space")
                                    Text("Punctuation: period, comma, question mark, exclamation mark, colon, semicolon")
                                    Text("Casing: camel, pascal, snake, kebab, caps")
                                }
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.54))
                                .padding(.top, 4)
                            }
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                }
            }

            HStack {
                sectionHeader("Custom rules & snippets")
                Spacer()
                Button {
                    appState.dictionary.append(DictionaryEntry())
                } label: {
                    Label("Add rule", systemImage: "plus")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
            }

            if appState.dictionary.isEmpty {
                SettingsGroup {
                    SettingsRow(showDivider: false) {
                        Text("No custom rules yet. Supports {date}, {time}, {clipboard}, and \\n.")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.64))
                    }
                }
            } else {
                let lastRuleID = appState.dictionary.last?.id
                SettingsGroup {
                    ForEach($appState.dictionary) { $entry in
                        SettingsRow(showDivider: entry.id != lastRuleID) {
                            HStack(spacing: 8) {
                                TextField("Heard as", text: $entry.heardAs)
                                    .textFieldStyle(.roundedBorder)
                                Text("→")
                                    .foregroundStyle(.white.opacity(0.62))
                                TextField("Preferred spelling", text: $entry.spelling)
                                    .textFieldStyle(.roundedBorder)
                                let recording = appState.dictionaryVoiceTarget == entry.id
                                Button {
                                    appState.toggleDictionaryVoice(for: entry.id)
                                } label: {
                                    Image(systemName: recording ? "stop.fill" : "mic")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(recording ? DictateTheme.recording : .white.opacity(0.78))
                                }
                                .buttonStyle(.plain)
                                .disabled(appState.dictationState == .transcribing || (appState.dictationState == .listening && !recording))
                                .help(recording ? "Stop recording alias" : "Speak what Dictate hears")

                                Button {
                                    appState.dictionary.removeAll { $0.id == entry.id }
                                } label: {
                                    Image(systemName: "minus.circle")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                                .buttonStyle(.plain)
                                .help("Remove rule")
                            }
                        }
                    }
                }
            }
        }
    }
}
