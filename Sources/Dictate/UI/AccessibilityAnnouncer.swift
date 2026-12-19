import AppKit

/// Speaks short status changes through VoiceOver; the pill is a non-activating panel,
/// so its visual changes are otherwise silent.
@MainActor
enum AccessibilityAnnouncer {
    static func announce(_ text: String) {
        guard !text.isEmpty else { return }
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
    }
}
