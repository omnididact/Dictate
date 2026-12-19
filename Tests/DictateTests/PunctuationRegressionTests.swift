import Foundation
import Testing
@testable import Dictate
@testable import ParakeetCore

struct PunctuationRegressionTests {
    @Test func shortPauseNeverCommitsAGuessedQuestionMark() {
        var preview = PreviewStabilizer()
        _ = preview.observeStep("What do you")
        _ = preview.observeStep("What do you think about?")
        _ = preview.observeStep("What do you think about?")
        let pause = preview.settleStep(commitTrailingPeriod: false)
        #expect(pause.committed == "What do you think about")
        #expect(!preview.committed.contains("?"))

        _ = preview.observeStep("What do you think about? the plan")
        #expect(!preview.confirmed.contains("?"))
        _ = preview.observeStep("What do you think about the plan for")
        _ = preview.observeStep("What do you think about the plan for tomorrow?")
        #expect(!preview.confirmed.contains("about?"))
        #expect(preview.committed.hasPrefix("What do you think about"))

        let final = preview.reconcileFinalWithMetadata("What do you think about the plan for tomorrow? I think it's good.").text
        #expect(final == "What do you think about the plan for tomorrow? I think it's good.")
    }

    @Test func settledPassStripsEveryGuessedTrailingMark() {
        for mark in ["?", "!", ",", ";", ":", "."] {
            var preview = PreviewStabilizer()
            _ = preview.observeStep("What do you think about\(mark)")
            let settled = preview.observeStep("What do you think about\(mark)", settled: true)
            #expect(settled.committed == "What do you think about")
            #expect(preview.committed == "What do you think about")
        }
        #expect(PreviewStabilizer.stripTentativeTrailingPunctuation("Meet Dr.") == "Meet Dr.")
        #expect(PreviewStabilizer.stripTentativeTrailingPunctuation("Costs ten U.S.") == "Costs ten U.S.")
        #expect(PreviewStabilizer.stripTentativeTrailingPunctuation("Wait...") == "Wait...")
        #expect(PreviewStabilizer.stripTentativeTrailingPunctuation("Really?!") == "Really")
        #expect(PreviewStabilizer.stripTentativeTrailingPunctuation("Ask Dr.,") == "Ask Dr.")
    }

    @Test func confirmedTrailingMarkComesBackWithRightContext() {
        var preview = PreviewStabilizer()
        _ = preview.observeStep("Is it ready?")
        _ = preview.settleStep(commitTrailingPeriod: false)
        #expect(preview.committed == "Is it ready")
        _ = preview.observeStep("Is it ready? We should")
        let step = preview.observeStep("Is it ready? We should ship")
        #expect(step.confirmed == "Is it ready? We should")
    }

    @Test func wordByWordPausesNeverLeaveAQuestionMarkMidSentence() {
        var preview = PreviewStabilizer(commitMode: .wordByWord)
        _ = preview.observeStep("So I went?")
        _ = preview.observeStep("So I went?")
        _ = preview.settleStep(commitTrailingPeriod: false)
        #expect(preview.committed == "So I went")
        _ = preview.observeStep("So I went to the?")
        _ = preview.observeStep("So I went to the?")
        _ = preview.settleStep(commitTrailingPeriod: false)
        #expect(preview.committed == "So I went to the")
        _ = preview.observeStep("So I went to the store and bought")
        _ = preview.observeStep("So I went to the store and bought milk.")
        #expect(!preview.committed.contains("went?"))
        #expect(!preview.committed.contains("the?"))
        #expect(!preview.confirmed.contains("?"))
    }

    @Test func wordByWordDropsFalseQuestionMarkBeforeLowercase() {
        var preview = PreviewStabilizer(commitMode: .wordByWord)
        _ = preview.observeStep("we need? to do this now")
        let step = preview.observeStep("we need? to do this now please")
        #expect(step.committed == "we need to do")
        #expect(!preview.committed.contains("?"))
    }

    @Test func longPauseKeepsThePeriodButCapitalisesWhatFollows() {
        var preview = PreviewStabilizer()
        _ = preview.observeStep("I went to the store.")
        _ = preview.settleStep(commitTrailingPeriod: false)
        let long = preview.settleStep(commitTrailingPeriod: true)
        #expect(long.committed == "I went to the store.")
        _ = preview.observeStep("I went to the store and bought")
        _ = preview.observeStep("I went to the store and bought milk")
        #expect(!preview.confirmed.contains(". and"))
        #expect(preview.confirmed.hasPrefix("I went to the store. And"))
    }

    @Test func clauseMarkLowercasesAFalseSentenceStart() {
        var preview = PreviewStabilizer()
        _ = preview.observeStep("We should,")
        _ = preview.settleStep(commitTrailingPeriod: true)
        #expect(preview.committed == "We should,")
        _ = preview.observeStep("We should. Probably wait")
        _ = preview.observeStep("We should. Probably wait for")
        #expect(preview.confirmed.hasPrefix("We should, probably"))
    }

    @Test func midSentenceQuestionMarkIsNotASentenceBoundary() {
        let text = "we need? to do this now please"
        let words = text.split(whereSeparator: \.isWhitespace)
        #expect(PreviewStabilizer.sentenceCommitBoundary(in: text, words: words, after: 0) == nil)
        let real = "Is it ready? We should ship it"
        #expect(PreviewStabilizer.sentenceCommitBoundary(in: real, words: real.split(whereSeparator: \.isWhitespace), after: 0) == 2)
    }

    @Test func finalPassFixesCommittedPunctuationButNotWords() {
        var preview = PreviewStabilizer()
        _ = preview.observeStep("So what we need?")
        _ = preview.settleStep(commitTrailingPeriod: true)
        #expect(preview.committed == "So what we need?")
        let fixed = preview.reconcileFinalWithMetadata("So what we need to do is ship it.").text
        #expect(fixed == "So what we need to do is ship it.")

        var kept = PreviewStabilizer()
        _ = kept.observeStep("Alright, let us go.")
        _ = kept.settleStep(commitTrailingPeriod: true)
        #expect(kept.reconcileFinalWithMetadata("All right, let us go now.").text == "Alright, let us go. Now.")
    }

    @Test func chunkSeamTakesPunctuationFromTheChunkWithRightContext() {
        #expect(ParakeetEngine.mergeOverlappingWords(existing: ["what", "we", "need?"], incoming: ["We", "need", "to", "do"])
            == ["what", "we", "need", "to", "do"])
        #expect(ParakeetEngine.mergeOverlappingWords(existing: ["we", "should,"], incoming: ["We", "should", "probably", "wait."])
            == ["we", "should", "probably", "wait."])
        #expect(ParakeetEngine.mergeOverlappingWords(
            existing: ["and", "then", "we", "went", "to", "the", "store."],
            incoming: ["To", "the", "store", "and", "bought", "milk."]
        ) == ["and", "then", "we", "went", "to", "the", "store", "and", "bought", "milk."])
    }

    @Test func chunkSeamToleratesOneMisheardWordInALongOverlap() {
        let merged = ParakeetEngine.mergeOverlappingWords(
            existing: ["we", "talked", "about", "the", "budget", "and", "the", "timeline"],
            incoming: ["About", "the", "budge", "and", "the", "timeline", "for", "launch."]
        )
        #expect(merged == ["we", "talked", "about", "the", "budget", "and", "the", "timeline", "for", "launch."])
        #expect(ParakeetEngine.mergeOverlappingWords(existing: ["chunk1"], incoming: ["chunk2"]) == ["chunk1", "chunk2"])
        #expect(ParakeetEngine.mergeOverlappingWords(existing: ["a", "b", "c"], incoming: ["x", "b", "y"]) == ["a", "b", "c", "x", "b", "y"])
    }

    @Test func voiceCommandsOnlyFireAtTheStartOfAClause() {
        let format = TranscriptFormatting(dictionary: [], spokenPrefix: nil)
        #expect(format.apply(to: "I want to actually make it work.") == "I want to actually make it work.")
        #expect(format.apply(to: "Can you replace that with a smaller image?") == "Can you replace that with a smaller image?")
        #expect(format.apply(to: "Please scratch that last item off the list.") == "Please scratch that last item off the list.")
        #expect(format.apply(to: "Scratch that itch.") == "Scratch that itch.")
        #expect(format.apply(to: "Let's meet at three thirty. Actually make it four.") == "Let's meet at four.")
        #expect(format.apply(to: "Send it Monday. Scratch that. Send it Tuesday.") == "Send it Tuesday.")
        #expect(format.apply(to: "Meet at 3. Actually make it 4.") == "Meet at 4.")
        #expect(format.apply(to: "Block one hour today, actually make it two hours.") == "Block two hours.")
        #expect(format.apply(to: "Paint it red, actually make it dark blue.") == "Paint it dark blue.")
        #expect(format.apply(to: "Invite Mike Smith, actually make it Jane Doe.") == "Invite Jane Doe.")
    }

    @Test func realDoubledWordsSurvive() {
        #expect(SpeechCleanup.clean("I think that that's fine.", corrections: true) == "I think that that's fine.")
        #expect(SpeechCleanup.clean("What it is is a scam.", corrections: true) == "What it is is a scam.")
        #expect(SpeechCleanup.clean("I know that that is true.", corrections: true) == "I know that that is true.")
        #expect(SpeechCleanup.clean("It it's broken.", corrections: true) == "It it's broken.")
        #expect(SpeechCleanup.clean("We we should go.", corrections: true) == "We should go.")
    }

    /// Parakeet invents a lone "Okay." on breaths and noise (see `inventedFillerCannotBeTypedOrDelivered`),
    /// so an utterance that is only "okay" stays empty; "okay" inside a sentence is kept.
    @Test func okayIsOnlyDroppedWhenItIsTheWholeUtterance() {
        for phrase in ["Okay.", "OK!", "Um, okay.", "Okay. Okay."] {
            #expect(SpeechCleanup.clean(phrase, corrections: true).isEmpty)
        }
        #expect(SpeechCleanup.clean("Okay, let's go.", corrections: true) == "Okay, let's go.")
        #expect(SpeechCleanup.clean("Is that okay?", corrections: true) == "Is that okay?")
    }

    @Test func removingAFillerDropsItsStrayComma() {
        #expect(SpeechCleanup.clean("I, um, think so.", corrections: true) == "I think so.")
        #expect(SpeechCleanup.clean("The meeting is, um, on Tuesday.", corrections: true) == "The meeting is on Tuesday.")
        #expect(SpeechCleanup.clean("Hello, um, world.", corrections: true) == "Hello, world.")
    }

    @Test func vocabularyLearnerIgnoresChangesOfMind() {
        func learnsTwice(_ original: String, _ edited: String) -> DictionaryEntry? {
            var learner = VocabularyLearner()
            _ = learner.observe(original: original, edited: edited)
            return learner.observe(original: original, edited: edited)
        }
        #expect(learnsTwice("Meet on Tuesday at noon.", "Meet on Wednesday at noon.") == nil)
        #expect(learnsTwice("I put it over their.", "I put it over there.") == nil)
        #expect(learnsTwice("Thanks.", "Thanks John") == nil)
        #expect(learnsTwice("the plan is fine", "The plan is fine") == nil)
        #expect(learnsTwice("See you at the office.", "See you at The office.") == nil)
        #expect(learnsTwice("Call Mike today.", "Call John today.") == nil)
        #expect(learnsTwice("Ship it now.", "Ship it now!") == nil)

        #expect(learnsTwice("Ask Jon about it.", "Ask John about it.")?.spelling == "John")
        #expect(learnsTwice("Deploy to kubernetes today.", "Deploy to Kubernetes today.")?.spelling == "Kubernetes")
        #expect(learnsTwice("Run cube ctl apply.", "Run kubectl apply.")?.spelling == "kubectl")
    }
}
