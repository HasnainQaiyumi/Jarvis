import Foundation

/// What to do with a request. Anything that can be answered exactly by code never reaches the AI.
public enum Route: Equatable, Sendable {
    case greet
    case dismiss
    case remember(String)
    case forget(String)
    case startNote
    case endNote
    case readNote
    case people
    case reminder(ReminderRequest)
    case contact(ContactRequest)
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

        if match(t, #"^(please )?(can you )?((take|start|make|begin|open|record|new)( down)?( a| some| my)?( new| quick| long)? (note|notes|voice note|dictation)|note mode|listen to this|take this down)( for me|,? please| now)?$"#) != nil { return .startNote }
        if isEndOfNote(t) { return .endNote }
        if match(t, #"^(please )?(read|play|repeat|tell me|give me|what was|what's|what is)( me)?( back)? (my |the |that )?(last |latest |previous )?(note|dictation)( back)?( to me)?$"#) != nil || match(t, #"^read (that|it|this) back( to me)?$"#) != nil { return .readNote }

        if let r = ReminderRequest.read(text, now: now, calendar: calendar(timeZone)) { return .reminder(r) }
        if let c = ContactRequest.read(text) { return .contact(c) }

        if let m = match(text, #"^(?:please )?(?:remember|note|don't forget|make a note|take a note)(?: down)?(?: that)?[,:]? (.+)$"#, options: .caseInsensitive),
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

    /// Whether a request could reveal, erase, send or spend anything, so needs certainty about who is asking.
    public static func isPrivate(_ request: String) -> Bool {
        switch route(request) {
        case .greet, .dismiss, .remember, .startNote, .endNote, .answer, .reminder(.set), .reminder(.needsTime): false
        default: true
        }
    }
    /// "It's me", said when asked to say a little more.
    public static func saysItsMe(_ s: String) -> Bool {
        match(s.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)), #"^(yes,? |alden,? |no,? )*(it's|it is|its|this is) (only |really )?me\b.{0,20}$"#) != nil
    }

    /// The owner asked for the internet in so many words, so there is no need to check.
    public static func namesTheInternet(_ s: String) -> Bool {
        match(s, #"^(?:please )?(?:ask claude|ask the internet|go online|search the web|search online|look up|google)\b"#, options: .caseInsensitive) != nil
    }

    /// Only a whole sentence ends a note, so "I need to end my notes with a joke" stays in the note.
    public static func isEndOfNote(_ s: String) -> Bool {
        let t = s.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return match(t, #"^((ok|okay|right|and|alright),? )?(end|stop|finish|close|save|end of|that's the end of)( the| my| this| that)? ?(note|notes|dictation|note taking)( now|,? please)?$"#) != nil
    }

    /// Said with the name while a note is open, so rougher hearing is safe: "Alden, and note".
    public static func endsNoteWhenNamed(_ s: String) -> Bool {
        let t = s.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return isEndOfNote(t) || match(t, #"^(|stop|done|end|finish|save it|that's it|that's all|(end|ends|and|in|an) ?(the )?(note|notes|no|nod|now|load))$"#) != nil
    }

    /// Things a phone cannot know by itself. Questions about the owner's own life always stay on the phone.
    static func needsInternet(_ t: String) -> Bool {
        if match(t, #"\b(i|me|my|mine|we|our|us)\b"#) != nil { return false }
        // "What did the plumber say about the price of tiles?" is about something remembered.
        if match(t, #"\b(did|said|told|mentioned|remember)\b"#) != nil { return false }
        return match(t, #"\b(weather|forecast|temperature|news|headlines|latest|right now|today's|current(ly)?|live score|the score|stock|share price|price of|exchange rate|bitcoin|gold price|traffic|flight status|opening hours|who won|release date)\b"#) != nil
    }

    private static func calendar(_ zone: TimeZone) -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = zone; return c }

    private static func format(_ d: Date, _ pattern: String, _ zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB_POSIX"); f.timeZone = zone; f.dateFormat = pattern
        f.amSymbol = "a.m."; f.pmSymbol = "p.m."
        return f.string(from: d)
    }
}

/// Reads the answer to a yes-or-no question the assistant just asked. Unclear means nil, and nil means no action.
/// "Forget it" agrees to forgetting something, but turns down anything else.
public func yesOrNo(_ s: String, forgetting: Bool = false) -> Bool? {
    let t = s.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    if match(t, #"^(no|nope|don't|do not|cancel|stop|never ?mind|leave it|not now)\b"#) != nil { return false }
    let forget = "forget it|forget them|forget them all|forget that"
    if !forgetting, match(t, "^(\(forget))$") != nil { return false }
    // The whole reply must agree: "okay, what's the weather" is not a yes.
    let yes = "yes|yeah|yep|sure|please|please do|do it|do that|go ahead|go on|go for it|of course|okay|ok|that's fine|that's all right" + (forgetting ? "|" + forget : "")
    if match(t, "^(\(yes))([,.! ]+(\(yes)))*$") != nil { return true }
    return nil
}

/// The text handed to the on-phone model: relevant memories, recent talk, then the request.
public enum Prompt {
    public static func build(request: String, memories: [Recollection], recent: [Note], now: Date = .now, limit: Int = 7_000) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_GB_POSIX"); day.dateFormat = "EEE d MMM yyyy"
        var lines = ["TODAY: \(day.string(from: now))"], used = request.count + 60
        func take(_ line: String) -> Bool {
            guard used + line.count < limit else { return false }
            used += line.count + 1; lines.append(line); return true
        }
        if !memories.isEmpty {
            lines.append("MEMORY (the owner's exact words):")
            // One that is too long is skipped whole: half a detail is worse than none.
            for m in memories { _ = take("- (\(day.string(from: m.date))) \(m.text)") }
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
