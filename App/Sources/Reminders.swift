import AlarmKit
import Core
import SwiftUI
import UserNotifications

/// Keeps the owner's reminders and has iOS deliver them, so they arrive even if Alden isn't running.
@MainActor
final class Reminders {
    let list = ReminderList(file: Store.folder.appending(path: "reminders.json"))
    /// Hands one to iOS. Replaced in tests, where nobody can answer a permission question.
    var deliver: (Reminder) async -> Delivery = { await Reminders.schedule($0) }
    /// Silences whatever is ringing. False if nothing was.
    var silence: () -> Bool = { Loud.stop() }
    enum Delivery { case rings, notifies, nothing }

    /// Sets one and says what was set.
    func set(_ kind: Reminder.Kind, _ text: String, _ date: Date, _ repeats: Reminder.Repeats?) async -> String {
        list.tidy()
        // iOS keeps at most 64 waiting for one app.
        guard list.coming().count < 50 else { return "You have 50 set already. Cancel a few first." }
        let r = Reminder(kind: kind, text: text, date: date, repeats: repeats)
        do { try list.add(r) } catch { return "I couldn't save that. The phone may be out of space." }
        let shown = await deliver(r)
        let when = Clock.say(date) + (repeats.map { ", and \($0.name) after" } ?? "")
        let done = switch kind {
        case .timer: "\(Clock.say(seconds: date.timeIntervalSinceNow))\(text.isEmpty ? "" : " for the \(text)"), starting now."
        case .alarm: "Alarm set for \(when)."
        case .reminder: text.isEmpty ? "I'll remind you \(when)." : "I'll remind you \(when): \(text)."
        }
        // Never let the owner trust an alarm that silent mode could swallow.
        if shown == .notifies, repeats == .monthly, kind == .alarm { return done + " iPhone alarms can't repeat monthly, so it's a notification, and silent mode would hide it." }
        if shown == .notifies, kind != .reminder { return done + " But I'm not allowed to set real alarms, so it's only a notification, and silent mode would hide it. Turn on alarms for me in the iPhone's Settings." }
        return shown != .nothing ? done : done + " But notifications are off for me, so I can only say it aloud while I'm listening. You can turn them on in the iPhone's Settings."
    }

    func cancel(_ ids: Set<UUID>) throws {
        try list.remove(ids)
        let names = ids.flatMap { id in ["reminder-\(id)"] + (2...6).map { "reminder-\(id)-\($0)" } }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: names)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: names)
        for id in ids { try? AlarmManager.shared.cancel(id: id) }
    }

    /// Asked with the app open, so the first alarm set with the screen off isn't refused.
    static func askPermission() async { await Loud.ask() }

    private static func schedule(_ r: Reminder) async -> Delivery {
        // Alarms and timers sound even on silent. An ordinary notification goes in too, in case that fails.
        let loud = r.kind == .reminder ? false : await Loud.schedule(r)
        let center = UNUserNotificationCenter.current()
        // With the screen off nobody could answer iOS's question.
        if await center.notificationSettings().authorizationStatus == .notDetermined, UIApplication.shared.applicationState != .active { return loud ? .rings : .nothing }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return loud ? .rings : .nothing }
        let content = UNMutableNotificationContent()
        content.title = r.kind == .reminder ? "Reminder" : r.kind == .alarm ? "Alarm" : "Timer"
        content.body = r.kind == .reminder ? r.text.prefix(1).uppercased() + r.text.dropFirst() : r.announcement
        content.sound = .default
        let parts: Set<Calendar.Component> = switch r.repeats {
        case .daily, .weekdays: [.hour, .minute]
        case .weekly: [.weekday, .hour, .minute]
        case .monthly: [.day, .hour, .minute]
        case nil: [.year, .month, .day, .hour, .minute, .second]
        }
        // iOS has no "weekdays", so that's five weekly ones, Monday to Friday.
        if r.repeats == .weekdays {
            for day in 2...6 {
                var at = Calendar.current.dateComponents(parts, from: r.date); at.weekday = day
                do { try await center.add(UNNotificationRequest(identifier: "reminder-\(r.id)-\(day)", content: content, trigger: UNCalendarNotificationTrigger(dateMatching: at, repeats: true))) } catch { return loud ? .rings : .nothing }
            }
            return loud ? .rings : .notifies
        }
        // A timer is a length of time, so a change of clocks or time zone mustn't move it.
        let trigger: UNNotificationTrigger = r.kind == .timer ? UNTimeIntervalNotificationTrigger(timeInterval: max(1, r.date.timeIntervalSinceNow), repeats: false)
            : UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents(parts, from: r.date), repeats: r.repeats != nil)
        do { try await center.add(UNNotificationRequest(identifier: "reminder-\(r.id)", content: content, trigger: trigger)); return loud ? .rings : .notifies } catch { return loud ? .rings : .nothing }
    }
}

/// Alarms from iOS itself, which ring on silent and through a Focus.
private enum Loud {
    struct Nothing: AlarmMetadata {}

    static func ask() async {
        guard AlarmManager.shared.authorizationState == .notDetermined, await UIApplication.shared.applicationState == .active else { return }
        _ = try? await AlarmManager.shared.requestAuthorization()
    }
    static func stop() -> Bool {
        let ringing = ((try? AlarmManager.shared.alarms) ?? []).filter { $0.state == .alerting }
        for a in ringing { try? AlarmManager.shared.stop(id: a.id) }
        return !ringing.isEmpty
    }

    static func schedule(_ r: Reminder) async -> Bool {
        do {
            if AlarmManager.shared.authorizationState == .notDetermined, await UIApplication.shared.applicationState != .active { return false }
            guard try await AlarmManager.shared.requestAuthorization() == .authorized else { return false }
            let title = r.text.isEmpty ? (r.kind == .timer ? "Timer" : "Alarm") : r.text
            let stop = AlarmButton(text: "Stop", textColor: .black, systemImageName: "stop.fill")
            // No countdown on the Lock Screen: iOS drops alarms that promise one without a widget to draw it.
            let look = AlarmPresentation(alert: .init(title: "\(title)", stopButton: stop))
            let attributes = AlarmAttributes<Nothing>(presentation: look, metadata: Nothing(), tintColor: .orange)
            guard let schedule = when(r) else { return false }
            _ = try await AlarmManager.shared.schedule(id: r.id, configuration: .alarm(schedule: schedule, attributes: attributes))
            return true
        } catch {
            Store.log("alarm not accepted: \(error.localizedDescription)")
            return false
        }
    }

    /// Nil for once a month, which iOS alarms can't do.
    private static func when(_ r: Reminder) -> Alarm.Schedule? {
        guard let repeats = r.repeats else { return .fixed(r.date) }
        let c = Calendar.current.dateComponents([.hour, .minute, .weekday], from: r.date)
        let week: [Locale.Weekday] = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]
        let days: [Locale.Weekday]
        switch repeats {
        case .daily: days = week
        case .weekdays: days = Array(week[1...5])
        case .weekly: days = [week[(c.weekday ?? 1) - 1]]
        case .monthly: return nil
        }
        return .relative(.init(time: .init(hour: c.hour ?? 0, minute: c.minute ?? 0), repeats: .weekly(days)))
    }
}
