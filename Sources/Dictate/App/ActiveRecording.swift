import Foundation

/// Everything that belongs to one recording. It is replaced whole when a recording starts, is cancelled
/// or is handed to delivery, so nothing can leak into the next one.
struct ActiveRecording {
    var activeTarget: DictationTarget?
    var isTargetLocked = false
    var isTargetInBackground = false
    var promptRecording = false
    var liveTyper: LiveTyper?
    var liveTyperHealth: LiveTyperHealth?
    var liveBufferNotice = false
    var handoffTask: Task<Void, Never>?
    var handoffInProgress = false
    /// The committed text that earlier fields already received.
    var handoffCommittedPrefix = ""
    /// A focus change that arrived during a live-typing handoff, handled when it finishes.
    var pendingFocusEvent: FocusChangeEvent?
    /// Removes live text when prompt mode turns on mid-recording; awaited before typing resumes.
    var promptRevertTask: Task<Void, Never>?

    /// The part of `fullText` that belongs in the current field.
    @MainActor func liveSegment(of fullText: String) -> String {
        guard !handoffCommittedPrefix.isEmpty else { return fullText }
        if fullText.hasPrefix(handoffCommittedPrefix) {
            return String(fullText.dropFirst(handoffCommittedPrefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let tail = TextInjector.safeAppendOnlySuffix(old: handoffCommittedPrefix, new: fullText) {
            return tail.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let prefixWords = handoffCommittedPrefix.split(whereSeparator: \.isWhitespace).count
        return fullText.split(whereSeparator: \.isWhitespace).dropFirst(prefixWords).joined(separator: " ")
    }
}
