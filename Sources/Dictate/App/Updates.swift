import AppKit
import Observation
import Sparkle
import UserNotifications

@MainActor
enum Updates {
    static let reminder = UpdateReminder()
    static let controller = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: reminder,
        userDriverDelegate: reminder
    )

    /// Brings a found update's window to the front (Sparkle reuses the pending update).
    static func showAvailableUpdate() {
        controller.checkForUpdates(nil)
    }
}

/// Gentle update reminders for a menu-bar app. Without them Sparkle opens a scheduled update's
/// window behind other apps, where it's easy to miss. Instead, a found update marks the menu-bar
/// icon, adds a row to the popover and posts one notification; clicking any of them shows it.
@Observable
@MainActor
final class UpdateReminder: NSObject {
    nonisolated static let notificationID = "io.github.omnididact.Dictate.update-available"

    /// The version of a found update the user hasn't looked at yet.
    private(set) var availableVersion: String?
    @ObservationIgnored var onChange: (() -> Void)?

    /// Notifications need a real app bundle; tests run without one.
    private nonisolated static var canNotify: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    /// Call once at launch so clicking the notification shows the update.
    func activate() {
        guard Self.canNotify else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    private func remind(version: String) {
        availableVersion = version
        onChange?()
        guard Self.canNotify else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Dictate \(version) is available"
            content.body = "Click to see what's new and install it."
            let request = UNNotificationRequest(identifier: UpdateReminder.notificationID, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }

    private func clear() {
        guard availableVersion != nil else { return }
        availableVersion = nil
        onChange?()
        guard Self.canNotify else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notificationID])
    }
}

extension UpdateReminder: SPUUpdaterDelegate {}

extension UpdateReminder: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        // Show the window only when Sparkle would put it in front (e.g. right after launch);
        // otherwise remind gently instead of opening it behind other apps.
        immediateFocus
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        let version = update.displayVersionString
        let remind = !handleShowingUpdate && !state.userInitiated
        MainActor.assumeIsolated {
            if remind { self.remind(version: version) }
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { self.clear() }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { self.clear() }
    }
}

extension UpdateReminder: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Show the banner even while Dictate's popover or Settings is the active window.
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let isUpdate = response.notification.request.identifier == UpdateReminder.notificationID
        completionHandler()
        guard isUpdate else { return }
        Task { @MainActor in Updates.showAvailableUpdate() }
    }
}
