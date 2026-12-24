import Foundation

/// Something to be told about later.
public struct Reminder: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case reminder, alarm, timer }
    public enum Repeats: Codable, Sendable, Equatable { case daily, weekly }
    public let id: UUID
    public let kind: Kind
    /// What it's about: "call the dentist". Empty for a plain alarm or timer.
    public let text: String
    public let date: Date
    public let repeats: Repeats?

    public init(kind: Kind, text: String, date: Date, repeats: Repeats? = nil, id: UUID = UUID()) {
        self.id = id; self.kind = kind; self.text = text; self.date = date; self.repeats = repeats
    }

    /// The next time it's due after `now`, or nil once a one-off has passed.
    public func next(after now: Date, calendar: Calendar = .current) -> Date? {
        guard let repeats else { return date > now ? date : nil }
        guard date <= now else { return date }
        var parts = calendar.dateComponents([.hour, .minute], from: date)
        if repeats == .weekly { parts.weekday = calendar.component(.weekday, from: date) }
        return calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime)
    }

    /// Said aloud, or shown, when it's due.
    public var announcement: String {
        switch kind {
        case .timer: text.isEmpty ? "Your timer is up." : "Your \(text) timer is up."
        case .alarm: text.isEmpty ? "It's time. You asked for an alarm." : "It's time: \(text)."
        case .reminder: "A reminder: \(text)."
        }
    }
}

/// What the owner wants done about reminders, alarms and timers.
public enum ReminderRequest: Equatable, Sendable {
    case set(Reminder.Kind, text: String, date: Date, repeats: Reminder.Repeats?)
    /// Understood, except for when.
    case needsTime(Reminder.Kind, text: String)
    case list(Reminder.Kind?)
    /// Everything of a kind when `about` is nil.
    case cancel(Reminder.Kind?, about: String?)
}

extension ReminderRequest {
    /// Reads "remind me to call Sara at 5", "wake me at 7", "set a timer for ten minutes" and the like. Nil when it's none of those.
    public static func read(_ request: String, now: Date = .now, calendar: Calendar = .current) -> ReminderRequest? {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let t = Clock.digits(text)
        func m(_ p: String) -> [String]? { match(t, p, options: .caseInsensitive) }
        let please = "^(?:please )?(?:can you |could you |would you |will you )?(?:please )?"
        let kinds = "(reminders?|alarms?|timers?)"

        if let x = m("^(?:what|which|tell me|read|list|show)(?: me)?(?: are| is|'s)?(?: all)?(?: of)?(?: my| the| any)? ?\(kinds)(?: do i have| have i (?:got|set)| are set| are there)?(?: set| left)?$") ?? m("^(?:do i have|have i got|are there) (?:any |a )?\(kinds)(?: set)?$") {
            return .list(kind(x[1]))
        }
        if m("^(?:how long|how much time)(?: is| have i got| do i have)?(?: left)?(?: on)?(?: my| the)? ?(?:timer)?(?: left)?(?: on (?:my|the) timer)?$") != nil, m("left|timer") != nil { return .list(.timer) }
        if let x = m("\(please)(?:cancel|delete|remove|clear|stop|turn off|switch off)(?: all)?(?: of)?(?: my| the| that)? ?\(kinds)$") { return .cancel(kind(x[1]), about: nil) }
        if let x = m("\(please)(?:cancel|delete|remove|clear|turn off)(?: my| the| that)? \(kinds) (?:about|to|for|called|at|on) (.+)$") { return .cancel(kind(x[1]), about: x[2]) }
        if let x = m("\(please)(?:cancel|delete|remove|clear|turn off)(?: my| the| that)? (.+?) \(kinds)$") { return .cancel(kind(x[2]), about: x[1]) }

        // "Set a 10 minute timer", "set a timer for 10 minutes for the pasta", "timer 5 minutes"
        if let x = m("\(please)(?:set |start |give me |put on )?(?:me )?(?:a |an |my |another )?(?:(.+?) )?timer(?: for| of)?(?: (.+))?$"), m("^(?:what|who|why|how|when|where|is|the)\\b") == nil {
            let rest = [x[1], x[2]].filter { !$0.isEmpty }.joined(separator: " ")
            guard let (seconds, label) = Clock.duration(in: rest) else { return .needsTime(.timer, text: "") }
            return .set(.timer, text: tidy(label), date: now.addingTimeInterval(seconds), repeats: nil)
        }
        if let x = m("\(please)(?:wake me(?: up)?|set (?:me )?(?:an |my |another )?alarm|alarm)(?: (.+))?$") {
            guard let found = Clock.moment(in: x[1], now: now, calendar: calendar, waking: true) else { return .needsTime(.alarm, text: "") }
            return .set(.alarm, text: tidy(found.rest), date: found.date, repeats: found.repeats)
        }
        if let x = m("\(please)(?:remind me|set (?:me )?a reminder|make a reminder|add a reminder|reminder)(?: (.+))?$") {
            guard let found = Clock.moment(in: x[1], now: now, calendar: calendar) else { return .needsTime(.reminder, text: tidy(x[1])) }
            return .set(.reminder, text: tidy(found.rest), date: found.date, repeats: found.repeats)
        }
        return nil
    }

    /// The answer to "when?", put together with what was asked before.
    public static func complete(_ kind: Reminder.Kind, text: String, with answer: String, now: Date = .now, calendar: Calendar = .current) -> ReminderRequest? {
        let a = Clock.digits(answer.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)))
        if kind != .timer, let m = Clock.moment(in: a, now: now, calendar: calendar, waking: kind == .alarm) { return .set(kind, text: text, date: m.date, repeats: m.repeats) }
        return Clock.duration(in: a).map { .set(kind, text: text, date: now.addingTimeInterval($0.seconds), repeats: nil) }
    }

    private static func kind(_ s: String) -> Reminder.Kind { s.lowercased().hasPrefix("a") ? .alarm : s.lowercased().hasPrefix("t") ? .timer : .reminder }

    /// "to call Sara" becomes "call Sara".
    private static func tidy(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        while true {
            let next = sub(sub(out, "(?i)^(to|that|about|for|a|an|the|of|and)\\b\\s*", ""), "(?i)\\s+(at|on|in|for|by|and|to)$", "").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if next == out { return out }
            out = next
        }
    }
}

/// Reads times and lengths of time out of speech.
public enum Clock {
    private static let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen",
        "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50]
    private static let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    /// "twenty five" becomes "25". Only where a time or length follows from it, so "call one of the boys" is left alone.
    static func digits(_ s: String) -> String {
        let unit = "(?=[ -]*(?:seconds?|minutes?|mins?|hours?|days?|weeks?|o'?clock|a\\.?m|p\\.?m|thirty|fifteen|forty|(?:in the )?(?:morning|afternoon|evening)|at night|tomorrow|today|tonight|every|on|past|to\\b)|[ ,.]*$)"
        let ones = small.dropFirst().joined(separator: "|"), ten = tens.keys.joined(separator: "|")
        var out = sub(s, "(?i)\\b(an? )?half (an )?hour\\b", "30 minutes")
        out = sub(out, "(?i)\\b(an|one) hour and a half\\b", "90 minutes")
        out = sub(out, "(?i)\\ba quarter of an hour\\b", "15 minutes")
        out = sub(out, "(?i)\\b(an|a) (hour|minute|day|week)\\b", "1 $2")
        out = sub(out, "(?i)\\ba couple of (hours|minutes|days)\\b", "2 $1")
        func value(_ w: String) -> Int? { small.firstIndex(of: w) ?? tens[w] }
        // After "at", "in", "for" and "past", a number is a time or a length.
        for lead in ["(?<=\\bat |\\bin |\\bfor |\\bpast |\\bto |\\bby |\\baround )", ""] {
            let tail = lead.isEmpty ? unit : "\\b"
            guard let r = try? NSRegularExpression(pattern: "(?i)\(lead)\\b(?:(\(ten))[ -](\(small[1...9].joined(separator: "|")))|(\(ten)|\(ones)))\\b\(tail)") else { continue }
            var from = out.startIndex
            while from < out.endIndex, let m = r.firstMatch(in: out, range: NSRange(from..., in: out)), let whole = Range(m.range, in: out) {
                let words = out[whole].lowercased().split(whereSeparator: { " -".contains($0) }).map(String.init)
                let n = String(words.compactMap(value).reduce(0, +)), at = out.distance(from: out.startIndex, to: whole.lowerBound)
                out.replaceSubrange(whole, with: n)
                from = out.index(out.startIndex, offsetBy: at + n.count)
            }
        }
        out = sub(out, "(?i)\\b(\\d+) and a half (minutes|hours|days)\\b", "$1.5 $2")
        // "7 thirty" is 7:30.
        for (word, n) in [("thirty", "30"), ("fifteen", "15"), ("forty[ -]five", "45"), ("30", "30"), ("15", "15"), ("45", "45")] { out = sub(out, "(?i)\\b(\\d{1,2}) \(word)\\b(?! ?(?:min|sec|hour|day|second))", "$1:\(n)") }
        return out
    }

    /// The length of time in the text and what's left without it: "10 minutes for the pasta".
    static func duration(in s: String) -> (seconds: Double, rest: String)? {
        let one = #"(\d+(?:\.\d+)?)[ -]*(seconds?|secs?|minutes?|mins?|hours?|hrs?|days?|weeks?)\b"#
        guard let whole = match(s, "(?i)(?:\\b(?:in|for|of)\\s+)?\\b\(one)(?:(?:,? and |,? )\(one))?(?: and a half)?(?: from now)?") else { return nil }
        func size(_ n: String, _ unit: String) -> Double {
            guard let x = Double(n) else { return 0 }
            return x * (unit.lowercased().hasPrefix("s") ? 1 : unit.lowercased().hasPrefix("m") ? 60 : unit.lowercased().hasPrefix("h") ? 3_600 : unit.lowercased().hasPrefix("d") ? 86_400 : 604_800)
        }
        var total = size(whole[1], whole[2]) + size(whole[3], whole[4])
        if whole[0].lowercased().contains("and a half") { total += size("0.5", whole[4].isEmpty ? whole[2] : whole[4]) }
        guard total > 0, total <= 366 * 86_400 else { return nil }
        return (total, s.replacingOccurrences(of: whole[0], with: " "))
    }

    /// The moment in the text and what's left without it. Nil when no time or day is given.
    /// `waking` reads a bare "7" as the morning, for alarms.
    static func moment(in s: String, now: Date, calendar: Calendar, waking: Bool = false) -> (date: Date, repeats: Reminder.Repeats?, rest: String)? {
        var rest = s, repeats: Reminder.Repeats?, day: Date?, part: String?
        func take(_ p: String) -> [String]? {
            guard let m = match(rest, "(?i)" + p), let r = rest.range(of: m[0]) else { return nil }
            rest.replaceSubrange(r, with: " ")
            return m
        }
        let today = calendar.startOfDay(for: now), names = days.joined(separator: "|"), monthNames = months.joined(separator: "|")
        func ahead(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: today) ?? today }
        func following(_ name: String) -> Date { let want = days.firstIndex(of: name.lowercased()) ?? 0; return ahead((want - calendar.component(.weekday, from: now) + 1 + 7) % 7) }

        if !(match(s, #"(?i)\bevery\b"#) != nil), let d = duration(in: s), match(s, #"(?i)\b(in\s+\d|\d+[ -]*\w+ from now)"#) != nil {
            return (now.addingTimeInterval(d.seconds), nil, d.rest)
        }
        if let m = take("\\b(?:every|each) (\(names))\\b") { repeats = .weekly; day = following(m[1]) }
        else if let m = take(#"\b(?:every|each) (day|morning|afternoon|evening|night)\b|\bdaily\b"#) { repeats = .daily; part = m[1] == "day" ? nil : m[1].lowercased() }
        else if take(#"\bthe day after tomorrow\b"#) != nil { day = ahead(2) }
        else if let m = take(#"\btomorrow(?: (morning|afternoon|evening|night))?\b"#) { day = ahead(1); part = m[1].lowercased() }
        else if take(#"\btonight\b"#) != nil { day = today; part = "night" }
        else if let m = take(#"\bthis (morning|afternoon|evening)\b"#) { day = today; part = m[1].lowercased() }
        else if take(#"\btoday\b"#) != nil { day = today }
        else if let m = take("\\b(?:on |this |next )?(\(names))(?: (morning|afternoon|evening|night))?\\b") {
            day = following(m[1]); part = m[2].lowercased()
            if day == today, m[0].lowercased().contains("next") { day = ahead(7) }
        } else if let m = take("\\b(?:on )?(?:the )?(\\d{1,2})(?:st|nd|rd|th)?(?: of)? (\(monthNames))\\b") ?? take("\\b(?:on )?(\(monthNames)) (?:the )?(\\d{1,2})(?:st|nd|rd|th)?\\b") {
            let monthFirst = Int(m[1]) == nil, number = Int(monthFirst ? m[2] : m[1]) ?? 0
            let month = (months.firstIndex(of: (monthFirst ? m[1] : m[2]).lowercased()) ?? 0) + 1
            var parts = calendar.dateComponents([.year], from: now); parts.month = month; parts.day = number
            guard var d = calendar.date(from: parts), calendar.component(.day, from: d) == number else { return nil }
            if d < today { parts.year = (parts.year ?? 0) + 1; d = calendar.date(from: parts) ?? d }
            day = d
        }
        if part?.isEmpty == true { part = nil }

        // The time itself.
        var hour: Int?, minute = 0, fixed = false
        if take(#"\b(?:at )?(?:midday|noon)\b"#) != nil { hour = 12; fixed = true }
        else if take(#"\b(?:at )?midnight\b"#) != nil { hour = 0; fixed = true; if repeats == nil { day = calendar.date(byAdding: .day, value: 1, to: day ?? today) } }
        else if let m = take(#"\b(?:at |by |around )?(half|quarter|a quarter|\d{1,2})(?: minutes)? (past|to) (\d{1,2})\b(?: ?(a|p)\.?m\b\.?)?"#) {
            let word = m[1].lowercased(), n = word.contains("quarter") ? 15 : word == "half" ? 30 : Int(m[1]) ?? 0, h = Int(m[3]) ?? 0
            hour = m[2].lowercased() == "past" ? h : h - 1; minute = m[2].lowercased() == "past" ? n : 60 - n
            if hour == 0 { hour = 12 }
            if !m[4].isEmpty { fixed = true; hour = half(hour ?? 0, m[4]) }
        } else if let m = take(#"\b(?:at |by |around |for )?(\d{1,2})(?:[:.](\d\d))? ?(a|p)\.?m\b\.?"#) {
            hour = half(Int(m[1]) ?? 0, m[3]); minute = Int(m[2]) ?? 0; fixed = true
        } else if let m = take(#"\b(?:at |by |around |for )?(\d{1,2})[:.](\d\d)\b"#) {
            hour = Int(m[1]); minute = Int(m[2]) ?? 0; fixed = (hour ?? 0) > 12 || m[1].hasPrefix("0")
        } else if let m = take(#"\b(?:at |by |around |for )?(\d{1,2}) ?o'?clock\b"#) ?? take(#"\b(?:at|by|around|for) (\d{1,2})\b(?! *(?:%|percent|people|of\b))"#) ?? take(#"^\s*(\d{1,2})\s*$"#) {
            hour = Int(m[1]); fixed = (hour ?? 0) > 12
        }
        if let m = take(#"\b(?:in the (morning|afternoon|evening)|at (night))\b"#) { part = (m[1].isEmpty ? m[2] : m[1]).lowercased() }

        guard hour != nil || day != nil || repeats != nil || part != nil else { return nil }
        if let h = hour { guard (0...23).contains(h), (0...59).contains(minute) else { return nil } }
        var h = hour ?? (part == nil ? 9 : part == "morning" ? 9 : part == "afternoon" ? 14 : part == "evening" ? 18 : 20)
        if !fixed, hour != nil, let part {
            if part == "morning" { if h == 12 { h = 0 } } else if h < 12, !(part == "night" && h < 5) { h += 12 } else if part == "night", h == 12 { h = 0; day = calendar.date(byAdding: .day, value: 1, to: day ?? today) }
            fixed = true
        }
        func at(_ d: Date, _ h: Int) -> Date { calendar.date(bySettingHour: h, minute: minute, second: 0, of: d) ?? d }

        if fixed || hour == nil {
            var d = at(day ?? today, h)
            if d <= now {
                if repeats == .weekly { d = calendar.date(byAdding: .day, value: 7, to: d) ?? d }
                else if day == nil || repeats == .daily { d = calendar.date(byAdding: .day, value: 1, to: d) ?? d }
                else if hour == nil, part == nil, calendar.isDate(d, inSameDayAs: now) { return nil }  // "today", with no time
                else if day != today { d = calendar.date(byAdding: .day, value: 7, to: d) ?? d } else { return nil }
            }
            return (d, repeats, rest)
        }
        if waking, (4...11).contains(h) {
            var d = at(day ?? today, h)
            if d <= now { d = calendar.date(byAdding: .day, value: repeats == .weekly ? 7 : 1, to: d) ?? d }
            return (d, repeats, rest)
        }
        // "At 5" with nothing else: whichever 5 comes next. On another day, or every day, a sensible waking hour.
        if day == nil || day == today, repeats == nil {
            let options = [at(today, h), at(today, (h + 12) % 24), at(ahead(1), h), at(ahead(1), (h + 12) % 24)].filter { $0 > now && (day == nil || calendar.isDate($0, inSameDayAs: now)) }.sorted()
            return options.first.map { ($0, nil, rest) }
        }
        if h < 7 { h += 12 }
        var d = at(day ?? today, h)
        if d <= now { d = calendar.date(byAdding: .day, value: repeats == .daily ? 1 : 7, to: d) ?? d }
        return (d, repeats, rest)
    }

    private static func half(_ h: Int, _ letter: String) -> Int { letter.lowercased() == "p" ? (h < 12 ? h + 12 : h) : (h == 12 ? 0 : h) }

    /// "today at 5 p.m.", "tomorrow at 9:30 a.m.", "on Friday at noon"
    public static func say(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB_POSIX"); f.timeZone = calendar.timeZone; f.calendar = calendar
        f.amSymbol = "a.m."; f.pmSymbol = "p.m."
        f.dateFormat = calendar.component(.minute, from: date) == 0 ? "h a" : "h:mm a"
        let time = f.string(from: date)
        let gap = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if gap == 0 { return "today at \(time)" }
        if gap == 1 { return "tomorrow at \(time)" }
        f.dateFormat = (2...6).contains(gap) ? "EEEE" : "EEEE d MMMM"
        return "on \(f.string(from: date)) at \(time)"
    }

    /// "10 minutes", "an hour and 5 minutes", "45 seconds"
    public static func say(seconds: Double) -> String {
        let s = max(1, Int(seconds.rounded())), h = s / 3_600, m = s % 3_600 / 60, rest = s % 60
        func n(_ x: Int, _ unit: String) -> String { "\(x) \(unit)\(x == 1 ? "" : "s")" }
        var parts: [String] = []
        if h > 0 { parts.append(n(h, "hour")) }
        if m > 0 { parts.append(n(m, "minute")) }
        if h == 0, rest > 0, m < 5 { parts.append(n(rest, "second")) }
        return parts.joined(separator: " and ")
    }
}

/// The owner's reminders, in a small file that never leaves the phone.
public final class ReminderList {
    public private(set) var all: [Reminder] = []
    private let file: URL
    public init(file: URL) {
        self.file = file
        all = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Reminder].self, from: $0) } ?? []
    }
    private func save(_ new: [Reminder]) throws { try JSONEncoder().encode(new).write(to: file, options: .atomic); all = new }
    public func add(_ r: Reminder) throws { try save(all + [r]) }
    public func remove(_ ids: Set<UUID>) throws { try save(all.filter { !ids.contains($0.id) }) }

    /// Those still to come, soonest first.
    public func coming(_ kind: Reminder.Kind? = nil, now: Date = .now, calendar: Calendar = .current) -> [Reminder] {
        all.compactMap { r in r.next(after: now, calendar: calendar).map { (r, $0) } }.filter { kind == nil || $0.0.kind == kind }.sorted { $0.1 < $1.1 }.map(\.0)
    }
    /// Clears one-offs that went off more than a day ago.
    public func tidy(now: Date = .now) { try? save(all.filter { $0.repeats != nil || $0.date > now.addingTimeInterval(-86_400) }) }

    /// Which ones "cancel the reminder about X" means.
    public func matching(_ kind: Reminder.Kind?, about: String?, now: Date = .now, calendar: Calendar = .current) -> [Reminder] {
        let coming = coming(kind, now: now, calendar: calendar)
        guard let about else { return coming }
        let wanted = Set(Memory.words(about))
        let named = coming.filter { !wanted.isEmpty && wanted.isSubset(of: Set(Memory.words($0.text))) }
        if !named.isEmpty { return named }
        guard let when = Clock.moment(in: "at " + Clock.digits(about), now: now, calendar: calendar) else { return [] }
        return coming.filter { r in r.next(after: now, calendar: calendar).map { calendar.component(.hour, from: $0) % 12 == calendar.component(.hour, from: when.date) % 12 && calendar.component(.minute, from: $0) == calendar.component(.minute, from: when.date) } ?? false }
    }

    /// "Two reminders: call Sara, tomorrow at 9 a.m.; and ..."
    public func summary(_ kind: Reminder.Kind?, now: Date = .now, calendar: Calendar = .current) -> String {
        let list = coming(kind, now: now, calendar: calendar), word = kind?.rawValue ?? "reminder"
        guard !list.isEmpty else { return "You have no \(word)s set." }
        let lines = list.prefix(5).map { r -> String in
            let next = r.next(after: now, calendar: calendar) ?? r.date
            if r.kind == .timer { return "\(r.text.isEmpty ? "" : r.text + ", ")\(Clock.say(seconds: next.timeIntervalSince(now))) left" }
            let again = r.repeats == .daily ? ", every day" : r.repeats == .weekly ? ", every week" : ""
            return (r.text.isEmpty ? "" : r.text + ", ") + Clock.say(next, now: now, calendar: calendar) + again
        }
        let more = list.count > 5 ? "; and \(list.count - 5) more" : ""
        return "\(list.count == 1 ? "One \(word)" : "\(list.count) \(word)s"): \(lines.joined(separator: "; "))\(more)."
    }
}
