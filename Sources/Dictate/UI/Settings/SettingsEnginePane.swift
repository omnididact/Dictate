import SwiftUI

extension SettingsWindowView {
    var enginePane: some View {
        VStack(alignment: .leading, spacing: 14) {
            paneHeader("Local engine")

            sectionHeader("Speech model")
            SettingsGroup {
                let hasModelError: Bool = {
                    if case .error = appState.modelStatus { return true }
                    return false
                }()
                SettingsRow {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("NVIDIA Parakeet TDT 0.6B v2")
                        Text({
                            switch appState.modelStatus {
                            case .downloading(let progress):
                                "Downloading · \(Int(progress * 100))% of \(ModelDownload.totalBytes / 1_000_000) MB"
                            case .standby: "Unloaded to save memory · reloads on next dictation"
                            default: "CoreML · Apple Neural Engine · 100% on-device"
                            }
                        }())
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.64))
                    }
                    Spacer()
                    Button("Reveal") {
                        appState.revealModelInFinder()
                    }
                    .controlSize(.small)
                }

                SettingsRow {
                    Text("Unload when idle")
                    Spacer()
                    Picker("", selection: $appState.idleUnloadOption) {
                        ForEach(IdleUnloadOption.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }

                SettingsRow(showDivider: hasModelError) {
                    Text("Model directory")
                    Spacer(minLength: 12)
                    Text(appState.modelPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if case .error(let message) = appState.modelStatus {
                    SettingsRow(showDivider: false) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(message)
                                .font(.system(size: 11))
                                .foregroundStyle(DictateTheme.failure)
                            Button("Retry model") { appState.loadAndWarmModel() }
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
    }
}
