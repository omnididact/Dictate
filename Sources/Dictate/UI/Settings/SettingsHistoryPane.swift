import SwiftUI

extension SettingsWindowView {
    var historyPane: some View {
        let query = historyQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = query.isEmpty ? appState.history : appState.history.filter {
            $0.text.localizedCaseInsensitiveContains(query) ||
            ($0.enhanced?.text.localizedCaseInsensitiveContains(query) ?? false)
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                paneHeader("History")
                Spacer()
                if !appState.history.isEmpty {
                    Button {
                        confirmClear = true
                    } label: {
                        Label("Clear all", systemImage: "trash")
                            .font(.system(size: 11))
                    }
                    .controlSize(.small)
                    .popover(isPresented: $confirmClear, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Delete all transcripts?")
                                .font(.system(size: 12, weight: .semibold))
                            HStack(spacing: 8) {
                                Button("Cancel") { confirmClear = false }
                                    .controlSize(.small)
                                Button("Delete all", role: .destructive) {
                                    confirmClear = false
                                    historyQuery = ""
                                    appState.clearHistory()
                                }
                                .controlSize(.small)
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                            }
                        }
                        .padding(12)
                    }
                }
            }

            Text("Dictate keeps your last \(AppState.historyLimit) dictations. Copy anything older you want to save.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.62))

            if appState.history.isEmpty {
                SettingsGroup {
                    SettingsRow(showDivider: false) {
                        Text("Your recent dictations will appear here.")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.50))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }
                }
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.45))
                    TextField("Search transcripts", text: $historyQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !historyQuery.isEmpty {
                        Button { historyQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
                }

                if matches.isEmpty {
                    SettingsGroup {
                        SettingsRow(showDivider: false) {
                            Text("No matching transcripts.")
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.50))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 16)
                        }
                    }
                } else {
                    let lastMatchID = matches.last?.id
                    SettingsGroup {
                        ForEach(matches) { entry in
                            SettingsRow(showDivider: entry.id != lastMatchID) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(verbatim: entry.enhanced?.text ?? entry.text)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .lineLimit(3)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    HStack(spacing: 8) {
                                        Text(AppState.formattedTimestamp(entry.timestamp))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.white.opacity(0.62))
                                        if let dur = AppState.formattedDuration(entry.audioDuration) {
                                            Text("· \(dur)")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.white.opacity(0.62))
                                        }
                                        if entry.enhanced != nil {
                                            Text("Enhanced")
                                                .font(.system(size: 9.5, weight: .medium))
                                                .foregroundStyle(DictateTheme.prompt)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(DictateTheme.prompt.opacity(0.14), in: Capsule())
                                        }
                                        Spacer()
                                        let isCopied = copiedID == entry.id
                                        Button(isCopied ? "Copied" : "Copy") {
                                            if entry.enhanced != nil {
                                                appState.copyEnhanced(entry)
                                            } else {
                                                appState.copyEntry(entry)
                                            }
                                            copiedID = entry.id
                                            Task {
                                                try? await Task.sleep(for: .seconds(1.2))
                                                if copiedID == entry.id { copiedID = nil }
                                            }
                                        }
                                        .controlSize(.mini)

                                        Button("Paste") {
                                            appState.pasteEntry(entry, enhanced: entry.enhanced != nil)
                                        }
                                        .controlSize(.mini)

                                        Button {
                                            appState.openPrompt(entry)
                                        } label: {
                                            Image(systemName: "sparkles")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(DictateTheme.prompt)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(!appState.canOpenPrompt)
                                        .help("Enhance prompt")

                                        Button {
                                            appState.deleteEntry(entry)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.white.opacity(0.62))
                                        }
                                        .buttonStyle(.plain)
                                        .help("Delete entry")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
