/// The live preview's pause and stall rules, apart from the clock, the microphone and the engine.
/// Each tick of the preview asks what to do about the audio it heard. Times count from the start
/// of the preview.
struct PreviewPacing {
    static let longSilencePeriodIdleTicks = 10

    /// What arrived since the audio last looked at.
    enum Heard {
        case speech
        /// New audio that is silent, or too short to judge.
        case quiet
        case nothing
    }

    enum Step: Equatable {
        case wait
        /// `settling` marks the last pass over a phrase, once the speaker has paused.
        case transcribe(settling: Bool)
        /// Keep the draft as it stands; after a long silence it also gets its period.
        case settle(addPeriod: Bool)
    }

    let stallThreshold: Duration
    private var owesSettlingPass = false
    private var awaitingSettle = false
    private var idleTicks = 0
    private var lastProgress: Duration = .zero

    init(stallThreshold: Duration) {
        self.stallThreshold = stallThreshold
    }

    /// When live text counts as stalled if nothing progresses before then.
    var stallDeadline: Duration { lastProgress + stallThreshold }

    /// True when text is due and has not arrived in time. `unconfirmed` means the draft holds words not yet shown.
    func isStalled(at now: Duration, unconfirmed: Bool) -> Bool {
        (unconfirmed || owesSettlingPass || awaitingSettle) && now >= stallDeadline
    }

    mutating func step(_ heard: Heard, unconfirmed: Bool) -> Step {
        if heard == .speech {
            owesSettlingPass = true
            awaitingSettle = false
            idleTicks = 0
            return .transcribe(settling: false)
        }
        if heard == .quiet, owesSettlingPass {
            owesSettlingPass = false
            idleTicks = 0
            return .transcribe(settling: true)
        }
        if awaitingSettle {
            awaitingSettle = false
            idleTicks = 1
            return .settle(addPeriod: false)
        }
        guard unconfirmed else { return .wait }
        idleTicks += 1
        if idleTicks == 2 {
            owesSettlingPass = false
            return .settle(addPeriod: false)
        }
        if idleTicks >= Self.longSilencePeriodIdleTicks {
            owesSettlingPass = false
            idleTicks = 0
            return .settle(addPeriod: true)
        }
        return .wait
    }

    mutating func passEnded(succeeded: Bool, settling: Bool, unconfirmed: Bool) {
        if !succeeded {
            owesSettlingPass = true
        } else if settling {
            awaitingSettle = unconfirmed
        }
    }

    /// Returns true when the tick counts as progress, which ends a stall: text was committed, the
    /// sentence-mode draft moved on, or there was nothing to wait for.
    mutating func tickEnded(
        at now: Duration,
        transcribed: Bool,
        committed: Bool,
        revisedSentence: Bool,
        unconfirmed: Bool
    ) -> Bool {
        guard committed || revisedSentence || (!unconfirmed && !transcribed) else { return false }
        lastProgress = now
        return true
    }
}
