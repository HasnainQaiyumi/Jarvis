import UserNotifications

/// Tells the owner if listening has died. iOS can close any app without warning it, so a message is
/// always waiting a few minutes ahead, and pushed back for as long as the app is alive.
enum Watchdog {
    private static let id = "asleep"

    static func askPermission() async { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }

    static func alive() {
        let message = UNMutableNotificationContent()
        message.title = "I've stopped listening"
        message.body = "iOS closed me, or another app took the microphone. Tap to wake me."
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: message, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 300, repeats: false)))
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }

    /// Straight away, when listening can't be brought back without the owner.
    static func now(_ why: String) {
        let message = UNMutableNotificationContent()
        message.title = "Tap to wake me"
        message.body = why
        message.sound = .default
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: message, trigger: nil))
    }

    static func stop() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }
}
