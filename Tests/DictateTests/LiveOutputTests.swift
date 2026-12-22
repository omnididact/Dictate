import AppKit
import Testing
@testable import Dictate

/// Field A is the memory app's main input, where recording starts; field B is a second one.
@MainActor
struct LiveOutputTests {
    private let field = MemoryField()

    init() {
        field.inputs[MemoryField.other] = MemoryField.Input()
    }

    private var a: String { field.text }
    private var b: String { field.inputs[MemoryField.other]!.text }

    private func output(lock: Bool = false) -> LiveOutput {
        let field = field
        // Starting with nothing focused makes the output pick field A, so it knows its target field.
        field.focus = nil
        return LiveOutput(
            destination: TextInjector.Destination(application: .current, restoreFromDictate: false),
            isDictation: true,
            lock: lock,
            environment: LiveOutput.Environment(
                options: { .init(autoPaste: true, typeWhileSpeaking: true, autoFocus: true) },
                access: { _ in field }
            )
        )
    }

    /// A typer's first write is asynchronous.
    private func wait(for condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// Commits `text` and waits for field `id` to hold `expected`.
    private func commit(_ text: String, to output: LiveOutput, reaching id: Int = MemoryField.main,
                        as expected: String) async throws {
        output.commit(text)
        try await wait { field.inputs[id]!.text == expected }
    }

    private func click(_ id: Int, _ output: LiveOutput) {
        field.focus = id
        output.focusChanged(FocusChangeEvent(
            application: .current, focusedElement: MemoryField.element(id), hasTextInput: true,
            isSecureInput: false, isAddressBar: false, isTerminal: false, fieldLabel: nil,
            isInitialAppActivation: false
        ))
    }

    @Test func followingToAnotherFieldSendsOnlyNewWordsThere() async throws {
        let output = output()
        try await commit("One.", to: output, as: "One.")
        click(MemoryField.other, output)
        await output.settle()
        try await commit("One. Two.", to: output, reaching: MemoryField.other, as: "Two.")
        #expect(a == "One.")
        #expect(b == "Two.")
    }

    @Test func lockedOutputKeepsWritingTheFirstField() async throws {
        let output = output(lock: true)
        try await commit("One.", to: output, as: "One.")
        click(MemoryField.other, output)
        await output.settle()
        try await commit("One. Two.", to: output, as: "One. Two.")
        #expect(a == "One. Two.")
        #expect(b == "")

        output.toggleLock()
        click(MemoryField.other, output)
        await output.settle()
        try await commit("One. Two. Three.", to: output, reaching: MemoryField.other, as: "Three.")
        #expect(a == "One. Two.")
        #expect(b == "Three.")
    }

    @Test func focusChangeDuringAHandoffIsHandledAfterIt() async throws {
        let output = output()
        try await commit("One.", to: output, as: "One.")
        click(MemoryField.other, output)
        click(MemoryField.main, output)
        await output.settle()
        try await commit("One. Two.", to: output, as: "One. Two.")
        #expect(a == "One. Two.")
        #expect(b == "")
    }

    @Test func pauseRemovesLiveTextAndResumeTypesItOnce() async throws {
        let output = output()
        try await commit("One.", to: output, as: "One.")
        output.pause()
        output.commit("One. Two.")
        await output.settle()
        #expect(a == "")

        output.resume()
        output.pause()
        output.resume()
        await output.settle()
        try await wait { a == "One. Two." }
        #expect(a == "One. Two.")
    }

    @Test func pauseDuringAHandoffTypesIntoNeitherField() async throws {
        let output = output()
        try await commit("One.", to: output, as: "One.")
        click(MemoryField.other, output)
        output.pause()
        await output.settle()
        #expect(a == "")
        #expect(b == "")

        output.resume()
        await output.settle()
        try await wait { b == "One." }
        #expect(a == "")
        #expect(b == "One.")
    }

    @Test func stopBeforeAQueuedHandoffBeginsDeliversToTheNewField() async throws {
        let output = output()
        try await commit("One.", to: output, as: "One.")
        click(MemoryField.other, output)
        output.stop()
        #expect(CFEqual(output.destination?.preferredElement, MemoryField.element(MemoryField.other)))

        let delivered = await output.deliver("One. Two.")
        #expect(delivered.delivery == .pasted)
        #expect(a == "One.")
        #expect(b == "Two.")
    }

    @Test func nothingFollowsFocusAfterStop() async throws {
        let output = output()
        try await commit("One.", to: output, as: "One.")
        output.stop()
        click(MemoryField.other, output)
        _ = await output.deliver("One. Two.")
        #expect(a == "One. Two.")
        #expect(b == "")
    }

    @Test func cancelTakesBackOnlyTheCurrentFieldsText() async throws {
        let output = output()
        try await commit("One.", to: output, as: "One.")
        click(MemoryField.other, output)
        await output.settle()
        try await commit("One. Two.", to: output, reaching: MemoryField.other, as: "Two.")
        output.cancel()
        #expect(a == "One.")
        #expect(b == "")
    }

    @Test func cancelDuringAHandoffLeavesBothFieldsEmpty() async throws {
        let output = output()
        try await commit("One.", to: output, as: "One.")
        click(MemoryField.other, output)
        output.cancel()
        await output.settle()
        #expect(a == "")
        #expect(b == "")
    }
}
