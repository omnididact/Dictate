import CoreGraphics
import Foundation
import Testing
@testable import Dictate

@MainActor
struct PillAndFeedbackTests {
    @Test func pastedWithUndoStaysUpInsteadOfEvaporating() {
        let completion = PillFeedback.classify(pasted: true, delivery: .pasted, canUndo: true, practice: false)
        #expect(completion == .pasted(undoable: true))
        #expect(!PillFeedback.evaporates(completion, autoPaste: true))
        #expect(PillFeedback.duration(for: completion, requested: 0.48) >= 3)
    }

    @Test func pastedWithoutUndoEvaporatesQuickly() {
        let completion = PillFeedback.classify(pasted: true, delivery: .pasted, canUndo: false, practice: false)
        #expect(completion == .pasted(undoable: false))
        #expect(PillFeedback.evaporates(completion, autoPaste: true))
        #expect(PillFeedback.duration(for: completion, requested: 0.48) == 0.48)
    }

    @Test func requestedCopyIsCalmAndNotAFailure() {
        let completion = PillFeedback.classify(pasted: false, delivery: .copied, canUndo: false, practice: false)
        #expect(completion == .copied)
        #expect(PillFeedback.statusText(completion) == "Copied")
        #expect(!PillFeedback.evaporates(completion, autoPaste: true))
        #expect(PillFeedback.evaporates(completion, autoPaste: false))
        #expect(PillFeedback.duration(for: completion, requested: 0.48) > 1)
    }

    @Test func failedPastesCarryTheRealMessageAndStayLonger() {
        let accessibility = PillFeedback.classify(pasted: false, delivery: .needsAccessibility, canUndo: false, practice: false)
        #expect(accessibility == .failed(message: TextInjector.Delivery.needsAccessibility.feedback ?? "", fix: .accessibility))
        #expect(PillFeedback.duration(for: accessibility, requested: 2.2) >= 4)
        #expect(!PillFeedback.evaporates(accessibility, autoPaste: true))

        let clipboard = PillFeedback.classify(pasted: false, delivery: .clipboardChanged, canUndo: false, practice: false)
        guard case .failed(let message, let fix) = clipboard else {
            Issue.record("clipboard change should be a failure")
            return
        }
        #expect(fix == nil)
        #expect(message.contains("clipboard changed"))
        #expect(!message.contains("Saved"))

        let focus = PillFeedback.classify(pasted: false, delivery: .focusChanged, canUndo: false, practice: false)
        #expect(focus == .failed(message: TextInjector.Delivery.focusChanged.feedback ?? "", fix: nil))
    }

    @Test func practiceDictationIsAlwaysASuccess() {
        let completion = PillFeedback.classify(pasted: false, delivery: .focusChanged, canUndo: false, practice: true)
        #expect(completion == .practice)
        #expect(PillFeedback.evaporates(completion, autoPaste: true))
    }

    @Test func errorsStayLongEnoughToRead() {
        #expect(PillFeedback.errorDuration(requested: 4) >= 8)
    }

    @Test func pillPositionIsStoredRelativeToTheScreen() {
        let small = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let large = CGRect(x: 1000, y: -200, width: 2000, height: 1200)
        let fraction = PillLayout.fraction(of: CGPoint(x: 250, y: 200), in: small)
        #expect(fraction == CGPoint(x: 0.25, y: 0.25))
        #expect(PillLayout.center(fromFraction: fraction, in: large) == CGPoint(x: 1500, y: 100))
        #expect(PillLayout.fraction(of: CGPoint(x: -50, y: 900), in: small) == CGPoint(x: 0, y: 1))
    }

    @Test func compactListeningPillMakesRoomForTheDestinationLine() {
        let plain = PillLayout.listeningSize(characters: 0, expanded: false, compactStream: true)
        let captioned = PillLayout.listeningSize(characters: 0, expanded: false, compactStream: true, caption: true)
        #expect(captioned.height == plain.height + PillLayout.captionHeight)
        #expect(captioned.width == plain.width)
        #expect(PillLayout.listeningSize(characters: 0, expanded: true, caption: true).height == 162)
    }

    @Test func idlePillWidensForModelStates() {
        #expect(PillLayout.idleIsWide(.downloading(0.4)))
        #expect(PillLayout.idleIsWide(.error("bad")))
        #expect(PillLayout.idleIsWide(.loading))
        #expect(!PillLayout.idleIsWide(.ready))
        #expect(!PillLayout.idleIsWide(.standby))
    }

    @Test func longErrorsGetAWiderTallerPill() {
        let long = String(repeating: "x", count: 120)
        #expect(PillLayout.size(for: .error(long)).height > 52)
        #expect(PillLayout.size(for: .error(long)).width <= PillLayout.canvas.width)
    }

    @Test func reviewKeysOnlyActInTheReviewedAppOrDictate() {
        #expect(ReviewKeyHandler.appliesToFrontmost(frontmostPID: 10, ownerPID: 10, selfPID: 99))
        #expect(ReviewKeyHandler.appliesToFrontmost(frontmostPID: 99, ownerPID: 10, selfPID: 99))
        #expect(!ReviewKeyHandler.appliesToFrontmost(frontmostPID: 11, ownerPID: 10, selfPID: 99))
        #expect(ReviewKeyHandler.appliesToFrontmost(frontmostPID: nil, ownerPID: 10, selfPID: 99))
    }

    @Test func shortcutLabelsFollowTheDictationKey() {
        let shortcut = DictationShortcut.rightOption
        #expect(shortcut.enhanceLabel == "\(shortcut.displayLabel) + Right ⌘")
        #expect(shortcut.undoLabel == "\(shortcut.displayLabel) + ⌫")
    }
}
