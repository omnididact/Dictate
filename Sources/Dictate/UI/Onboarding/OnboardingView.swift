import SwiftUI

struct OnboardingView: View {
    let model: OnboardingModel

    var body: some View {
        HStack(spacing: 0) {
            OnboardingRail(model: model)
                .frame(width: 190)
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 0.75)
            OnboardingPane(model: model, step: model.flow.current)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 680, height: 460)
        .background(DictateTheme.surface)
        .background { OnboardingObserver(model: model, appState: model.appState) }
        .environment(\.colorScheme, .dark)
    }
}

private struct OnboardingObserver: View {
    let model: OnboardingModel
    let appState: AppState

    var body: some View {
        Color.clear
            .onChange(of: appState.modelStatus, initial: true) { _, status in
                model.modelStatusChanged(status)
            }
            .onChange(of: appState.dictationState) { _, state in
                model.dictationChanged(state)
            }
    }
}

private struct OnboardingRail: View {
    let model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 9) {
                DictateBrandIcon(size: 24)
                Text("Dictate")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.top, 40)
            .padding(.horizontal, 4)
            .padding(.bottom, 12)

            ForEach(OnboardingStep.allCases) { step in
                OnboardingStepRow(model: model, step: step, state: model.flow.state(of: step), mark: mark(for: step))
            }

            Spacer(minLength: 0)

            DownloadMeter(appState: model.appState)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
    }

    private func mark(for step: OnboardingStep) -> StepMark {
        let checks = model.flow.checks
        if checks.isDone(step) { return .done }
        switch step {
        case .microphone where checks.microphoneDenied: return .attention
        case .model: return model.appState.model.downloadError == nil ? .spinner : .attention
        default: return .none
        }
    }
}

enum StepMark: Equatable {
    case none, done, attention, spinner
}

private struct OnboardingStepRow: View {
    let model: OnboardingModel
    let step: OnboardingStep
    let state: OnboardingStepState
    let mark: StepMark

    var body: some View {
        Button {
            model.flow.select(step)
        } label: {
            HStack(spacing: 10) {
                StepMarkView(mark: mark)
                Text(step.title)
                    .font(.system(size: 12.5, weight: state == .current ? .medium : .regular))
                    .foregroundStyle(state == .current ? .white : .white.opacity(0.62))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                if state == .current {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(DictateTheme.processing)
                        .opacity(0.25)
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(state == .locked)
        .opacity(state == .locked ? 0.4 : 1)
    }
}

private struct StepMarkView: View {
    let mark: StepMark

    var body: some View {
        ZStack {
            switch mark {
            case .none:
                Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1.5)
            case .done:
                Circle().fill(DictateTheme.success)
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.black)
            case .attention:
                Circle().fill(DictateTheme.attention)
                Text("!")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.black)
            case .spinner:
                Spinner()
            }
        }
        .frame(width: 18, height: 18)
    }
}

struct Spinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let turn = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(DictateTheme.processing, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .padding(0.75)
                .rotationEffect(.degrees(turn * 360))
        }
        .accessibilityLabel("Downloading")
    }
}

private struct DownloadMeter: View {
    let appState: AppState

    var body: some View {
        switch appState.modelStatus {
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 5) {
                Text("Voice model")
                HStack {
                    Text("\(megabytes(progress)) of \(megabytes(1)) MB")
                    Spacer(minLength: 4)
                    Text(percent(progress))
                }
                .monospacedDigit()
                ProgressBar(progress: progress, height: 5)
                    .padding(.top, 1)
            }
            .foregroundStyle(.white.opacity(0.56))
            .font(.system(size: 11))
            .padding(.horizontal, 4)
        case .error:
            VStack(alignment: .leading, spacing: 5) {
                Text("Voice model").foregroundStyle(.white.opacity(0.56))
                Text("Download stopped").foregroundStyle(DictateTheme.attention)
            }
            .font(.system(size: 11))
            .padding(.horizontal, 4)
        default:
            Text("Voice model ready")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.56))
                .padding(.horizontal, 4)
        }
    }
}

private struct ProgressBar: View {
    let progress: Double
    let height: CGFloat

    var body: some View {
        Capsule()
            .fill(Color.white.opacity(0.12))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(DictateTheme.processing)
                        .frame(width: proxy.size.width * min(max(progress, 0), 1))
                }
            }
            .frame(height: height)
            .animation(.linear(duration: 0.2), value: progress)
    }
}

private func megabytes(_ fraction: Double) -> Int {
    Int((Double(ModelDownload.totalBytes) * fraction / 1_000_000).rounded())
}

private func percent(_ fraction: Double) -> String {
    "\(Int((fraction * 100).rounded(.down)))%"
}

private struct OnboardingPane: View {
    let model: OnboardingModel
    let step: OnboardingStep

    private var appState: AppState { model.appState }
    private var checks: OnboardingChecks { model.flow.checks }
    private var key: String { appState.shortcut.displayLabel }
    private var holds: Bool { appState.activationMode == .hold }
    private var keyText: Text { Text(key).bold().foregroundStyle(.white) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
            content
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.62))
                .frame(maxWidth: 400, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                if step != .welcome && step != .done {
                    Text("Step \(step.rawValue) of 4")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.56))
                }
                Spacer()
                actions
            }
        }
        .padding(.top, 44)
        .padding(.horizontal, 32)
        .padding(.bottom, 24)
    }

    private var title: String {
        switch step {
        case .welcome: "Talk instead of type."
        case .microphone: "Let Dictate hear you."
        case .accessibility: "Let Dictate type for you."
        case .model: checks.modelReady ? "The voice model is ready." : "Getting the voice model."
        case .tryIt: "Try it."
        case .done: "You’re set."
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome:
            VStack(alignment: .leading, spacing: 14) {
                Text("\(holds ? "Hold" : "Press") \(keyText), speak, and your words appear in whatever app you’re using. Everything runs on this Mac. No account, no cloud.")
                if !checks.modelReady {
                    Text("The voice model has started downloading in the background, so setup takes about a minute.")
                }
            }
        case .microphone:
            if checks.microphoneDenied {
                Text("Microphone access is off. Turn on Dictate in System Settings › Privacy & Security › Microphone, then come back.")
            } else if checks.isDone(.microphone) {
                Text("Dictate can hear you. Audio is processed on this Mac and never sent anywhere.")
            } else {
                Text("macOS will ask for microphone access. Audio is processed on this Mac and never sent anywhere.")
            }
        case .accessibility:
            VStack(alignment: .leading, spacing: 14) {
                Text("Accessibility lets Dictate put text into the field you’re typing in. Without it, Dictate can only copy text to your clipboard.")
                if checks.accessibility {
                    Text("Dictate is switched on.")
                } else if checks.copyOnly {
                    Text("You chose Copy only, so dictations go to the clipboard. Turn on Dictate here anytime to have it type for you.")
                } else {
                    Text("This page ticks off on its own once you switch Dictate on.")
                    Text("Already on? Select Dictate in the list, click −, then add it again.")
                        .font(.system(size: 12.5))
                }
            }
        case .model:
            ModelStepContent(model: model)
        case .tryIt:
            VStack(alignment: .leading, spacing: 8) {
                if holds {
                    Text("Hold \(keyText) and read this out loud:")
                } else {
                    Text("Press \(keyText), read this out loud, then press it again:")
                }
                Text("“This is my first dictation, and it never left my Mac.”")
                    .italic()
                    .foregroundStyle(.white)
                PracticeField(model: model, placeholder: "\(holds ? "Hold" : "Press") \(key) and say something…")
                    .padding(.top, 6)
            }
        case .done:
            VStack(alignment: .leading, spacing: 14) {
                Text("Dictate lives in the menu bar. A few things worth knowing:")
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                    cheatRow(holds ? "Hold \(key)" : key, holds ? "Talk, release to finish" : "Press to talk, press again to finish")
                    cheatRow(appState.shortcut.enhanceLabel, "Turn what you say into an AI prompt")
                    cheatRow(appState.shortcut.undoLabel, "Undo the last paste")
                    cheatRow("“scratch that”", "Remove the last sentence")
                    cheatRow("“replace that with …”", "Swap the last thing you said")
                }
                .font(.system(size: 12))
                Text("Right-click the menu bar icon to open this guide again.")
                    .font(.system(size: 12))
            }
        }
    }

    private func cheatRow(_ keys: String, _ detail: String) -> some View {
        GridRow {
            KeyCapView(label: keys)
            Text(detail).foregroundStyle(.white.opacity(0.85))
        }
    }

    @ViewBuilder private var actions: some View {
        switch step {
        case .welcome:
            Button("Get started") { model.finishWelcome() }
                .buttonStyle(OnboardingButtonStyle(primary: true))
        case .microphone:
            if checks.isDone(.microphone) {
                continueButton
            } else if checks.microphoneDenied {
                Button("Open System Settings") { appState.openMicrophoneSettings() }
                    .buttonStyle(OnboardingButtonStyle(primary: true))
            } else {
                Button("Allow microphone") { appState.requestMicrophonePermission() }
                    .buttonStyle(OnboardingButtonStyle(primary: true))
            }
        case .accessibility:
            if checks.isDone(.accessibility) {
                continueButton
            } else {
                HStack(spacing: 8) {
                    Button("Use Copy only for now") { model.useCopyOnly() }
                        .buttonStyle(OnboardingButtonStyle(primary: false))
                    Button("Open Accessibility settings") {
                        TextInjector.requestAccessibilityPrompt()
                        appState.openAccessibilitySettings()
                    }
                    .buttonStyle(OnboardingButtonStyle(primary: true))
                }
            }
        case .model:
            if appState.model.downloadError != nil {
                Button("Retry") { model.retryDownload() }
                    .buttonStyle(OnboardingButtonStyle(primary: true))
            } else {
                continueButton.disabled(!checks.modelReady)
            }
        case .tryIt:
            Button(checks.tried ? "Nice. Continue" : "Waiting for you") { model.next() }
                .buttonStyle(OnboardingButtonStyle(primary: true))
                .disabled(!checks.tried)
        case .done:
            Button("Start dictating") { model.onFinish?() }
                .buttonStyle(OnboardingButtonStyle(primary: true))
        }
    }

    private var continueButton: some View {
        Button("Continue") { model.next() }
            .buttonStyle(OnboardingButtonStyle(primary: true))
    }
}

private struct ModelStepContent: View {
    let model: OnboardingModel

    var body: some View {
        switch model.appState.modelStatus {
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 8) {
                Text("NVIDIA Parakeet downloads once, then works offline.")
                HStack {
                    Text("\(megabytes(progress)) of \(megabytes(1)) MB")
                    Spacer()
                    Text(timeLeft(progress))
                }
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.top, 8)
                ProgressBar(progress: progress, height: 8)
            }
        case .error(let message):
            VStack(alignment: .leading, spacing: 10) {
                Text("The download stopped. Retry picks up where it left off.")
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(DictateTheme.attention)
            }
        default:
            Text("NVIDIA Parakeet is ready. It runs on your Mac’s Neural Engine.")
        }
    }

    private func timeLeft(_ progress: Double) -> String {
        guard let seconds = model.secondsLeft(at: progress) else { return percent(progress) }
        let remaining = seconds < 60
            ? "about \(max(1, Int(seconds.rounded()))) s left"
            : "about \(Int((seconds / 60).rounded())) min left"
        return "\(percent(progress)) · \(remaining)"
    }
}

private struct PracticeField: View {
    let model: OnboardingModel
    let placeholder: String

    var body: some View {
        let listening = model.appState.dictationState == .listening
        let text = listening ? model.appState.liveTranscript : model.transcript ?? ""
        let waiting = !model.flow.checks.tried
        HStack(alignment: .top, spacing: 0) {
            if text.isEmpty && !listening {
                Text(placeholder).foregroundStyle(.white.opacity(0.35))
            } else {
                Text(text).foregroundStyle(.white)
            }
            if listening {
                RoundedRectangle(cornerRadius: 1)
                    .fill(DictateTheme.processing)
                    .frame(width: 1.5, height: 16)
                    .padding(.leading, 2)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(waiting ? DictateTheme.processing.opacity(0.6) : Color.white.opacity(0.14), lineWidth: 1)
        }
        .background {
            if waiting {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(DictateTheme.processing.opacity(0.15), lineWidth: 3)
                    .padding(-1.5)
            }
        }
    }
}

private struct KeyCapView: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .frame(minWidth: 26, minHeight: 22)
            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.2), lineWidth: 1)
            }
    }
}

private struct OnboardingButtonStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(primary ? .black : .white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                primary ? Color.white : Color.white.opacity(0.12),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.35)
            .contentShape(Rectangle())
    }
}
