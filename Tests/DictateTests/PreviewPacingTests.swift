import Testing
@testable import Dictate

struct PreviewPacingTests {
    private func pacing() -> PreviewPacing { PreviewPacing(stallThreshold: .seconds(2)) }

    @Test func aPauseGetsOneSettlingPassThenKeepsTheDraftWithoutAPeriod() {
        var rules = pacing()
        let result1 = rules.step(.speech, unconfirmed: false)
        #expect(result1 == .transcribe(settling: false))
        let result2 = rules.step(.quiet, unconfirmed: true)
        #expect(result2 == .transcribe(settling: true))
        rules.passEnded(succeeded: true, settling: true, unconfirmed: true)
        let result3 = rules.step(.quiet, unconfirmed: true)
        #expect(result3 == .settle(addPeriod: false))
        let result4 = rules.step(.quiet, unconfirmed: false)
        #expect(result4 == .wait)
    }

    @Test func onlyALongSilenceAddsThePeriod() {
        var rules = pacing()
        let steps = (1...PreviewPacing.longSilencePeriodIdleTicks).map { _ in rules.step(.nothing, unconfirmed: true) }
        var expected = Array(repeating: PreviewPacing.Step.wait, count: PreviewPacing.longSilencePeriodIdleTicks)
        expected[1] = .settle(addPeriod: false)
        expected[expected.count - 1] = .settle(addPeriod: true)
        #expect(steps == expected)
    }

    @Test func speechRestartsTheSilenceCount() {
        var rules = pacing()
        _ = rules.step(.nothing, unconfirmed: true)
        _ = rules.step(.speech, unconfirmed: true)
        _ = rules.step(.nothing, unconfirmed: true)
        let result5 = rules.step(.nothing, unconfirmed: true)
        #expect(result5 == .settle(addPeriod: false))
    }

    @Test func aFailedPassIsOwedAnotherOne() {
        var rules = pacing()
        _ = rules.step(.speech, unconfirmed: false)
        _ = rules.step(.quiet, unconfirmed: false)
        rules.passEnded(succeeded: false, settling: true, unconfirmed: false)
        let result6 = rules.step(.quiet, unconfirmed: false)
        #expect(result6 == .transcribe(settling: true))
    }

    @Test func stallsOnlyWhileTextIsDueAndProgressRestartsTheTimer() {
        var rules = pacing()
        #expect(!rules.isStalled(at: .seconds(5), unconfirmed: false))
        #expect(!rules.isStalled(at: .seconds(1), unconfirmed: true))
        #expect(rules.isStalled(at: .seconds(2), unconfirmed: true))

        let result7 = rules.tickEnded(at: .seconds(3), transcribed: true, committed: false,
                                 revisedSentence: false, unconfirmed: true)
        #expect(!result7)
        let result8 = rules.tickEnded(at: .seconds(3), transcribed: true, committed: true,
                                revisedSentence: false, unconfirmed: true)
        #expect(result8)
        #expect(!rules.isStalled(at: .seconds(4), unconfirmed: true))
        #expect(rules.stallDeadline == .seconds(5))
    }

    @Test func aMovingSentenceDraftAndAnIdleTickCountAsProgress() {
        var rules = pacing()
        let result9 = rules.tickEnded(at: .seconds(1), transcribed: true, committed: false,
                                revisedSentence: true, unconfirmed: true)
        #expect(result9)
        let result10 = rules.tickEnded(at: .seconds(2), transcribed: false, committed: false,
                                revisedSentence: false, unconfirmed: false)
        #expect(result10)
        let result11 = rules.tickEnded(at: .seconds(3), transcribed: true, committed: false,
                                 revisedSentence: false, unconfirmed: false)
        #expect(!result11)
    }
}
