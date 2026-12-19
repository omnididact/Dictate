import SwiftUI

extension SettingsWindowView {
    var enhancePane: some View {
        VStack(alignment: .leading, spacing: 14) {
            paneHeader("Enhance prompt")

            sectionHeader("Provider")
            SettingsGroup {
                SettingsRow {
                    Text("Provider")
                    Spacer()
                    Picker("", selection: $appState.promptProvider) {
                        ForEach(PromptProvider.allCases) { provider in
                            Text(appState.availablePromptProviders.contains(provider) ? provider.name : "\(provider.name) (not installed)")
                                .tag(provider)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsRow {
                    Text("Model")
                    Spacer()
                    Picker("", selection: $appState.promptModel) {
                        ForEach(appState.promptModelChoices, id: \.self) { Text(PromptProvider.modelName($0)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsRow {
                    Text("Effort")
                    Spacer()
                    Picker("", selection: $appState.promptEffort) {
                        ForEach(appState.promptEffortChoices, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsRow {
                    Text("Prompt style")
                    Spacer()
                    Picker("", selection: $appState.promptStyle) {
                        ForEach(PromptStyle.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                let showProviderMissing = !appState.isSelectedProviderAvailable
                SettingsRow(showDivider: showProviderMissing) {
                    Text("Shortcuts")
                    Spacer()
                    HStack(spacing: 5) {
                        Text(appState.shortcut.enhanceLabel)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.84))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Text("or")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.62))
                        Text(DictationKeyboard.promptShortcut)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.84))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                if showProviderMissing {
                    SettingsRow(showDivider: false) {
                        Text("Install the \(appState.promptProvider.name) CLI or switch providers.")
                            .font(.system(size: 11))
                            .foregroundStyle(DictateTheme.attention)
                    }
                }
            }

            sectionHeader("Behavior")
            SettingsGroup {
                SettingsRow {
                    detailToggle("Adapt to active app", detail: "Adjusts rewrite style for code editors, email, and chat.", isOn: $appState.contextualEnhance)
                }
                SettingsRow {
                    detailToggle("Fallback to \(appState.promptProvider.alternate.name)", detail: "Retries automatically if the primary provider is unavailable.", isOn: $appState.fallbackPromptProvider)
                }
                SettingsRow(showDivider: false) {
                    detailToggle("Show streamed text in pill", detail: "Displays live words in the pill while recording an enhanced prompt.", isOn: $appState.showEnhanceStreamInPill)
                }
            }
        }
    }
}
