import Foundation
import Testing
@testable import Dictate

@MainActor
struct LiveTyperTests {
    private func typer(_ field: MemoryField) -> LiveTyper {
        LiveTyper(pid: 900_000, access: field)
    }

    private func curlQuotes(_ text: String) -> String { text.replacingOccurrences(of: "'", with: "’") }

    @Test func nativeFieldIsWrittenDirectlyWithContextualSpacing() async {
        let field = MemoryField("Thanks")
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "See you"))
        #expect(await typer.updateAsync(to: "See you soon."))
        #expect(field.text == "Thanks see you soon.")
        #expect(field.caret == 20)
        #expect(field.keys.isEmpty)
    }

    @Test func autocorrectedTextIsAdoptedAndLaterWritesOnlyAppend() async {
        let field = MemoryField()
        field.autocorrect = curlQuotes
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "I don't"))
        #expect(await typer.updateAsync(to: "I don't know"))
        #expect(field.text == "I don’t know")
        #expect(typer.typed == "I don’t know")
        #expect(field.caret == 12)
        #expect(field.keys.isEmpty)
    }

    @Test func textReformattedAfterWritingIsResynced() async {
        let field = MemoryField()
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "I don't"))
        field.inputs[MemoryField.main]!.text = "I don’t"
        #expect(await typer.updateAsync(to: "I don't know"))
        #expect(field.text == "I don’t know")
        #expect(field.caret == 12)
        #expect(field.keys.isEmpty)
    }

    @Test func textTheUserReplacedIsNeverOverwritten() async {
        let field = MemoryField()
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "Hello"))
        field.inputs[MemoryField.main]!.text = "Howdy"
        #expect(await typer.updateAsync(to: "Hello there"))
        #expect(field.text == "Howdy there")
        #expect(!field.keys.contains { if case .delete = $0 { true } else { false } })
    }

    @Test func refusedFirstWriteFallsBackToKeystrokes() async {
        let field = MemoryField()
        field.refusesWrites = true
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "Hello"))
        #expect(field.text == "Hello")
        #expect(field.caret == 5)
        #expect(!field.keys.isEmpty)
    }

    @Test func laterRefusedWritesAreRetriedBeforeKeystrokes() async {
        let field = MemoryField()
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "Hello"))
        field.refusesWrites = true
        #expect(await typer.updateAsync(to: "Hello there") == false)
        #expect(await typer.updateAsync(to: "Hello there") == false)
        #expect(field.keys.isEmpty)
        #expect(await typer.updateAsync(to: "Hello there"))
        #expect(field.text == "Hello there")
        #expect(field.caret == 11)
    }

    @Test func refusedTextAfterSelectingDoesNotLetDeleteTakeTheSelection() async {
        let field = MemoryField()
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "Hello wrld"))
        field.refusesText = true
        for _ in 0..<3 { await typer.updateAsync(to: "Hello world", allowShrink: true) }
        #expect(field.text == "Hello world")
        #expect(typer.typed == "Hello world")
    }

    @Test func nativeFieldIsStillWrittenInTheBackground() async {
        let field = MemoryField()
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "Hello"))
        field.isFrontmost = false
        #expect(await typer.updateAsync(to: "Hello there"))
        #expect(field.text == "Hello there")
    }

    @Test func keystrokeFieldHoldsBackARewriteWithoutBackspaces() async {
        let field = MemoryField(writable: false)
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "Meet at noon"))
        #expect(await typer.updateAsync(to: "Something else", maxBackspaces: 0) == false)
        #expect(typer.appendStalled)
        #expect(field.text == "Meet at noon")
        #expect(await typer.updateAsync(to: "Meet at nine", allowShrink: true))
        #expect(!typer.appendStalled)
        #expect(field.text == "Meet at nine")
        #expect(field.caret == 12)
    }

    @Test func terminalsGetSpacesInsteadOfReturns() async {
        let field = MemoryField(writable: false)
        field.bundleIdentifier = "com.apple.Terminal"
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "ls\nrm"))
        #expect(field.text == "ls rm")
    }

    @Test func passwordFieldsGetNothing() async {
        let field = MemoryField()
        field.inputs[MemoryField.main]!.secure = true
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "hunter two") == false)
        #expect(typer.refusedSecureField)
        #expect(field.text.isEmpty)
        #expect(field.keys.isEmpty)
    }

    @Test func keystrokesStopWhenFocusIsLost() async {
        let field = MemoryField(writable: false)
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "Hello"))
        field.focus = nil
        #expect(await typer.updateAsync(to: "Hello there") == false)
        #expect(!typer.isStalled)
        #expect(await typer.updateAsync(to: "Hello there") == false)
        #expect(typer.isStalled)
        #expect(field.text == "Hello")
    }

    @Test func keystrokesFollowAnotherInputButNotAPasswordOne() async {
        let field = MemoryField(writable: false)
        field.inputs[MemoryField.other] = .init(writable: false, secure: true)
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "Hello"))
        field.focus = MemoryField.other
        #expect(await typer.updateAsync(to: "Hello there") == false)
        #expect(typer.refusedSecureField)
        #expect(field.inputs[MemoryField.other]!.text.isEmpty)
        field.inputs[MemoryField.other]!.secure = false
        #expect(await typer.updateAsync(to: "Hello there"))
        #expect(typer.reanchored)
        #expect(field.inputs[MemoryField.other]!.text == " there")
        #expect(typer.finalBackspaceLimit(for: "Hello there.", allowShrink: false) == 0)
    }

    @Test func undoRestoresTheSelectionItReplaced() async {
        let field = MemoryField("Say goodbye now")
        field.inputs[MemoryField.main]!.selection = NSRange(location: 4, length: 7)
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "hello"))
        #expect(field.text == "Say hello now")
        #expect(field.caret == 9)
        #expect(await typer.revertAsync())
        #expect(field.text == "Say goodbye now")
        #expect(field.keys.isEmpty)
    }

    @Test func undoByKeystrokesRefocusesAndDeletesOnlyTheTypedText() async {
        let field = MemoryField("Note: ", writable: false)
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "call Sam"))
        field.focus = nil
        field.isFrontmost = false
        #expect(await typer.revertAsync() == false)
        #expect(await typer.revertAsync(allowAppSwitch: true, requireVerification: true))
        #expect(field.text == "Note: ")
        #expect(field.caret == 6)
    }

    @Test func undoLeavesTextAloneOnceTheCaretMoved() async {
        let field = MemoryField(writable: false)
        let typer = typer(field)
        #expect(await typer.updateAsync(to: "Hello there"))
        field.inputs[MemoryField.main]!.selection = NSRange(location: 3, length: 0)
        #expect(await typer.revertAsync() == false)
        #expect(field.text == "Hello there")
    }
}
