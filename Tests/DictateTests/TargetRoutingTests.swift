import AppKit
import ApplicationServices
import Foundation
import SwiftUI
import Testing
@testable import Dictate
@testable import ParakeetCore

@MainActor
struct TargetRoutingTests {
    @Test func lockedModeNeverLeavesPinnedTargetEvenWhenClickingTextFieldsInOtherApps() {
        let clickedFormInBrowser = ObservedFocus(
            pid: 200,
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            hasTextInput: true,
            isSecureInput: false,
            isAddressBar: false,
            isTerminal: false,
            fieldLabel: "Search",
            sameAsCurrentField: false,
            isInitialAppActivation: false
        )

        let away = TargetRoutingPolicy.evaluate(
            currentTargetPID: 100,
            currentTargetHasField: true,
            isLocked: true,
            observed: clickedFormInBrowser
        )
        #expect(away == .keepCurrent(frontmostMatchesTarget: false))

        let backInPinned = ObservedFocus(
            pid: 100,
            appName: "T3 Code",
            bundleIdentifier: "com.t3code.app",
            hasTextInput: true,
            isSecureInput: false,
            isAddressBar: false,
            isTerminal: false,
            fieldLabel: "Ask anything",
            sameAsCurrentField: true,
            isInitialAppActivation: true
        )
        let back = TargetRoutingPolicy.evaluate(
            currentTargetPID: 100,
            currentTargetHasField: true,
            isLocked: true,
            observed: backInPinned
        )
        #expect(back == .keepCurrent(frontmostMatchesTarget: true))
    }

    @Test func unlockedModeKeepsCurrentTargetWhenSwitchingToAppWithoutTextBox() {
        let devServerPage = ObservedFocus(
            pid: 200,
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            hasTextInput: false,
            isSecureInput: false,
            isAddressBar: false,
            isTerminal: false,
            fieldLabel: nil,
            sameAsCurrentField: false,
            isInitialAppActivation: true
        )
        #expect(
            TargetRoutingPolicy.evaluate(
                currentTargetPID: 100,
                currentTargetHasField: true,
                isLocked: false,
                observed: devServerPage
            ) == .keepCurrent(frontmostMatchesTarget: false)
        )

        let terminalLogs = ObservedFocus(
            pid: 300,
            appName: "Ghostty",
            bundleIdentifier: "com.mitchellh.ghostty",
            hasTextInput: false,
            isSecureInput: false,
            isAddressBar: false,
            isTerminal: true,
            fieldLabel: nil,
            sameAsCurrentField: false,
            isInitialAppActivation: true
        )
        #expect(
            TargetRoutingPolicy.evaluate(
                currentTargetPID: 100,
                currentTargetHasField: true,
                isLocked: false,
                observed: terminalLogs
            ) == .keepCurrent(frontmostMatchesTarget: false)
        )
    }

    @Test func unlockedModeHandsOffWhenClickingTextBoxInAnotherOrSameApp() {
        let otherAppBox = ObservedFocus(
            pid: 200,
            appName: "Slack",
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            hasTextInput: true,
            isSecureInput: false,
            isAddressBar: false,
            isTerminal: false,
            fieldLabel: "Message #eng",
            sameAsCurrentField: false,
            isInitialAppActivation: false
        )
        #expect(
            TargetRoutingPolicy.evaluate(
                currentTargetPID: 100,
                currentTargetHasField: true,
                isLocked: false,
                observed: otherAppBox
            ) == .handoffToFocusedField
        )

        let sameAppDifferentBox = ObservedFocus(
            pid: 100,
            appName: "Slack",
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            hasTextInput: true,
            isSecureInput: false,
            isAddressBar: false,
            isTerminal: false,
            fieldLabel: "Reply in thread",
            sameAsCurrentField: false,
            isInitialAppActivation: false
        )
        #expect(
            TargetRoutingPolicy.evaluate(
                currentTargetPID: 100,
                currentTargetHasField: true,
                isLocked: false,
                observed: sameAppDifferentBox
            ) == .handoffToFocusedField
        )
    }

    @Test func unlockedModeNeverHandsOffToPasswordOrAccidentalBrowserAddressBar() {
        let passwordBox = ObservedFocus(
            pid: 200,
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            hasTextInput: true,
            isSecureInput: true,
            isAddressBar: false,
            isTerminal: false,
            fieldLabel: "Password",
            sameAsCurrentField: false,
            isInitialAppActivation: false
        )
        #expect(
            TargetRoutingPolicy.evaluate(
                currentTargetPID: 100,
                currentTargetHasField: true,
                isLocked: false,
                observed: passwordBox
            ) == .keepCurrent(frontmostMatchesTarget: false)
        )

        let cmdTabOmnibox = ObservedFocus(
            pid: 200,
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            hasTextInput: true,
            isSecureInput: false,
            isAddressBar: true,
            isTerminal: false,
            fieldLabel: "Address and search bar",
            sameAsCurrentField: false,
            isInitialAppActivation: true
        )
        #expect(
            TargetRoutingPolicy.evaluate(
                currentTargetPID: 100,
                currentTargetHasField: true,
                isLocked: false,
                observed: cmdTabOmnibox
            ) == .keepCurrent(frontmostMatchesTarget: false)
        )

        let clickedOmnibox = ObservedFocus(
            pid: 200,
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            hasTextInput: true,
            isSecureInput: false,
            isAddressBar: true,
            isTerminal: false,
            fieldLabel: "Address and search bar",
            sameAsCurrentField: false,
            isInitialAppActivation: false
        )
        #expect(
            TargetRoutingPolicy.evaluate(
                currentTargetPID: 100,
                currentTargetHasField: true,
                isLocked: false,
                observed: clickedOmnibox
            ) == .handoffToFocusedField
        )
    }

    @Test func attachesImmediatelyWhenStartedWithoutFieldAndUserClicksOne() {
        let clickedNote = ObservedFocus(
            pid: 200,
            appName: "Notes",
            bundleIdentifier: "com.apple.Notes",
            hasTextInput: true,
            isSecureInput: false,
            isAddressBar: false,
            isTerminal: false,
            fieldLabel: "Note body",
            sameAsCurrentField: false,
            isInitialAppActivation: false
        )
        #expect(
            TargetRoutingPolicy.evaluate(
                currentTargetPID: nil,
                currentTargetHasField: false,
                isLocked: false,
                observed: clickedNote
            ) == .attachToFocusedField
        )
        #expect(
            TargetRoutingPolicy.evaluate(
                currentTargetPID: 100,
                currentTargetHasField: false,
                isLocked: false,
                observed: clickedNote
            ) == .attachToFocusedField
        )
    }

    @Test func focusActionSupportsReturningToPinnedTargetFromAnotherApp() {
        let pinned: pid_t = 100
        let devBrowser: pid_t = 200
        let dictate: pid_t = 300

        #expect(TextInjector.focusAction(target: pinned, frontmost: devBrowser, dictate: dictate, canRestore: false, returnToTarget: false) == .copyOnly)
        #expect(TextInjector.focusAction(target: pinned, frontmost: devBrowser, dictate: dictate, canRestore: false, returnToTarget: true) == .restore)
        #expect(TextInjector.focusAction(target: dictate, frontmost: devBrowser, dictate: dictate, canRestore: true, returnToTarget: true) == .copyOnly)
    }

    @Test func pillLayoutSizesCompactAndExpandedModesWithinCanvas() {
        let compact = PillLayout.listeningSize(characters: 0, expanded: false, compactStream: true)
        let selectionEdit = PillLayout.listeningSize(characters: 0, expanded: false, compactStream: false)
        let expanded = PillLayout.listeningSize(characters: 0, expanded: true)

        #expect(compact == CGSize(width: 296, height: PillLayout.bar.height))
        #expect(selectionEdit == CGSize(width: 368, height: PillLayout.bar.height))
        #expect(expanded == CGSize(width: PillLayout.canvas.width, height: 162))
        #expect(expanded.height <= PillLayout.canvas.height)

        let presentation = PillPresentation()
        presentation.state = .listening
        presentation.size = compact
        presentation.expanded = false
        #expect(!presentation.expanded)
    }

    @Test func minimalDiffSpanAndFieldEditReplaceOnlyChangedMiddleWord() {
        let old = "The quick brown fox jumps over the lazy dog."
        let new = "The quick red fox jumps over the lazy dog."
        let span = TextInjector.minimalDiffSpan(from: old, to: new)
        #expect(String(old[span.oldRange]) == "brown")
        #expect(String(new[span.newRange]) == "red")
        #expect(span.suffixCount == " fox jumps over the lazy dog.".count)
        #expect(!span.suffixContainsNewline)

        let edit = TextInjector.fieldEdit(from: old, to: new, selection: CFRange(location: 0, length: old.utf16.count))
        #expect(edit.range.location == 10)
        #expect(edit.range.length == 5)
        #expect(edit.insertion == "red")
    }

    @Test func previewStabilizerLocksEarlierLinesWhileRefiningRecentWords() {
        var preview = PreviewStabilizer()
        let line1 = "We need to make a couple of changes."
        let pass1 = "\(line1) There is an issue now today"
        let pass2 = "\(line1) There is an issue now today here"
        _ = preview.observe(pass1)
        let confirmed1 = preview.observe(pass2)
        #expect(confirmed1 == "\(line1) There is an issue now today")

        let revised1 = "We need to make a couple of changes, There is an issue right now today here"
        let revised2 = "We need to make a couple of changes, There is an issue right now today here too"
        _ = preview.observe(revised1)
        let confirmed2 = preview.observe(revised2)

        #expect(confirmed2?.hasPrefix("We need to make a couple of changes.") == true)
        #expect(confirmed2?.contains("right now") == true)

        let finalText = preview.reconcileFinalWithMetadata("We need to make a couple of changes, There is an issue right now today here too.").text
        #expect(finalText == "We need to make a couple of changes. There is an issue right now today here too.")
    }

    @Test func previewStabilizerKeepsLockedPrefixEvenWhenEarlierWordSplitsOrChangesSpelling() {
        var preview = PreviewStabilizer()
        let pass1 = "Alright, I guess the last thing is done. Do I actually need two streams"
        let pass2 = "Alright, I guess the last thing is done. Do I actually need two streams now"
        _ = preview.observeStep(pass1)
        let first = preview.observeStep(pass2)
        #expect(first.confirmed == "Alright, I guess the last thing is done. Do I actually need two streams")
        #expect(first.committed == "Alright, I guess the last thing is done.")
        #expect(preview.inProgress == "Do I actually need two streams")

        let split1 = "All right, I guess the last thing is done. Do I actually need two streams now here"
        let split2 = "All right, I guess the last thing is done. Do I actually need two streams now here too"
        _ = preview.observeStep(split1)
        let second = preview.observeStep(split2)
        #expect(second.confirmed?.hasPrefix("Alright, I guess the last thing is done.") == true)
        #expect(second.confirmed?.hasSuffix("now here") == true)
        #expect(preview.committed == "Alright, I guess the last thing is done.")

        let finalText = preview.reconcileFinalWithMetadata("All right, I guess the last thing is done. Do I actually need two streams now here too.").text
        #expect(finalText == "Alright, I guess the last thing is done. Do I actually need two streams now here too.")

        let flicker1 = "Alright, I guess the last thing is done. Do I actually need two streams now here too right"
        let flicker2 = "All right, I guess the last thing is done. Do I actually need two streams now here too right away"
        _ = preview.observeStep(flicker1)
        let streamed = preview.observeStep(flicker2)
        #expect(streamed.confirmed == "Alright, I guess the last thing is done. Do I actually need two streams now here too right")
    }

    @Test func sentenceCommitIsStrictlyAppendOnlyAndSeparatesPillDraftFromCommittedText() {
        var preview = PreviewStabilizer()

        _ = preview.observeStep("First sentence is being")
        let s1 = preview.observeStep("First sentence is being spoken")
        #expect(s1.confirmed == "First sentence is being")
        #expect(s1.committed == nil)
        #expect(preview.committed == "")
        #expect(preview.inProgress == "First sentence is being")

        _ = preview.observeStep("First sentence is done. Second sentence starts")
        let s2 = preview.observeStep("First sentence is done. Second sentence starts here")
        #expect(s2.committed == "First sentence is done.")
        #expect(preview.committed == "First sentence is done.")
        #expect(preview.inProgress == "Second sentence starts")

        _ = preview.observeStep("First sentence is done. Second sentence starts here. Third one begins")
        let s3 = preview.observeStep("First sentence is done. Second sentence starts here. Third one begins now")
        #expect(s3.committed == "First sentence is done. Second sentence starts here.")
        #expect(s3.committed?.hasPrefix(s2.committed ?? "") == true)
        #expect(preview.inProgress == "Third one begins")

        let settled = preview.settleStep()
        #expect(settled.committed == "First sentence is done. Second sentence starts here. Third one begins now")
        #expect(preview.inProgress == "")

        var abbrev = PreviewStabilizer()
        _ = abbrev.observeStep("Dr. Smith checked v2.0 and e.g. the logs")
        let abbrevRes = abbrev.observeStep("Dr. Smith checked v2.0 and e.g. the logs today")
        #expect(abbrevRes.committed == nil)
        #expect(abbrev.committed == "")

        var paused = PreviewStabilizer()
        _ = paused.observeStep("We need to improve")
        _ = paused.settleStep()
        #expect(paused.committed == "We need to improve")
        let resumed = paused.reconcileFinalWithMetadata("We need to improve. Let's ship it.").text
        #expect(resumed == "We need to improve. Let's ship it.")
        #expect(resumed.hasPrefix(paused.committed))
    }

    @Test func shortPhraseStreamsLiveWhenAudioBufferFreezesOnPause() async throws {
        let audio = MockRoutingAudio(samples: Array(repeating: Float(0.25), count: 8_000))
        let transcriber = MockRoutingTranscriber(text: "Restart the app for me.")
        let session = DictationSession(
            audio: audio,
            transcriber: transcriber,
            previewInterval: .milliseconds(15),
            idleUnloadDelay: nil
        )
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        var committed: [String] = []
        session.onCommittedTranscript = { committed.append($0) }
        try #require(try session.start(
            deviceID: nil,
            destination: .transcript,
            formatting: .init(dictionary: [], spokenPrefix: nil)
        ))
        defer { session.cancel() }

        try await waitUntil(timeoutMs: 1_000) {
            committed.last == "Restart the app for me."
        }
        #expect(committed.last == "Restart the app for me.")
        #expect(session.committedTranscript == "Restart the app for me.")
        #expect(session.inProgressTranscript == "")
        #expect(session.liveTranscript == "Restart the app for me.")
    }

    @Test func safeAppendOnlySuffixExtractsNetNewWordsWithoutDeletingEarlierLines() {
        let old = "We need to improve the text streaming entirely and keep it smooth"
        let new = "We really need to improve the text streaming entirely and keep it smooth right now."
        #expect(TextInjector.safeAppendOnlySuffix(old: old, new: new) == " right now.")
        #expect(TextInjector.safeAppendOnlySuffix(old: old, new: old) == nil)
    }

    @Test func safeAppendOnlySuffixDoesNotRetypeRepeatedPhrase() {
        #expect(TextInjector.safeAppendOnlySuffix(old: "I think I think", new: "I think, I think it works.") == " it works.")
    }

    @Test func sameAppFocusMutationWithoutPhysicalInteractionDoesNotTriggerFalseHandoff() {
        let domShift = ObservedFocus(
            pid: 100,
            appName: "T3 Code",
            bundleIdentifier: "com.t3code.app",
            hasTextInput: true,
            isSecureInput: false,
            isAddressBar: false,
            isTerminal: false,
            fieldLabel: "Ask anything",
            sameAsCurrentField: false,
            isInitialAppActivation: false,
            userInteractedRecently: false
        )
        #expect(
            TargetRoutingPolicy.evaluate(
                currentTargetPID: 100,
                currentTargetHasField: true,
                isLocked: false,
                observed: domShift
            ) == .keepCurrent(frontmostMatchesTarget: true)
        )

        let compact = PillLayout.listeningSize(characters: 80, expanded: false, compactStream: true)
        let buffered = PillLayout.listeningSize(characters: 80, expanded: false, compactStream: false)
        #expect(compact.width == 296)
        #expect(buffered.width > compact.width)
    }

    @Test func logicalFieldGeometryRecognizesAutoGrowingComposerAndSeparatesDistinctFields() {
        let oneLine = CGRect(x: 300, y: 800, width: 620, height: 44)
        let threeLines = CGRect(x: 300, y: 740, width: 620, height: 104)
        #expect(InputFieldResolver.framesRepresentSameField(oneLine, threeLines))

        let sidebarSearch = CGRect(x: 20, y: 80, width: 220, height: 32)
        #expect(!InputFieldResolver.framesRepresentSameField(oneLine, sidebarSearch))

        let threadComposer = CGRect(x: 960, y: 800, width: 320, height: 44)
        #expect(!InputFieldResolver.framesRepresentSameField(oneLine, threadComposer))

        let sixLines = CGRect(x: 300, y: 664, width: 620, height: 180)
        #expect(InputFieldResolver.framesRepresentSameField(oneLine, sixLines))
    }

    @Test func shortPauseHoldsBackTentativePeriodAndAvoidsLowercaseAfterPeriod() {
        var preview = PreviewStabilizer()
        _ = preview.observeStep("It's not.")
        let shortPause = preview.settleStep(commitTrailingPeriod: false)
        #expect(shortPause.committed == "It's not")
        #expect(preview.committed == "It's not")

        _ = preview.observeStep("It's not cementing what's")
        let resumed = preview.observeStep("It's not cementing what's been placed.")
        #expect(resumed.confirmed == "It's not cementing what's")
        #expect(resumed.confirmed?.contains("not.") == false)

        let stage1 = preview.settleStep(commitTrailingPeriod: false)
        #expect(stage1.committed == "It's not cementing what's been placed")
        let stage2 = preview.settleStep(commitTrailingPeriod: true)
        #expect(stage2.committed == "It's not cementing what's been placed.")
        #expect(stage2.committed?.hasPrefix(stage1.committed ?? "") == true)

        var midGlitch = PreviewStabilizer()
        _ = midGlitch.observeStep("It puts periods in the wrong places. sometimes as you")
        let glitchStep = midGlitch.observeStep("It puts periods in the wrong places. sometimes as you can see")
        #expect(glitchStep.committed == nil)
        #expect(midGlitch.committed == "")
    }

    @Test func wordByWordModeStreamsWordsMidSentenceWithTwoWordBufferAndZeroFalsePeriods() {
        var preview = PreviewStabilizer(commitMode: .wordByWord)

        _ = preview.observeStep("I think we should make")
        let step1 = preview.observeStep("I think we should make this")
        #expect(step1.committed == "I think we")
        #expect(preview.committed == "I think we")
        #expect(preview.inProgress == "should make")

        let step2 = preview.observeStep("I think we should make this even")
        #expect(step2.committed == "I think we should")
        #expect(step2.committed?.hasPrefix(step1.committed ?? "") == true)

        let step3 = preview.observeStep("I think we should make this even faster")
        #expect(step3.committed == "I think we should make")
        #expect(step3.committed?.hasPrefix(step2.committed ?? "") == true)

        _ = preview.observeStep("I think we should make this even faster.")
        let shortPause = preview.settleStep(commitTrailingPeriod: false)
        #expect(shortPause.committed == "I think we should make this even faster")

        let longPause = preview.settleStep(commitTrailingPeriod: true)
        #expect(longPause.committed == "I think we should make this even faster.")
        #expect(longPause.committed?.hasPrefix(shortPause.committed ?? "") == true)

        var glitch = PreviewStabilizer(commitMode: .wordByWord)
        _ = glitch.observeStep("It puts periods in the wrong places. sometimes as you")
        let glitchStep = glitch.observeStep("It puts periods in the wrong places. sometimes as you can")
        #expect(glitchStep.committed == "It puts periods in the wrong places sometimes")
        #expect(glitchStep.committed?.contains("places.") == false)
    }

    @Test func committedPrefixNeverUncementsOnContractionOrShortPassWithoutVoiceCorrection() {
        var preview = PreviewStabilizer()
        _ = preview.observeStep("All right, I do not think so. Let us test")
        let initial = preview.observeStep("All right, I do not think so. Let us test this")
        #expect(initial.committed == "All right, I do not think so.")

        _ = preview.observeStep("Alright, I don't think so.")
        let contracted = preview.observeStep("Alright, I don't think so.", settled: true, appliedVoiceCorrection: false)
        #expect(preview.committed == "All right, I do not think so.")
        #expect(contracted.committed == nil || contracted.committed?.hasPrefix("All right, I do not think so.") == true)

        _ = preview.settleStep(commitTrailingPeriod: true)
        #expect(preview.committed == "All right, I do not think so.")

        _ = preview.observeStep("All right.", appliedVoiceCorrection: true)
        let corrected = preview.observeStep("All right.", settled: true, appliedVoiceCorrection: true)
        #expect(corrected.isVoiceCorrection == true)
        #expect(preview.committed == "All right.")
    }

    @Test func outputModeAndMuteControlStayConsistentWithPreferences() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = DictationSession(audio: MockRoutingAudio(), transcriber: MockRoutingTranscriber(text: "Hi"), idleUnloadDelay: nil)
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockRoutingHotkeys()),
            autoWarmUp: false,
            enableFocusTracking: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in nil }
        )
        appState.soundCues = false
        appState.haptics = false

        #expect(appState.outputMode == .streamLive)

        appState.outputMode = .pasteOnStop
        #expect(appState.autoPaste == true)
        #expect(appState.typeWhileSpeaking == false)
        #expect(appState.outputMode == .pasteOnStop)

        appState.outputMode = .copyOnly
        #expect(appState.autoPaste == false)
        #expect(appState.typeWhileSpeaking == false)
        #expect(appState.outputMode == .copyOnly)

        appState.outputMode = .streamLive
        #expect(appState.autoPaste == true)
        #expect(appState.typeWhileSpeaking == true)
        #expect(appState.livePreviewEnabled == true)

        appState.toggleRecording()
        #expect(!appState.isMicrophoneMuted)
        appState.toggleMicrophoneMute()
        #expect(appState.isMicrophoneMuted)
        appState.toggleMicrophoneMute()
        #expect(!appState.isMicrophoneMuted)
        appState.cancelRecording()
    }

    @Test func pillAutoDodgesInputFieldBehindItAndStaysPutWhenClear() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pillSize = CGSize(width: 308, height: 64)

        let bottomComposer = CGRect(x: 420, y: 20, width: 600, height: 90)
        let dodgedAbove = PillLayout.frame(size: pillSize, in: visible, center: nil, avoiding: bottomComposer)
        #expect(dodgedAbove.minY >= bottomComposer.maxY + 10)
        #expect(!dodgedAbove.intersects(bottomComposer))

        let topSearch = CGRect(x: 420, y: 820, width: 600, height: 44)
        let topCenter = CGPoint(x: 720, y: 845)
        let dodgedBelow = PillLayout.frame(size: pillSize, in: visible, center: topCenter, avoiding: topSearch)
        #expect(dodgedBelow.maxY <= topSearch.minY - 10)
        #expect(!dodgedBelow.intersects(topSearch))

        let base = PillLayout.frame(size: pillSize, in: visible, center: nil, avoiding: nil)
        let clear = PillLayout.frame(size: pillSize, in: visible, center: nil, avoiding: topSearch)
        #expect(clear == base)

        let appKit = InputFieldResolver.appKitRect(fromAX: CGRect(x: 420, y: 790, width: 600, height: 90), primaryScreenHeight: 900)
        #expect(appKit == CGRect(x: 420, y: 20, width: 600, height: 90))
    }

    @Test func enhanceButtonStaysAvailableAndUsableWhileMuted() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockRoutingAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let transcriber = MockRoutingTranscriber(text: "Make this sound clearer.")
        let session = DictationSession(audio: audio, transcriber: transcriber, previewInterval: .milliseconds(20), idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let app = NSRunningApplication.current
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockRoutingHotkeys()),
            autoWarmUp: false,
            enableFocusTracking: false,
            isMicrophoneAuthorized: { true },
            promptEnhancerOverride: { _, _, _, draft, _ in "Enhanced: \(draft)" },
            destinationProvider: { _ in TextInjector.Destination(application: app, restoreFromDictate: false) }
        )
        appState.soundCues = false
        appState.haptics = false

        appState.toggleRecording()
        #expect(appState.dictationState == .listening)
        #expect(appState.canSwitchToPrompt)

        appState.toggleMicrophoneMute()
        #expect(appState.isMicrophoneMuted)
        #expect(appState.canSwitchToPrompt)

        appState.togglePromptRecording()
        #expect(appState.promptRecording)
        #expect(appState.canSwitchToPrompt)
        appState.togglePromptRecording()
        #expect(!appState.promptRecording)

        appState.togglePromptRecording()
        #expect(appState.promptRecording)
        appState.stopAndTranscribe()
        try await waitUntil {
            if case .promptReview(let review) = appState.dictationState {
                return review.entry.enhanced?.text == "Enhanced: Make this sound clearer."
            }
            return false
        }
        if case .promptReview(let review) = appState.dictationState {
            #expect(review.entry.enhanced?.text == "Enhanced: Make this sound clearer.")
        } else {
            Issue.record("Expected promptReview after toggling Enhance while muted")
        }
        appState.dismissPrompt()
    }

    @Test func confirmationDialogAnchorsNearPillInsteadOfJumpingAcrossScreen() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let dialogSize = PillLayout.canvas

        let topRightPill = CGRect(x: 1040, y: 848, width: 392, height: 44)
        let topRightDialog = PillLayout.anchoredFrame(size: dialogSize, to: topRightPill, in: visible)
        #expect(abs(topRightDialog.midX - topRightPill.midX) <= 1)
        #expect(abs(topRightDialog.maxY - topRightPill.maxY) <= 1)
        #expect(topRightDialog.minY >= visible.minY + 8)

        let aboveComposerPill = CGRect(x: 524, y: 160, width: 392, height: 44)
        let aboveComposerDialog = PillLayout.anchoredFrame(size: dialogSize, to: aboveComposerPill, in: visible)
        #expect(abs(aboveComposerDialog.midX - aboveComposerPill.midX) <= 1)
        #expect(abs(aboveComposerDialog.minY - aboveComposerPill.minY) <= 1)

        let enhancingSize = PillLayout.size(for: .enhancing("Codex"))
        let enhancingFrame = PillLayout.anchoredFrame(size: enhancingSize, to: topRightPill, in: visible)
        #expect(abs(enhancingFrame.midX - topRightPill.midX) <= 1)
        #expect(abs(enhancingFrame.midY - topRightPill.midY) <= 1)
    }

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "io.github.omnididact.Dictate.routing.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    private func waitUntil(timeoutMs: Int = 2_000, condition: @MainActor () -> Bool) async throws {
        let steps = max(1, timeoutMs / 10)
        for _ in 0..<steps {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func appStateLockToAppKeepsPinnedTargetAndReturnsOnStop() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockRoutingAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let transcriber = MockRoutingTranscriber(text: "Button alignment is off by four pixels.")
        let session = DictationSession(audio: audio, transcriber: transcriber, previewInterval: .milliseconds(50), idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let backgroundApps = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.activationPolicy == .prohibited && $0.localizedName != nil
        }
        let appA = NSRunningApplication.current
        guard let appB = backgroundApps.first(where: { $0.processIdentifier != appA.processIdentifier }) else {
            return
        }

        var deliveredDestination: TextInjector.Destination?
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockRoutingHotkeys()),
            autoWarmUp: false,
            enableFocusTracking: false,
            isMicrophoneAuthorized: { true },
            copyHandler: { _ in },
            destinationProvider: { _ in TextInjector.Destination(application: appA, restoreFromDictate: false) },
            deliverHandler: { _, _, destination, _, _ in
                deliveredDestination = destination
                return .pasted
            }
        )
        appState.soundCues = false
        appState.haptics = false
        appState.typeWhileSpeaking = false

        appState.toggleRecording()
        #expect(appState.dictationState == .listening)
        #expect(appState.activeTarget?.pid == appA.processIdentifier)
        #expect(!appState.isTargetLocked)

        appState.toggleTargetLock()
        #expect(appState.isTargetLocked)

        appState.handleFocusChange(FocusChangeEvent(
            application: appB,
            focusedElement: nil,
            hasTextInput: true,
            isSecureInput: false,
            isAddressBar: false,
            isTerminal: false,
            fieldLabel: "Dev form input",
            isInitialAppActivation: false
        ))

        #expect(appState.activeTarget?.pid == appA.processIdentifier)
        #expect(appState.isTargetInBackground)

        appState.stopAndTranscribe()
        try await waitUntil {
            if case .completed = appState.dictationState { return true }
            return false
        }
        #expect(deliveredDestination?.application.processIdentifier == appA.processIdentifier)
        #expect(deliveredDestination?.returnToTarget == true)
        #expect(appState.activeTarget == nil)
        #expect(!appState.isTargetLocked)
    }

    @Test func appStateFollowModeBuffersWithoutFieldAndHandsOffWhenClickingTextBox() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = MockRoutingAudio(samples: Array(repeating: Float(0.2), count: 16_000))
        let transcriber = MockRoutingTranscriber(text: "Move this transcript here.")
        let session = DictationSession(audio: audio, transcriber: transcriber, previewInterval: .milliseconds(50), idleUnloadDelay: nil)
        session.warmUp()
        try await waitUntil { session.modelStatus == .ready }

        let backgroundApps = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.activationPolicy == .prohibited && $0.localizedName != nil
        }
        let appA = NSRunningApplication.current
        guard let appB = backgroundApps.first(where: { $0.processIdentifier != appA.processIdentifier }) else {
            return
        }

        var deliveredDestination: TextInjector.Destination?
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockRoutingHotkeys()),
            autoWarmUp: false,
            enableFocusTracking: false,
            isMicrophoneAuthorized: { true },
            copyHandler: { _ in },
            destinationProvider: { _ in TextInjector.Destination(application: appA, restoreFromDictate: false) },
            deliverHandler: { _, _, destination, _, _ in
                deliveredDestination = destination
                return .pasted
            }
        )
        appState.soundCues = false
        appState.haptics = false
        appState.typeWhileSpeaking = false

        appState.toggleRecording()
        #expect(appState.activeTarget?.pid == appA.processIdentifier)

        appState.handleFocusChange(FocusChangeEvent(
            application: appB,
            focusedElement: nil,
            hasTextInput: false,
            isSecureInput: false,
            isAddressBar: false,
            isTerminal: false,
            fieldLabel: nil,
            isInitialAppActivation: true
        ))
        #expect(appState.activeTarget?.pid == appA.processIdentifier)
        #expect(appState.isTargetInBackground)

        appState.handleFocusChange(FocusChangeEvent(
            application: appB,
            focusedElement: nil,
            hasTextInput: true,
            isSecureInput: false,
            isAddressBar: false,
            isTerminal: false,
            fieldLabel: "Message",
            isInitialAppActivation: false
        ))
        try await waitUntil { appState.activeTarget?.pid == appB.processIdentifier }
        #expect(appState.activeTarget?.pid == appB.processIdentifier)
        #expect(appState.activeTarget?.fieldLabel == "Message")
        #expect(!appState.isTargetInBackground)

        appState.stopAndTranscribe()
        try await waitUntil {
            if case .completed = appState.dictationState { return true }
            return false
        }
        #expect(deliveredDestination?.application.processIdentifier == appB.processIdentifier)
    }

    @Test func lockTargetByDefaultPersistsAndAutoLocksNewSessions() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = DictationSession(audio: MockRoutingAudio(), transcriber: MockRoutingTranscriber(text: "Hi"), idleUnloadDelay: nil)
        let app = NSRunningApplication.current
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockRoutingHotkeys()),
            autoWarmUp: false,
            enableFocusTracking: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in TextInjector.Destination(application: app, restoreFromDictate: false) }
        )
        appState.soundCues = false
        appState.haptics = false
        appState.lockTargetByDefault = true

        let reloaded = AppState(
            defaults: defaults,
            session: DictationSession(audio: MockRoutingAudio(), transcriber: MockRoutingTranscriber(text: "Hi"), idleUnloadDelay: nil),
            keyboard: DictationKeyboard(hotkeys: MockRoutingHotkeys()),
            autoWarmUp: false,
            enableFocusTracking: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in TextInjector.Destination(application: app, restoreFromDictate: false) }
        )
        reloaded.soundCues = false
        reloaded.haptics = false
        #expect(reloaded.lockTargetByDefault)

        reloaded.toggleRecording()
        #expect(reloaded.isTargetLocked)
        reloaded.cancelRecording()
        #expect(!reloaded.isTargetLocked)
    }

    @Test func rendersUpdatedPillTargetBadgeStatesCleanly() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = DictationSession(audio: MockRoutingAudio(), transcriber: MockRoutingTranscriber(text: "Hi"), idleUnloadDelay: nil)
        let app = NSRunningApplication.current
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockRoutingHotkeys()),
            autoWarmUp: false,
            enableFocusTracking: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in TextInjector.Destination(application: app, restoreFromDictate: false) }
        )
        appState.soundCues = false
        appState.haptics = false
        appState.toggleRecording()

        func renderState(_ state: DictationState, size: CGSize, expanded: Bool = false, saveName: String? = nil) -> NSBitmapImageRep? {
            let pres = PillPresentation()
            pres.state = state
            pres.expanded = expanded
            pres.size = size
            let view = PillView(appState: appState, presentation: pres)
                .background(Color(white: 0.14))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2.0
            let rep = renderer.cgImage.map { NSBitmapImageRep(cgImage: $0) }
            if let rep, let saveName, let dir = ProcessInfo.processInfo.environment["DICTATE_UI_SNAPSHOT_DIR"] {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(saveName))
                }
            }
            return rep
        }

        func renderPill(
            expanded: Bool,
            locked: Bool,
            inBackground: Bool,
            compactStream: Bool = false,
            muted: Bool = false,
            saveName: String? = nil
        ) -> NSBitmapImageRep? {
            if appState.isTargetLocked != locked { appState.toggleTargetLock() }
            if appState.isMicrophoneMuted != muted { appState.toggleMicrophoneMute() }
            if inBackground {
                if let other = NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier != app.processIdentifier && $0.localizedName != nil }) {
                    appState.handleFocusChange(FocusChangeEvent(
                        application: other, focusedElement: nil, hasTextInput: false,
                        isSecureInput: false, isAddressBar: false, isTerminal: false,
                        fieldLabel: nil, isInitialAppActivation: true
                    ))
                }
            }
            let size = PillLayout.listeningSize(
                characters: compactStream ? 0 : 30,
                expanded: expanded,
                compactStream: compactStream
            )
            return renderState(.listening, size: size, expanded: expanded, saveName: saveName)
        }

        let r0 = renderState(.idle, size: PillLayout.size(for: .idle), saveName: "pill-idle.png")
        let r1 = renderPill(expanded: false, locked: false, inBackground: false, saveName: "pill-follow.png")
        let r2 = renderPill(expanded: false, locked: true, inBackground: true, saveName: "pill-locked-buffered.png")
        let r3 = renderPill(expanded: true, locked: true, inBackground: false, saveName: "pill-expanded-locked.png")
        let r4 = renderPill(expanded: false, locked: false, inBackground: false, compactStream: true, saveName: "pill-compact-stream.png")
        let r5 = renderPill(expanded: false, locked: false, inBackground: false, muted: true, saveName: "pill-muted.png")
        let sampleEntry = TranscriptionEntry(text: "Done.", audioDuration: 1.2, inferenceDuration: 0.05)
        let r6 = renderState(.completed(sampleEntry, pasted: true), size: PillLayout.size(for: .completed(sampleEntry, pasted: true)), saveName: "pill-completed.png")
        let r7 = renderState(.transcribing, size: PillLayout.size(for: .transcribing), saveName: "pill-transcribing.png")
        #expect(r0 != nil && r1 != nil && r2 != nil && r3 != nil && r4 != nil && r5 != nil && r6 != nil && r7 != nil)
        appState.cancelRecording()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DICTATE_LIVE_AX_TEST"] == "1"))
    func liveCrossProcessRoutingAndPacedRetype() async throws {
        try #require(TextInjector.canAutoPaste, "Accessibility and PostEvent access required")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dictate-ax-routing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("host.swift")
        let bin = dir.appendingPathComponent("host")
        let hostCode = #"""
        import AppKit
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let title = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Host"
        let window = NSWindow(
            contentRect: NSRect(x: title == "AppA" ? 120 : 540, y: 260, width: 380, height: 220),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        let scroll = NSScrollView(frame: NSRect(x: 16, y: 16, width: 348, height: 188))
        let tv = NSTextView(frame: scroll.bounds)
        tv.isEditable = true
        tv.isSelectable = true
        tv.setAccessibilityPlaceholderValue("Ask \(title)")
        scroll.documentView = tv
        window.contentView?.addSubview(scroll)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(tv)
        app.activate(ignoringOtherApps: true)
        print("READY")
        fflush(stdout)
        app.run()
        """#
        try hostCode.write(to: src, atomically: true, encoding: .utf8)

        let compile = Process()
        compile.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        compile.arguments = [src.path, "-o", bin.path]
        try compile.run()
        compile.waitUntilExit()
        try #require(compile.terminationStatus == 0)

        func launchHost(_ name: String) async throws -> Process {
            let proc = Process()
            proc.executableURL = bin
            proc.arguments = [name]
            proc.standardOutput = Pipe()
            try proc.run()
            for _ in 0..<80 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == proc.processIdentifier { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            try await Task.sleep(for: .milliseconds(120))
            return proc
        }

        func readTextValue(pid: pid_t, element: AXUIElement) -> String? {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &ref) == .success else { return nil }
            return ref as? String
        }

        let procA = try await launchHost("AppA")
        defer { procA.terminate(); procA.waitUntilExit() }
        let pidA = procA.processIdentifier
        let elemA = try #require(LiveTyper.focusedElement(in: pidA))
        #expect(InputFieldResolver.fieldLabel(for: elemA) == "Ask AppA")

        let procB = try await launchHost("AppB")
        defer { procB.terminate(); procB.waitUntilExit() }
        let pidB = procB.processIdentifier
        let elemB = try #require(LiveTyper.focusedElement(in: pidB))
        #expect(InputFieldResolver.fieldLabel(for: elemB) == "Ask AppB")

        let appA = try #require(NSRunningApplication(processIdentifier: pidA))
        let appB = try #require(NSRunningApplication(processIdentifier: pidB))

        #expect(await TextInjector.activateApplication(appA))
        try await Task.sleep(for: .milliseconds(80))
        let typerA = LiveTyper(pid: pidA, autoFocus: false, preferredElement: elemA)
        #expect(await typerA.updateAsync(to: "First thought"))
        #expect(readTextValue(pid: pidA, element: elemA) == "First thought")

        #expect(await TextInjector.activateApplication(appB))
        try await Task.sleep(for: .milliseconds(80))
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == pidB)

        #expect(await typerA.updateAsync(to: "First thought and second thought."))
        #expect(readTextValue(pid: pidA, element: elemA) == "First thought and second thought.")
        #expect(readTextValue(pid: pidB, element: elemB) == "")

        #expect(typerA.revertInBackgroundIfNative())
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == pidB)
        #expect(readTextValue(pid: pidA, element: elemA) == "")

        let typerB = LiveTyper(pid: pidB, autoFocus: false, preferredElement: elemB)
        #expect(await typerB.updateAsync(to: "Moved cleanly to App B."))
        #expect(readTextValue(pid: pidB, element: elemB) == "Moved cleanly to App B.")

        #expect(await TextInjector.activateApplication(appA))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await InputFieldResolver.focusAndVerify(elemA, in: pidA))

        let macA = MacFieldAccess(pid: pidA)
        let step1 = await TextInjector.retypeAsync(from: "", to: "What can we add?", in: macA)
        #expect(step1.completed)
        let step2 = await TextInjector.retypeAsync(from: "What can we add?", to: "What can we add? In one app, having", in: macA)
        #expect(step2.completed)
        let step3 = await TextInjector.retypeAsync(from: "What can we add? In one app, having", to: "What can we add? In one app, Having a feature and so", in: macA)
        #expect(step3.completed)
        let step4 = await TextInjector.retypeAsync(from: "What can we add? In one app, Having a feature and so", to: "What can we add? In one app, Having a feature and Like this.", in: macA)
        #expect(step4.completed)
        let step5 = await TextInjector.retypeAsync(
            from: "What can we add? In one app, Having a feature and Like this.",
            to: "What can we add? In one app, Having a mode and Like this.",
            in: macA
        )
        #expect(step5.completed)
        let step6 = await TextInjector.retypeAsync(
            from: "What can we add? In one app, Having a mode and Like this.",
            to: "What can we add? In one app, Having a mode and Like this. Works!",
            in: macA
        )
        #expect(step6.completed)
        try await Task.sleep(for: .milliseconds(120))
        #expect(readTextValue(pid: pidA, element: elemA) == "What can we add? In one app, Having a mode and Like this. Works!")
    }

    @Test func enhanceStreamInPillDefaultsOffAndShowsOnlyWhenEnabled() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = DictationSession(
            audio: MockRoutingAudio(),
            transcriber: MockRoutingTranscriber(text: "Refactor the parser"),
            idleUnloadDelay: nil
        )
        let app = NSRunningApplication.current
        let appState = AppState(
            defaults: defaults,
            session: session,
            keyboard: DictationKeyboard(hotkeys: MockRoutingHotkeys()),
            autoWarmUp: false,
            enableFocusTracking: false,
            isMicrophoneAuthorized: { true },
            destinationProvider: { _ in TextInjector.Destination(application: app, restoreFromDictate: false) }
        )
        appState.soundCues = false
        appState.haptics = false

        #expect(appState.showEnhanceStreamInPill == false)
        #expect(
            PillLayout.shouldShowLiveTranscriptDrawer(
                state: .listening,
                manualExpand: nil,
                promptRecording: true,
                showEnhanceStreamInPill: appState.showEnhanceStreamInPill
            ) == false
        )

        var visibilityUpdates = 0
        appState.onPillVisibilityNeedsUpdate = { visibilityUpdates += 1 }
        appState.showEnhanceStreamInPill = true
        #expect(visibilityUpdates >= 1)
        #expect(
            PillLayout.shouldShowLiveTranscriptDrawer(
                state: .listening,
                manualExpand: nil,
                promptRecording: true,
                showEnhanceStreamInPill: true
            ) == true
        )
        #expect(
            PillLayout.shouldShowLiveTranscriptDrawer(
                state: .listening,
                manualExpand: nil,
                promptRecording: false,
                showEnhanceStreamInPill: true
            ) == false
        )
        #expect(
            PillLayout.shouldShowLiveTranscriptDrawer(
                state: .listening,
                manualExpand: false,
                promptRecording: true,
                showEnhanceStreamInPill: true
            ) == false
        )
        #expect(
            PillLayout.shouldShowLiveTranscriptDrawer(
                state: .listening,
                manualExpand: true,
                promptRecording: true,
                showEnhanceStreamInPill: false
            ) == true
        )

        appState.livePreviewEnabled = false
        #expect(session.livePreviewEnabled == false)
        appState.toggleRecording()
        #expect(appState.dictationState == .listening)
        #expect(session.livePreviewEnabled == false)
        visibilityUpdates = 0
        appState.togglePromptRecording()
        #expect(appState.promptRecording == true)
        #expect(visibilityUpdates >= 1)
        #expect(session.livePreviewEnabled == true)
        appState.cancelRecording()
        #expect(session.livePreviewEnabled == false)

        let reloaded = AppState(
            defaults: defaults,
            session: DictationSession(audio: MockRoutingAudio(), transcriber: MockRoutingTranscriber(text: "Hi"), idleUnloadDelay: nil),
            keyboard: DictationKeyboard(hotkeys: MockRoutingHotkeys()),
            autoWarmUp: false,
            enableFocusTracking: false,
            isMicrophoneAuthorized: { true }
        )
        #expect(reloaded.showEnhanceStreamInPill == true)
    }

    @Test func singleWordOnsetYeahNeverOverwritesFinalYesAndAuditPoliciesHold() {
        var single = PreviewStabilizer(commitMode: .wordByWord)
        _ = single.observeStep("Yeah")
        let early = single.observeStep("Yeah", settled: true)
        #expect(early.committed == nil)
        _ = single.settleStep(commitTrailingPeriod: false)
        #expect(single.committed == "Yeah")
        let reconciled = single.reconcileFinalWithMetadata("Yes.")
        #expect(reconciled.text == "Yes.")
        #expect(reconciled.replacedSingleWordOnset == true)

        var multi = PreviewStabilizer(commitMode: .wordByWord)
        _ = multi.observeStep("All right let us ship")
        _ = multi.observeStep("All right let us ship this")
        #expect(multi.committed == "All right let")
        let multiFinal = multi.reconcileFinalWithMetadata("Alright let us ship this.")
        #expect(multiFinal.text == "All right let us ship this.")
        #expect(multiFinal.replacedSingleWordOnset == false)

        let base: Duration = .milliseconds(180)
        #expect(DictationSession.adaptivePreviewInterval(base: base, tailSampleCount: 32_000) == .milliseconds(180))
        #expect(DictationSession.adaptivePreviewInterval(base: base, tailSampleCount: 80_000) == .milliseconds(240))
        #expect(DictationSession.adaptivePreviewInterval(base: base, tailSampleCount: 160_000) == .milliseconds(300))

        #expect(PillLayout.size(for: .error("Short error")).height == PillLayout.bar.height)
        #expect(PillLayout.size(for: .error("Claude Code: You've hit your 5-hour limit")).height == 52)

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(
            defaults: defaults,
            session: DictationSession(audio: MockRoutingAudio(), transcriber: MockRoutingTranscriber(text: "Yes"), idleUnloadDelay: nil),
            keyboard: DictationKeyboard(hotkeys: MockRoutingHotkeys()),
            autoWarmUp: false,
            enableFocusTracking: false,
            isMicrophoneAuthorized: { true }
        )
        state.autoPaste = true
        #expect(state.shouldEvaporateCompletion(pasted: true) == true)
        #expect(state.shouldEvaporateCompletion(pasted: false) == false)
        state.autoPaste = false
        #expect(state.shouldEvaporateCompletion(pasted: false) == true)
    }
}

@MainActor
private final class MockRoutingAudio: DictationAudio {
    var onLevelsUpdate: (@Sendable ([Float], Double) -> Void)?
    var onConfigurationLost: (() -> Void)?
    let samples: [Float]
    init(samples: [Float] = []) { self.samples = samples }
    func start(deviceID: AudioInputDevice.ID?) throws {}
    func previewSamples(from offset: Int, since count: Int) -> (samples: [Float], count: Int)? {
        guard count < samples.count else { return nil }
        return (Array(samples.dropFirst(offset)), samples.count)
    }
    func setMuted(_ muted: Bool) {}
    func stop() -> [Float] { samples }
    func cancel() {}
}

private struct MockRoutingTranscriber: DictationTranscriber {
    let text: String
    func warmUp() async throws {}
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        TranscriptionResult(
            text: text,
            audioDurationSeconds: Double(samples.count) / Double(ParakeetEngine.sampleRate),
            inferenceDurationSeconds: 0.05,
            tokenCount: max(1, text.split(separator: " ").count)
        )
    }
}

@MainActor
private final class MockRoutingHotkeys: DictationHotkeys {
    var onMainKeyDown: (() -> Void)?
    var onMainKeyChordUsed: (() -> Void)?
    var onMainKeyUp: (() -> Void)?
    var onPromptChordDown: (() -> Void)?
    var onPromptPressed: (() -> Void)?
    var onEscapePressed: (() -> Void)?
    func register(shortcut: DictationShortcut) -> Bool { true }
    func suspend() {}
    func setEscapeCaptureEnabled(_ enabled: Bool) {}
    var onReturnPressed: (() -> Void)?
    func setReturnCaptureEnabled(_ enabled: Bool) {}
}
