import SwiftUI

struct PromptReviewView: View {
    @Bindable var appState: AppState
    let review: PromptReview

    private var revision: PromptRevision? { review.entry.enhanced }

    private var actionTitle: String {
        if appState.selection != nil { return review.isDraft ? "Enhance" : appState.autoPaste ? "Replace" : "Copy" }
        if review.isDraft { return "Enhance with \(appState.promptProvider.name)" }
        return appState.autoPaste ? "Insert" : "Copy"
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                DictateIcon("sparkles").foregroundStyle(DictateTheme.prompt)
                Text(appState.selection != nil ? "Selected text" : review.isDraft ? "Clipboard preview" : "Prompt").fontWeight(.semibold)
                Button {
                    appState.promptProvider = appState.promptProvider.alternate
                    if !review.isDraft { appState.retryPrompt() }
                } label: {
                    Text(revision?.provider.name ?? appState.promptProvider.name)
                        .foregroundStyle(.white.opacity(0.82))
                }
                .buttonStyle(ReviewBadgeButtonStyle())
                .disabled(!appState.hasAlternateProviderAvailable)
                .help(appState.hasAlternateProviderAvailable
                      ? (review.isDraft
                         ? "Switch provider to \(appState.promptProvider.alternate.name)"
                         : "Switch to \(appState.promptProvider.alternate.name) and retry")
                      : "Using \(appState.promptProvider.name)")

                Button {
                    appState.promptStyle = appState.promptStyle == .code ? .general : .code
                    if !review.isDraft { appState.retryPrompt() }
                } label: {
                    Text(review.isDraft ? appState.promptStyle.rawValue : (revision?.style.rawValue ?? appState.promptStyle.rawValue))
                        .foregroundStyle(.white.opacity(0.82))
                }
                .buttonStyle(ReviewBadgeButtonStyle())
                .help(review.isDraft
                      ? "Switch prompt style (Code / General)"
                      : "Switch prompt style and retry")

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
                        .help("Press Right Option and describe the change")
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
                .help("\(actionTitle) (Return or \(DictationKeyboard.promptShortcut))")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .buttonStyle(.plain)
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
