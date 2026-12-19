import SwiftUI

struct PromptReviewView: View {
    @Bindable var appState: AppState
    let review: PromptReview

    private var revision: PromptRevision? { review.entry.enhanced }

    private var actionTitle: String {
        if appState.selection != nil { return review.isDraft ? "Enhance" : appState.autoPaste ? "Replace" : "Copy" }
        if review.isDraft { return "Enhance with \(appState.promptProvider.name)" }
        if review.failure != nil { return appState.autoPaste ? "Insert original" : "Copy original" }
        return appState.autoPaste ? "Insert" : "Copy"
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                DictateIcon("sparkles").foregroundStyle(DictateTheme.prompt)
                Text(appState.selection != nil ? "Selection" : review.isDraft ? "Clipboard" : "Prompt").fontWeight(.semibold)
                    .fixedSize()
                badgeMenu("\(appState.promptProvider.name) · \(PromptProvider.modelName(appState.promptModel))") {
                    Picker("Provider", selection: retrying(\.promptProvider)) {
                        ForEach(PromptProvider.allCases) { provider in
                            Text(appState.availablePromptProviders.contains(provider) ? provider.name : "\(provider.name) (not installed)")
                                .tag(provider)
                        }
                    }
                    .pickerStyle(.inline)
                    Picker("Model", selection: retrying(\.promptModel)) {
                        ForEach(appState.promptModelChoices, id: \.self) { Text(PromptProvider.modelName($0)).tag($0) }
                    }
                    Picker("Effort", selection: retrying(\.promptEffort)) {
                        ForEach(appState.promptEffortChoices, id: \.self) { Text($0).tag($0) }
                    }
                }
                .help(review.isDraft ? "Provider, model and effort" : "Change provider, model or effort and retry")

                badgeMenu(review.isDraft ? appState.promptStyle.rawValue : (revision?.style.rawValue ?? appState.promptStyle.rawValue)) {
                    Picker("Style", selection: retrying(\.promptStyle)) {
                        ForEach(PromptStyle.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
                .help(review.isDraft ? "Prompt style" : "Change prompt style and retry")

                Spacer()
                Button { appState.dismissPrompt() } label: {
                    DictateIcon("xmark").frame(width: 26, height: 26).contentShape(Circle())
                }
                .buttonStyle(ReviewSubtleButtonStyle())
                .help("Dismiss (Esc)")
                .accessibilityLabel("Dismiss prompt")
            }
            .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))

            if revision != nil {
                HStack(spacing: 2) {
                    tab("Enhanced", original: false)
                    tab("Original", original: true)
                }
                .padding(3)
                .background(.white.opacity(0.07), in: Capsule())
            }
            if let failure = review.failure {
                Text(failure).foregroundStyle(DictateTheme.attention)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                Text(verbatim: review.text(original: appState.showOriginalPrompt))
                    .lineLimit(nil)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 2)
            }
            .id(appState.showOriginalPrompt)
            .frame(maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                if review.isDraft {
                    if appState.selection != nil {
                        Button { appState.toggleRecording() } label: {
                            DictateLabel("Speak edit", systemImage: "mic.fill")
                        }
                        .buttonStyle(ReviewSubtleButtonStyle())
                        .help("Press \(appState.shortcut.displayLabel) and describe the change")
                    } else {
                        Button("Cancel") { appState.dismissPrompt() }
                            .buttonStyle(ReviewSubtleButtonStyle())
                    }
                    Spacer()
                } else {
                    Button { appState.retryPrompt() } label: {
                        DictateLabel("Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(ReviewSubtleButtonStyle())
                    .help("Rewrite the original with \(appState.promptProvider.name) (⌘R)")
                    Spacer()
                    if appState.autoPaste {
                        Button("Copy") { appState.acceptPrompt(copyOnly: true) }
                            .buttonStyle(ReviewSubtleButtonStyle())
                            .help("Copy selected version (⌘C)")
                    }
                }
                Button {
                    appState.confirmPrompt()
                } label: {
                    HStack(spacing: 6) {
                        Text(actionTitle)
                        if review.failure == nil {
                            Text("↵").opacity(0.65)
                        }
                    }
                }
                .buttonStyle(ReviewPrimaryButtonStyle())
                .help(review.failure == nil
                    ? "\(actionTitle) (Return or \(DictationKeyboard.promptShortcut))"
                    : "\(actionTitle) — the rewrite failed, so this uses your original text")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .buttonStyle(.plain)
    }

    private func retrying<Value>(_ keyPath: ReferenceWritableKeyPath<AppState, Value>) -> Binding<Value> {
        Binding(get: { appState[keyPath: keyPath] }, set: {
            appState[keyPath: keyPath] = $0
            if !review.isDraft { appState.retryPrompt() }
        })
    }

    private func badgeMenu<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        Menu(content: content) {
            Text(title).foregroundStyle(.white.opacity(0.82)).lineLimit(1)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ReviewBadgeButtonStyle())
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tab(_ title: String, original: Bool) -> some View {
        let selected = appState.showOriginalPrompt == original
        return Button {
            appState.showOriginalPrompt = original
        } label: {
            Text(title)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background(.white.opacity(selected ? 0.14 : 0), in: Capsule())
                .contentShape(Capsule())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ReviewPrimaryButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 12)
            .frame(height: 28)
            .foregroundStyle(.black)
            .background(.white.opacity(configuration.isPressed ? 0.82 : hovered ? 0.92 : 1.0), in: Capsule())
            .contentShape(Capsule())
            .onHover { hovered = $0 }
    }
}

private struct ReviewSubtleButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(.white.opacity(configuration.isPressed ? 0.18 : hovered ? 0.10 : 0), in: Capsule())
            .contentShape(Capsule())
            .onHover { hovered = $0 }
    }
}

private struct ReviewBadgeButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.white.opacity(configuration.isPressed ? 0.22 : hovered ? 0.16 : 0.10), in: Capsule())
            .contentShape(Capsule())
            .onHover { hovered = $0 }
    }
}
