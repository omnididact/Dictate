import AVFoundation

enum OnboardingStep: Int, CaseIterable, Comparable, Identifiable {
    case welcome, microphone, accessibility, model, tryIt, done

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: "Welcome"
        case .microphone: "Microphone"
        case .accessibility: "Accessibility"
        case .model: "Voice model"
        case .tryIt: "Try it"
        case .done: "Done"
        }
    }

    var next: OnboardingStep { OnboardingStep(rawValue: rawValue + 1) ?? .done }

    static func < (a: OnboardingStep, b: OnboardingStep) -> Bool { a.rawValue < b.rawValue }
}

struct OnboardingChecks: Equatable {
    var seenWelcome = false
    var microphone: AVAuthorizationStatus = .notDetermined
    var accessibility = false
    var modelReady = false
    var tried = false
    /// The user chose Copy only, which works without Accessibility.
    var copyOnly = false

    var microphoneDenied: Bool { microphone == .denied || microphone == .restricted }

    func isDone(_ step: OnboardingStep) -> Bool {
        switch step {
        case .welcome: seenWelcome
        case .microphone: microphone == .authorized
        case .accessibility: accessibility || copyOnly
        case .model: modelReady
        case .tryIt: tried
        case .done: false
        }
    }

    var frontier: OnboardingStep { OnboardingStep.allCases.first { !isDone($0) } ?? .done }

    var needsSetup: Bool { frontier < .tryIt }
}

enum OnboardingStepState: Equatable {
    case done, current, open, locked
}

struct OnboardingFlow: Equatable {
    private(set) var checks: OnboardingChecks
    private(set) var current: OnboardingStep

    init(_ checks: OnboardingChecks) {
        self.checks = checks
        current = checks.frontier
    }

    func isReachable(_ step: OnboardingStep) -> Bool { step <= checks.frontier }

    func state(of step: OnboardingStep) -> OnboardingStepState {
        if step == current { return .current }
        if !isReachable(step) { return .locked }
        return checks.isDone(step) ? .done : .open
    }

    mutating func update(_ new: OnboardingChecks) {
        let following = current == checks.frontier
        checks = new
        if following || current > new.frontier { current = new.frontier }
    }

    mutating func select(_ step: OnboardingStep) {
        if isReachable(step) { current = step }
    }
}
