/// One Enhanced prompt review, from the draft to its outcome. `AppState.review` holds the open one and
/// replaces or drops it whole. It stays open while a spoken edit of its selection is being recorded.
struct PromptReview {
    enum Origin {
        /// Text selected in another app.
        case selection(TextSelectionSnapshot)
        case clipboard
        /// A dictated draft or a History entry.
        case prompt
    }

    enum Outcome {
        case replace(TranscriptionEntry, TextSelectionSnapshot, TextInjector.Destination?)
        case insert(TranscriptionEntry, TextInjector.Destination?)
        case copy(TranscriptionEntry)
        case dismissed
    }

    let origin: Origin
    /// Where an accepted version goes.
    var destination: TextInjector.Destination?
    var entry: TranscriptionEntry
    var failure: String?
    /// What the user said to change in the selection.
    var spokenEdit: String?
    var isEnhancing = false
    var showOriginal = false

    static func clipboardDraft(_ text: String?) throws -> PromptReview {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PromptError.noClipboardText
        }
        guard text.count <= PromptEnhancer.maxCharacters else { throw PromptError.tooLong }
        let entry = TranscriptionEntry(text: text, audioDuration: 0, inferenceDuration: 0)
        return PromptReview(origin: .clipboard, entry: entry)
    }

    var selection: TextSelectionSnapshot? {
        if case .selection(let selection) = origin { selection } else { nil }
    }

    var isDraft: Bool { entry.enhanced == nil && failure == nil }

    var title: String {
        switch origin {
        case .selection: "Selection"
        case .clipboard where isDraft: "Clipboard"
        case .clipboard, .prompt: "Prompt"
        }
    }

    func text(original: Bool) -> String {
        if !original, let revision = entry.enhanced { return revision.text }
        return entry.text
    }

    /// What taking the version on screen does. A draft has no version to take yet.
    func accept(copyOnly: Bool) -> Outcome? {
        guard !isDraft else { return nil }
        let accepted = TranscriptionEntry(text: text(original: showOriginal),
                                          audioDuration: entry.audioDuration, inferenceDuration: entry.inferenceDuration)
        if copyOnly { return .copy(accepted) }
        if let selection { return .replace(accepted, selection, destination) }
        return .insert(accepted, destination)
    }
}
