import Foundation
import Testing
@testable import Dictate

struct PromptEnhancerTests {
    @Test func clipboardDraftRequiresReviewAndPreservesFormatting() throws {
        #expect(throws: PromptError.noClipboardText) { try PromptReview.clipboardDraft(nil) }
        #expect(throws: PromptError.noClipboardText) { try PromptReview.clipboardDraft(" \n") }
        #expect(throws: PromptError.tooLong) { try PromptReview.clipboardDraft(String(repeating: "a", count: 16_001)) }
        let draft = try PromptReview.clipboardDraft("Fix this:\n  return 42")
        #expect(draft.isDraft)
        #expect(draft.text(original: false) == "Fix this:\n  return 42")
        #expect(!PromptReview(entry: draft.entry, failure: "Timeout").isDraft)
    }

    @Test func olderHistoryAndRewrittenPromptsRoundTrip() throws {
        let data = Data(#"{"id":"0DD7C1E4-83EC-4009-AAC8-9F9B68EEE114","text":"Keep this verbatim.","timestamp":12,"audioDuration":3,"inferenceDuration":0.1}"#.utf8)
        var entry = try JSONDecoder().decode(TranscriptionEntry.self, from: data)
        #expect(entry.enhanced == nil)
        #expect(PromptReview(entry: entry, failure: "Offline").text(original: false) == entry.text)
        entry.enhanced = PromptRevision(text: "New version.", provider: .claude, style: .general)
        let saved = try JSONEncoder().encode(entry)
        let restored = try JSONDecoder().decode(TranscriptionEntry.self, from: saved)
        #expect(restored == entry)
        let review = PromptReview(entry: restored, failure: nil)
        #expect(review.text(original: true) == "Keep this verbatim.")
        #expect(review.text(original: false) == "New version.")
    }

    @Test func codexUsesLunaForBothPromptStyles() throws {
        for style in PromptStyle.allCases {
            let arguments = PromptEnhancer(provider: .codex, style: style).arguments
            let index = try #require(arguments.firstIndex(of: "--model"))
            #expect(arguments[index + 1] == "gpt-6-luna")
            #expect(arguments.contains("model_reasoning_effort=\"low\""))
        }
    }

    @Test func chosenModelAndEffortReachBothCLIs() throws {
        let codex = PromptEnhancer(provider: .codex, style: .code, model: "gpt-6-sol", effort: "high").arguments
        #expect(codex[try #require(codex.firstIndex(of: "--model")) + 1] == "gpt-6-sol")
        #expect(codex.contains("model_reasoning_effort=\"high\""))

        let claude = PromptEnhancer(provider: .claude, style: .code, model: "opus", effort: "max").arguments
        #expect(claude[try #require(claude.firstIndex(of: "--model")) + 1] == "opus")
        #expect(claude[try #require(claude.firstIndex(of: "--effort")) + 1] == "max")

        let claudeDefault = PromptEnhancer(provider: .claude, style: .code, effort: "bogus").arguments
        #expect(!claudeDefault.contains("--model"))
        #expect(claudeDefault[try #require(claudeDefault.firstIndex(of: "--effort")) + 1] == "low")
    }

    @Test func providersRejectEmptyOrFailedRewrites() throws {
        let codex = PromptEnhancer(provider: .codex, style: .code)
        let claude = PromptEnhancer(provider: .claude, style: .general)
        #expect(try codex.decode(Data("   Keep file.ts.\n".utf8)) == "Keep file.ts.")
        #expect(throws: PromptError.self) { try codex.decode(Data("  \n".utf8)) }
        #expect(try claude.decode(Data(#"{"is_error":false,"result":"Updated."}"#.utf8)) == "Updated.")
        #expect(throws: PromptError.self) { try claude.decode(Data(#"{"is_error":true,"result":"Offline"}"#.utf8)) }
        #expect(throws: PromptError.self) { try claude.decode(Data("invalid".utf8)) }
    }

    @Test func rejectEmptyAndExcessiveDraftsBeforeLaunchingProvider() async {
        let service = PromptEnhancer(provider: .codex, style: .code)
        await #expect(throws: PromptError.empty) { try await service.enhance("  \n") }
        await #expect(throws: PromptError.tooLong) { try await service.enhance(String(repeating: "a", count: 16_001)) }
    }

    @Test func processPassesMultilineDraftLiterally() async throws {
        let draft = "Don't expand $HOME or $(echo hi).\n--help\n" + String(repeating: "é", count: 15_000)
        let output = try await PromptWorker().send(executable: URL(fileURLWithPath: "/bin/cat"),
            arguments: [], input: draft, provider: .codex, timeout: .seconds(3))
        #expect(output == Data(draft.utf8))
    }

    private func delayedProcess(timeout: Duration) async throws -> Data {
        try await PromptWorker().send(executable: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["5"], input: "", provider: .claude, timeout: timeout)
    }

    @Test func slowProviderTimesOut() async {
        await #expect(throws: PromptError.timeout) { try await delayedProcess(timeout: .milliseconds(100)) }
    }

    @Test func cancellingProviderDoesNotReturnAResult() async throws {
        let task = Task { try await delayedProcess(timeout: .seconds(6)) }
        try await Task.sleep(for: .milliseconds(120))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func reviewExpandsAboveDockAndFitsNearDisplayEdges() {
        let screen = CGRect(x: -1600, y: 70, width: 1600, height: 900)
        let entry = TranscriptionEntry(text: "Sample", audioDuration: 3, inferenceDuration: 0.1)
        let review = DictationState.promptReview(PromptReview(entry: entry, failure: nil))
        let bar = PillLayout.frame(size: PillLayout.size(for: .enhancing("Codex")), in: screen, center: nil)
        let expanded = PillLayout.frame(size: PillLayout.size(for: review), in: screen, center: nil)
        #expect(expanded.minY == bar.minY)
        #expect(expanded.midX == bar.midX)
        #expect(expanded.height > bar.height)
        #expect(PillLayout.isVisible(state: review, autoHide: true))
        #expect(screen.contains(PillLayout.frame(size: expanded.size, in: screen, center: CGPoint(x: -2, y: 969))))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DICTATE_TEST_AI"] == "1"),
          arguments: PromptProvider.allCases)
    func installedProviderRewritesSyntheticDraft(_ provider: PromptProvider) async throws {
        let draft = "uh fix the search bar so hitting Escape clears the query but don't close the window and add a regression test."
        let result = try await PromptEnhancer(provider: provider, style: .code).enhance(draft)
        #expect(result != draft)
        #expect(result.localizedCaseInsensitiveContains("Escape"))
        #expect(result.localizedCaseInsensitiveContains("window"))
        #expect(result.localizedCaseInsensitiveContains("test"))
    }
}
