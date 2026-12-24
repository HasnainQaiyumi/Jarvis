import Foundation

/// Finds the day a question is about, such as "yesterday" or "on Monday".
enum When {
    static func find(in text: String, now: Date, calendar: Calendar) -> (range: Range<Date>, rest: String)? {
        let t = text.lowercased(), today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today }
        func hour(_ h: Int, _ base: Date) -> Date { calendar.date(byAdding: .hour, value: h, to: base) ?? base }
        let options: [(String, Range<Date>)] = [
            ("the day before yesterday", day(-2)..<day(-1)),
            ("yesterday morning", day(-1)..<hour(12, day(-1))),
            ("yesterday afternoon", hour(12, day(-1))..<hour(18, day(-1))),
            ("yesterday evening", hour(17, day(-1))..<hour(4, today)), ("last night", hour(17, day(-1))..<hour(4, today)),
            ("this morning", today..<hour(12, today)), ("this afternoon", hour(12, today)..<hour(18, today)),
            ("earlier today", today..<day(1)), ("yesterday", day(-1)..<today), ("today", today..<day(1)),
            ("this week", day(-6)..<day(1)), ("last week", day(-13)..<day(-6)), ("this month", day(-30)..<day(1)),
        ]
        for (phrase, range) in options where match(t, "\\b\(phrase)\\b") != nil {
            return (range, t.replacingOccurrences(of: phrase, with: " "))
        }
        let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if let m = match(t, "\\b(?:on|last|since) (\(days.joined(separator: "|")))\\b"), let wanted = days.firstIndex(of: m[1]) {
            // The most recent one before today.
            let back = (calendar.component(.weekday, from: now) - 1 - wanted + 7) % 7
            let start = day(back == 0 ? -7 : -back)
            let end = m[0].hasPrefix("since") ? day(1) : calendar.date(byAdding: .day, value: 1, to: start) ?? start
            return (start..<end, t.replacingOccurrences(of: m[0], with: " "))
        }
        return nil
    }
}
