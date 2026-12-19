import AppKit
import Foundation
import Testing
@testable import Dictate

struct LiveTypingTests {
    @Test func looseComparisonToleratesSmartQuotesDashesCaseAndLineBreaks() {
        #expect(LiveTypingText.looselyEqual("Don’t — “stop”", "don't -\"stop\""))
        #expect(LiveTypingText.looselyEqual("First line\nsecond", "First linesecond"))
        #expect(!LiveTypingText.looselyEqual("Send it", "Send in"))
    }

    @Test func typedTextCheckBeforeDeletingNeedsTheSameCharacterCount() {
        #expect(LiveTypingText.sameTypedText(" don’t go", " don't go"))
        #expect(LiveTypingText.sameTypedText("Hello\nthere", "hello there"))
        #expect(!LiveTypingText.sameTypedText("Hello there!", "Hello there"))
        #expect(!LiveTypingText.sameTypedText("Hello where", "Hello there"))
    }

    @Test func terminalsGetSpacesInsteadOfLineBreaks() {
        #expect(LiveTypingText.flattenNewlines("ls -la\nrm build") == "ls -la rm build")
        #expect(LiveTypingText.flattenNewlines("Done. \n\nNext") == "Done. Next")
        #expect(LiveTypingText.flattenNewlines("Ends here.\n") == "Ends here.")
        #expect(LiveTypingText.flattenNewlines("No breaks") == "No breaks")
    }

    @Test func handoffPrefixKeepsOnlyWhatTheOldFieldReceived() {
        // The old field got "Hey can you"; "check this" was committed but still queued.
        #expect(LiveTypingText.handoffPrefix(
            fullText: "Hey can you check this",
            segment: "Hey can you check this",
            typedSource: "Hey can you"
        ) == "Hey can you")
        // After an earlier handoff, the prefix grows from the full text.
        #expect(LiveTypingText.handoffPrefix(
            fullText: "First field. Hey can you check",
            segment: "Hey can you check",
            typedSource: "hey can"
        ) == "First field. Hey can")
        #expect(LiveTypingText.handoffPrefix(fullText: "Nothing typed", segment: "Nothing typed", typedSource: "") == nil)
    }

    @Test func sourcePrefixMapsPartialTypingBackToTheTranscript() {
        #expect(LiveTypingText.sourcePrefix(source: "Hey can you", target: " hey can you", typed: " hey can") == "Hey can")
        #expect(LiveTypingText.sourcePrefix(source: "Hey", target: " hey", typed: " hey") == "Hey")
        #expect(LiveTypingText.sourcePrefix(source: "Hey", target: " hey", typed: "") == "")
    }

    @Test func untypedRemainderNeverRepeatsTypedWords() {
        #expect(LiveTypingText.untypedRemainder(final: "Hey can you check the plan?", typedSource: "Hey can you") == "check the plan?")
        #expect(LiveTypingText.untypedRemainder(final: "Hello world.", typedSource: "Hello wor") == "ld.")
        #expect(LiveTypingText.untypedRemainder(final: "So I think, the plan is good", typedSource: "So I think the plan") == "is good")
        #expect(LiveTypingText.untypedRemainder(final: "Done.", typedSource: "Done.") == "")
        #expect(LiveTypingText.untypedRemainder(final: "All of it", typedSource: "") == "All of it")
    }

    @Test func finalUpdateMayOnlyBackspaceToFixPunctuationOrCase() {
        #expect(LiveTypingText.finalCorrectionBackspaces(typed: "think about?", target: "think about the plan?") == 1)
        #expect(LiveTypingText.finalCorrectionBackspaces(typed: "Is that right.", target: "Is that right?") == 1)
        #expect(LiveTypingText.finalCorrectionBackspaces(typed: "Ok.", target: "OK.") == 2)
        #expect(LiveTypingText.finalCorrectionBackspaces(typed: "think about", target: "think about the plan?") == 0)
        #expect(LiveTypingText.finalCorrectionBackspaces(typed: "word a", target: "word b") == 0)
        #expect(LiveTypingText.finalCorrectionBackspaces(typed: "the plan? and", target: "the plan and more") == 0)
    }

    @Test func appendOnlySuffixStillAnchorsOnTheLastWords() {
        #expect(LiveTypingText.appendOnlySuffix(old: "I think I think", new: "I think, I think it works.") == " it works.")
        #expect(LiveTypingText.appendOnlySuffix(old: "Totally different", new: "Nothing in common here at all") == nil)
    }

    @MainActor
    @Test func appendOnlySuffixMatchesTheTextInjectorEntryPoint() {
        let old = "So we should, uh, ship"
        let new = "So we should ship it today"
        #expect(TextInjector.safeAppendOnlySuffix(old: old, new: new) == LiveTypingText.appendOnlySuffix(old: old, new: new))
    }

    @MainActor
    @Test func partialLiveTypingHasItsOwnMessage() {
        let feedback = TextInjector.Delivery.liveTypingStopped.feedback
        #expect(feedback?.contains("rest") == true)
        #expect(feedback?.contains("couldn’t return") == false)
    }

    @MainActor
    @Test func pasteboardSnapshotRestoresEveryItemAndType() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.github.omnididact.Dictate.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let custom = NSPasteboard.PasteboardType("io.github.omnididact.Dictate.tests.custom")
        pasteboard.clearContents()
        let first = NSPasteboardItem()
        first.setString("original", forType: .string)
        first.setData(Data([1, 2, 3]), forType: custom)
        let second = NSPasteboardItem()
        second.setString("second item", forType: .string)
        pasteboard.writeObjects([first, second])

        let snapshot = TextInjector.PasteboardSnapshot.capture(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("dictated text", forType: .string)
        snapshot.restore(to: pasteboard)

        let items = pasteboard.pasteboardItems ?? []
        #expect(items.count == 2)
        #expect(items.first?.string(forType: .string) == "original")
        #expect(items.first?.data(forType: custom) == Data([1, 2, 3]))
        #expect(items.last?.string(forType: .string) == "second item")
    }
}
