import Foundation

/// Shortcut text shown in the UI, derived from the dictation key so every screen agrees.
extension DictationShortcut {
    var enhanceLabel: String { "\(displayLabel) + Right ⌘" }
    var undoLabel: String { "\(displayLabel) + ⌫" }
}
