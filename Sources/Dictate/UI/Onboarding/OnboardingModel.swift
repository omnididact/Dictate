import AppKit
import Observation

@Observable
@MainActor
final class OnboardingModel {
    let appState: AppState
    var flow: OnboardingFlow {
        didSet { syncPracticeState() }
    }
    var transcript: String?
    var onFinish: (() -> Void)?
    @ObservationIgnored var downloadAnchor: (date: Date, progress: Double)?
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var tryTask: Task<Void, Never>?

    init(appState: AppState, checks: OnboardingChecks? = nil) {
        self.appState = appState
        flow = OnboardingFlow(checks ?? OnboardingChecks())
        if checks == nil { refresh() }
    }

    func refresh() {
        var checks = flow.checks
        checks.seenWelcome = appState.defaults.bool(forKey: AppState.Keys.seenOnboardingWelcome)
        checks.microphone = AudioRecorder.microphoneAuthorization
        checks.accessibility = TextInjector.canAutoPaste
        checks.copyOnly = appState.outputMode == .copyOnly
        checks.modelReady = appState.modelDownloadProgress == nil && !appState.isModelMissing
        if checks != flow.checks { flow.update(checks) }
    }

    func start() {
        appState.previousApplication = nil
        if appState.isModelMissing { appState.loadAndWarmModel() }
        refresh()
        flow.select(flow.checks.frontier)
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        syncPracticeState()
    }

    func modelStatusChanged(_ status: ModelStatus) {
        if case .downloading(let progress) = status { noteDownload(progress) }
        if poll != nil { refresh() }
    }

    func stop() {
        poll?.cancel()
        poll = nil
        appState.practiceDictationActive = false
    }

    /// Skips Accessibility for now: dictations are copied instead of typed.
    func useCopyOnly() {
        appState.outputMode = .copyOnly
        refresh()
        if flow.current == .accessibility { flow.select(flow.checks.frontier) }
    }

    private func syncPracticeState() {
        let practicing = poll != nil && flow.current == .tryIt
        if appState.practiceDictationActive != practicing { appState.practiceDictationActive = practicing }
    }

    func finishWelcome() {
        appState.defaults.set(true, forKey: AppState.Keys.seenOnboardingWelcome)
        refresh()
        if flow.current == .welcome { flow.select(.microphone) }
    }

    func next() { flow.select(flow.current.next) }

    func retryDownload() {
        downloadAnchor = nil
        appState.loadAndWarmModel()
    }

    func dictationChanged(_ state: DictationState) {
        guard flow.current == .tryIt, case .completed(let entry, _) = state else { return }
        transcript = entry.text
        tryTask?.cancel()
        tryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self else { return }
            var checks = flow.checks
            checks.tried = true
            flow.update(checks)
        }
    }

    func noteDownload(_ progress: Double) {
        if let anchor = downloadAnchor, anchor.progress <= progress { return }
        downloadAnchor = (Date(), progress)
    }

    func secondsLeft(at progress: Double, now: Date = Date()) -> TimeInterval? {
        guard let anchor = downloadAnchor, progress - anchor.progress > 0.01 else { return nil }
        let elapsed = now.timeIntervalSince(anchor.date)
        guard elapsed > 2 else { return nil }
        return elapsed / (progress - anchor.progress) * (1 - progress)
    }
}
