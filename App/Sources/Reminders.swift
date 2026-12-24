import AlarmKit
import Core
import SwiftUI
import UserNotifications

/// Keeps the owner's reminders and has iOS deliver them, so they arrive even if Alden isn't running.
@MainActor
final class Reminders {
    let list = ReminderList(file: Store.folder.appending(path: "reminders.json"))
    /// Hands one to iOS. Replaced in tests, where nobody can answer a permission question.
    var deliver: (Reminder) async -> Bool = { await Reminders.schedule($0) }

    /// Sets one and says what was set.
    func set(_ kind: Reminder.Kind, _ text: String, _ date: Date, _ repeats: Reminder.Repeats?) async -> String {
        list.tidy()
        // iOS keeps at most 64 waiting for one app.
        guard list.coming().count < 50 else { return "You have 50 set already. Cancel a few first." }
        let r = Reminder(kind: kind, text: text, date: date, repeats: repeats)
        do { try list.add(r) } catch { return "I couldn't save that. The phone may be out of space." }
        let shown = await deliver(r)
        let when = Clock.say(date) + (repeats == .daily ? ", and every day after" : repeats == .weekly ? ", and every week after" : "")
        let done = switch kind {
        case .timer: "\(Clock.say(seconds: date.timeIntervalSinceNow))\(text.isEmpty ? "" : " for the \(text)"), starting now."
        case .alarm: "Alarm set for \(when)."
        case .reminder: text.isEmpty ? "I'll remind you \(when)." : "I'll remind you \(when): \(text)."
        }
        return shown ? done : done + " But notifications are off for me, so I can only say it aloud while I'm listening. You can turn them on in the iPhone's Settings."
    }

    func cancel(_ ids: Set<UUID>) throws {
        try list.remove(ids)
        let names = ids.map { "reminder-\($0)" }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: names)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: names)
        for id in ids { try? AlarmManager.shared.cancel(id: id) }
    }

    private static func schedule(_ r: Reminder) async -> Bool {
        // Alarms and timers sound even on silent. An ordinary notification goes in too, in case that fails.
        let loud = r.kind == .reminder ? false : await Loud.schedule(r)
        let center = UNUserNotificationCenter.current()
        // With the screen off nobody could answer iOS's question.
        if await center.notificationSettings().authorizationStatus == .notDetermined, UIApplication.shared.applicationState != .active { return loud }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return loud }
        let content = UNMutableNotificationContent()
        content.title = r.kind == .reminder ? "Reminder" : r.kind == .alarm ? "Alarm" : "Timer"
        content.body = r.kind == .reminder ? r.text.prefix(1).uppercased() + r.text.dropFirst() : r.announcement
        content.sound = .default
        let parts: Set<Calendar.Component> = r.repeats == .daily ? [.hour, .minute] : r.repeats == .weekly ? [.weekday, .hour, .minute] : [.year, .month, .day, .hour, .minute, .second]
        let trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents(parts, from: r.date), repeats: r.repeats != nil)
        do { try await center.add(UNNotificationRequest(identifier: "reminder-\(r.id)", content: content, trigger: trigger)); return true } catch { return loud }
    }
}

/// Alarms from iOS itself, which ring on silent and through a Focus.
private enum Loud {
    struct Nothing: AlarmMetadata {}

    static func schedule(_ r: Reminder) async -> Bool {
        do {
            if AlarmManager.shared.authorizationState == .notDetermined, await UIApplication.shared.applicationState != .active { return false }
            guard try await AlarmManager.shared.requestAuthorization() == .authorized else { return false }
            let title = r.text.isEmpty ? (r.kind == .timer ? "Timer" : "Alarm") : r.text
            let stop = AlarmButton(text: "Stop", textColor: .black, systemImageName: "stop.fill")
            // No countdown on the Lock Screen: iOS drops alarms that promise one without a widget to draw it.
            let look = AlarmPresentation(alert: .init(title: "\(title)", stopButton: stop))
            let attributes = AlarmAttributes<Nothing>(presentation: look, metadata: Nothing(), tintColor: .orange)
            _ = try await AlarmManager.shared.schedule(id: r.id, configuration: .alarm(schedule: when(r), attributes: attributes))
            return true
        } catch {
            Store.log("alarm not accepted: \(error.localizedDescription)")
            return false
        }
    }

    private static func when(_ r: Reminder) -> Alarm.Schedule {
        guard let repeats = r.repeats else { return .fixed(r.date) }
        let c = Calendar.current.dateComponents([.hour, .minute, .weekday], from: r.date)
        let week: [Locale.Weekday] = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]
        let days = repeats == .daily ? week : [week[(c.weekday ?? 1) - 1]]
        return .relative(.init(time: .init(hour: c.hour ?? 0, minute: c.minute ?? 0), repeats: .weekly(days)))
    }
}
