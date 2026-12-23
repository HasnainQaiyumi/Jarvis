import Foundation

/// What to do with a request. Anything that can be answered exactly by code never reaches the AI.
public enum Route: Equatable, Sendable {
    case greet
    case dismiss
    case remember(String)
    case forget(String)
    case people
    case answer(String)
    case online(String)
    case think(String)
}

public enum Router {
    public static func route(_ request: String, now: Date = .now, timeZone: TimeZone = .current) -> Route {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = text.lowercased().trimmingCharacters(in: .punctuationCharacters)
        if t.isEmpty { return .greet }
        if match(t, #"^(stop|cancel|never ?mind|be quiet|quiet|that's all|that is all|that will be all|thank you|thanks)( that's all| for now)?$"#) != nil { return .dismiss }

        if let m = match(text, #"^(?:please )?(?:remember|note|don't forget|make a note)(?: down)?(?: that)?[,:]? (.+)$"#, options: .caseInsensitive),
            match(t, #"^remember (when|what|who|where|how)\b"#) == nil
        { return .remember(m[1]) }
        if let m = match(text, #"^(?:please )?forget (?:about |that |what i said about )?(.+)$"#, options: .caseInsensitive) { return .forget(m[1]) }
        if match(t, #"^who (do|have) i (know|talk(ed)? (to|about)|mention(ed)?)"#) != nil { return .people }

        if match(t, #"^(what time is it|what's the time|what is the time|tell me the time)( now)?$"#) != nil {
            return .answer("It's \(format(now, "h:mm a", timeZone))")
        }
        if match(t, #"^(what day is it|what's the date|what is the date|what's today's date|what day is today)( today)?$"#) != nil {
            return .answer("It's \(format(now, "EEEE, d MMMM", timeZone)).")
        }
        if let m = match(text, #"^(?:please )?(?:ask claude|ask the internet|go online and|search the web for|search online for|look up|google)[,:]? (.+)$"#, options: .caseInsensitive) {
            return .online(m[1])
        }
        if let sum = MoneyQuestion.answer(text) { return .answer(sum) }
        if needsInternet(t) { return .online(text) }
        return .think(text)
    }

    /// Things a phone cannot know by itself. Questions about the owner's own life always stay on the phone.
    static func needsInternet(_ t: String) -> Bool {
        if match(t, #"\b(i|me|my|mine|we|our|us)\b"#) != nil { return false }
        return match(t, #"\b(weather|forecast|temperature|news|headlines|latest|right now|today's|current(ly)?|live|score|stock|share price|price of|exchange rate|bitcoin|gold price|traffic|flight|opening hours|who won|release date)\b"#) != nil
    }

    private static func format(_ d: Date, _ pattern: String, _ zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB_POSIX"); f.timeZone = zone; f.dateFormat = pattern
        f.amSymbol = "a.m."; f.pmSymbol = "p.m."
        return f.string(from: d)
    }
}

/// Reads the answer to a yes-or-no question the assistant just asked. Unclear means nil, and nil means no action.
public func yesOrNo(_ s: String) -> Bool? {
    let t = s.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    if match(t, #"^(no|nope|don't|do not|cancel|stop|never ?mind|leave it|not now)\b"#) != nil { return false }
    if match(t, #"^(yes|yeah|yep|sure|please do|do it|go ahead|go on|of course|okay|ok)\b"#) != nil { return true }
    return nil
}

/// The text handed to the on-phone model: relevant memories, recent talk, then the request.
public enum Prompt {
    public static func build(request: String, memories: [Note], recent: [Note], now: Date = .now, limit: Int = 4_000) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_GB_POSIX"); day.dateFormat = "EEE d MMM yyyy"
        var lines = ["TODAY: \(day.string(from: now))"], used = request.count + 60
        func take(_ line: String) -> Bool {
            guard used + line.count < limit else { return false }
            used += line.count + 1; lines.append(line); return true
        }
        if !memories.isEmpty {
            lines.append("MEMORY:")
            for n in memories where !take("- (\(day.string(from: n.date))) \(clip(n.text))") { break }
        }
        let talk = recent.suffix(4)
        if !talk.isEmpty {
            lines.append("EARLIER:")
            for n in talk where !take("Owner: \(clip(n.text))\nYou: \(clip(n.reply ?? ""))") { break }
        }
        return (lines + ["REQUEST: \(request)"]).joined(separator: "\n")
    }
    private static func clip(_ s: String) -> String { s.count > 300 ? s.prefix(300) + "…" : s }
}
