import AppKit
import SwiftUI
import Testing
@testable import Dictate

@MainActor
struct OnboardingTests {
    private let allSet = OnboardingChecks(seenWelcome: true, microphone: .authorized, accessibility: true, modelReady: true)

    @Test func freshInstallStartsAtWelcomeWithEverythingElseLocked() {
        let flow = OnboardingFlow(OnboardingChecks())
        #expect(flow.current == .welcome)
        #expect(flow.state(of: .welcome) == .current)
        for step in OnboardingStep.allCases.dropFirst() {
            #expect(flow.state(of: step) == .locked)
            #expect(!flow.isReachable(step))
        }
        #expect(flow.checks.needsSetup)
    }

    @Test func cannotSkipAheadEvenWhenALaterCheckIsAlreadyDone() {
        var flow = OnboardingFlow(OnboardingChecks(seenWelcome: true, modelReady: true))
        #expect(flow.current == .microphone)
        flow.select(.accessibility)
        flow.select(.tryIt)
        #expect(flow.current == .microphone)
        #expect(flow.state(of: .model) == .locked)
        #expect(flow.checks.isDone(.model))
    }

    @Test func currentStepAdvancesWhenItsCheckTurnsTrue() {
        var checks = OnboardingChecks(seenWelcome: true)
        var flow = OnboardingFlow(checks)
        checks.microphone = .authorized
        flow.update(checks)
        #expect(flow.current == .accessibility)
        #expect(flow.state(of: .microphone) == .done)
        #expect(flow.state(of: .model) == .locked)
    }

    @Test func finishedDownloadIsPassedOverWithoutWaiting() {
        var checks = OnboardingChecks(seenWelcome: true, microphone: .authorized, modelReady: true)
        var flow = OnboardingFlow(checks)
        #expect(flow.current == .accessibility)
        checks.accessibility = true
        flow.update(checks)
        #expect(flow.current == .tryIt)
        #expect(!checks.needsSetup)
    }

    @Test func goingBackToAFinishedStepDoesNotBounceForward() {
        var checks = OnboardingChecks(seenWelcome: true, microphone: .authorized)
        var flow = OnboardingFlow(checks)
        flow.select(.welcome)
        #expect(flow.current == .welcome)
        checks.accessibility = true
        flow.update(checks)
        checks.modelReady = true
        flow.update(checks)
        #expect(flow.current == .welcome)
        #expect(flow.state(of: .tryIt) == .open)
        #expect(flow.state(of: .done) == .locked)
        flow.select(.tryIt)
        #expect(flow.current == .tryIt)
    }

    @Test func deniedMicrophoneHoldsTheFlowAtTheMicrophoneStep() {
        var checks = OnboardingChecks(seenWelcome: true, microphone: .denied, modelReady: true)
        var flow = OnboardingFlow(checks)
        #expect(flow.current == .microphone)
        #expect(checks.microphoneDenied)
        #expect(flow.state(of: .accessibility) == .locked)
        checks.accessibility = true
        flow.update(checks)
        #expect(flow.current == .microphone)
        checks.microphone = .authorized
        flow.update(checks)
        #expect(flow.current == .tryIt)
    }

    @Test func revokedPermissionPullsTheFlowBackToThatStep() {
        var checks = allSet
        checks.tried = true
        var flow = OnboardingFlow(checks)
        #expect(flow.current == .done)
        checks.accessibility = false
        flow.update(checks)
        #expect(flow.current == .accessibility)
        #expect(flow.state(of: .done) == .locked)
        #expect(checks.needsSetup)
    }

    @Test func tryingADictationFinishesSetup() {
        var checks = allSet
        var flow = OnboardingFlow(checks)
        #expect(flow.current == .tryIt)
        checks.tried = true
        flow.update(checks)
        #expect(flow.current == .done)
    }

    @Test func choosingCopyOnlyFinishesSetupWithoutAccessibility() {
        var checks = OnboardingChecks(seenWelcome: true, microphone: .authorized, modelReady: true)
        var flow = OnboardingFlow(checks)
        #expect(flow.current == .accessibility)
        checks.copyOnly = true
        flow.update(checks)
        #expect(flow.current == .tryIt)
        #expect(flow.state(of: .accessibility) == .done)
        #expect(!checks.needsSetup)
    }

    @Test func practiceFlagFollowsTheTryItStepOnlyWhileTheWindowIsOpen() {
        let appState = makeAppState()
        let model = OnboardingModel(appState: appState, checks: allSet)
        #expect(model.flow.current == .tryIt)
        #expect(!appState.practiceDictationActive)
        model.stop()
        #expect(!appState.practiceDictationActive)
    }

    @Test func timeLeftExtrapolatesFromWhenTheWindowFirstSawTheDownload() {
        let model = OnboardingModel(appState: makeAppState(), checks: OnboardingChecks())
        let start = Date()
        model.noteDownload(0.2)
        model.downloadAnchor = (start, 0.2)
        model.noteDownload(0.3)
        #expect(model.secondsLeft(at: 0.2, now: start.addingTimeInterval(10)) == nil)
        #expect(model.secondsLeft(at: 0.6, now: start.addingTimeInterval(1)) == nil)
        let left = model.secondsLeft(at: 0.6, now: start.addingTimeInterval(20))
        #expect(left.map { abs($0 - 20) < 0.001 } == true)
        model.noteDownload(0.1)
        #expect(model.downloadAnchor?.progress == 0.1)
    }

    @Test func rendersEachStepForReview() throws {
        guard let dir = ProcessInfo.processInfo.environment["DICTATE_SNAPSHOT_DIR"] else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let appState = makeAppState()
        let downloading = OnboardingChecks(seenWelcome: true, microphone: .authorized, accessibility: true)

        func shot(_ name: String, _ checks: OnboardingChecks, at step: OnboardingStep? = nil, progress: Double? = nil, error: String? = nil, configure: (OnboardingModel) -> Void = { _ in }) throws {
            appState.model.downloadProgress = progress
            appState.model.downloadError = error
            let model = OnboardingModel(appState: appState, checks: checks)
            if let step { model.flow.select(step) }
            configure(model)
            let renderer = ImageRenderer(content: OnboardingView(model: model))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }

        try shot("01-welcome", OnboardingChecks(), progress: 0.08)
        try shot("02-microphone", OnboardingChecks(seenWelcome: true), progress: 0.21)
        try shot("03-microphone-denied", OnboardingChecks(seenWelcome: true, microphone: .denied), progress: 0.27)
        try shot("04-accessibility", OnboardingChecks(seenWelcome: true, microphone: .authorized), progress: 0.35)
        try shot("05-model-downloading", downloading, progress: 0.42) { model in
            model.downloadAnchor = (Date().addingTimeInterval(-30), 0.1)
        }
        try shot("06-model-error", downloading, error: "Model download failed. The server answered 503 for Encoder.mlmodelc/weights/weight.bin.")
        try shot("07-model-ready", allSet, at: .model)
        try shot("08-try-it", allSet)
        try shot("09-try-it-done", OnboardingChecks(seenWelcome: true, microphone: .authorized, accessibility: true, modelReady: true, tried: true), at: .tryIt) { model in
            model.transcript = "This is my first dictation, and it never left my Mac."
        }
        try shot("10-done", OnboardingChecks(seenWelcome: true, microphone: .authorized, accessibility: true, modelReady: true, tried: true))
        try shot("11-went-back-while-downloading", OnboardingChecks(seenWelcome: true, microphone: .authorized), at: .welcome, progress: 0.64)
    }

    private func makeAppState() -> AppState {
        let suite = "io.github.omnididact.Dictate.tests.\(UUID().uuidString)"
        return AppState(
            defaults: UserDefaults(suiteName: suite)!,
            session: DictationSession(audio: MockAudio(), transcriber: MockTranscriber(text: ""), idleUnloadDelay: nil),
            keyboard: DictationKeyboard(hotkeys: MockHotkeys())
        )
    }
}
