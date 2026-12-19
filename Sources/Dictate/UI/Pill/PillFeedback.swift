import Foundation

/// How the pill presents a finished dictation or copy.
enum PillCompletion: Equatable {
    /// Text reached the app. `undoable` keeps the pill up briefly with an Undo button.
    case pasted(undoable: Bool)
    /// The user asked for a copy (Copy only mode, Copy button, double-click, Copy in review).
    case copied
    /// Onboarding practice dictation: the result is shown in the setup window.
    case practice
    /// Text was meant to be pasted but was only copied, for the given reason.
    case failed(message: String, fix: PillFix?)
}

enum PillFix: Equatable {
    case accessibility
}

@MainActor
enum PillFeedback {
    static let undoHold: Double = 3.0
    static let copiedHold: Double = 1.4
    static let failureHold: Double = 5.0
    static let errorHold: Double = 8.0
    /// Longest extra time hovering can keep feedback on screen.
    static let maxHoverHold: Double = 30.0

    static func classify(
        pasted: Bool,
        delivery: TextInjector.Delivery?,
        canUndo: Bool,
        practice: Bool
    ) -> PillCompletion {
        if practice { return .practice }
        if pasted { return .pasted(undoable: canUndo) }
        guard let delivery else { return .copied }
        switch delivery {
        case .needsAccessibility:
            return .failed(message: delivery.feedback ?? "", fix: .accessibility)
        case .focusChanged, .clipboardChanged, .liveTypingStopped:
            return .failed(message: delivery.feedback ?? "", fix: nil)
        case .pasted, .copied:
            return .copied
        }
    }

    /// Whether the completed pill skips its status row and plays the exhale animation instead.
    static func evaporates(_ completion: PillCompletion, autoPaste: Bool) -> Bool {
        switch completion {
        case .pasted(let undoable): !undoable
        case .practice: true
        case .copied: !autoPaste
        case .failed: false
        }
    }

    static func duration(for completion: PillCompletion, requested: Double) -> Double {
        switch completion {
        case .pasted(let undoable): undoable ? max(requested, undoHold) : requested
        case .practice: requested
        case .copied: max(requested, copiedHold)
        case .failed: max(requested, failureHold)
        }
    }

    static func errorDuration(requested: Double) -> Double {
        max(requested, errorHold)
    }

    /// Short status for the pill's single-line completed state.
    static func statusText(_ completion: PillCompletion) -> String {
        switch completion {
        case .pasted: "Pasted"
        case .copied: "Copied"
        case .practice: "Done"
        case .failed: "Copied"
        }
    }

    /// Text read out by VoiceOver when the result appears.
    static func announcement(_ completion: PillCompletion) -> String {
        switch completion {
        case .pasted: "Pasted"
        case .copied: "Copied to clipboard"
        case .practice: "Done"
        case .failed(let message, _): message
        }
    }
}
