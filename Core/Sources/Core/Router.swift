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
    /// Over to the ChatGPT app's own voice.
    case handOver
    case answer(String)
    case online(String)
    case think(String)
}

public enum Router {
    public static func route(_ request: String, now: Date = .now, timeZone: TimeZone = .current) -> Route {
        let text = plain(request)
        let t = text.lowercased().trimmingCharacters(in: .punctuationCharacters)
        if match(request.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)), #"^(no|okay|ok|great|lovely|perfect),? (thanks|thank you)$"#) != nil { return .dismiss }
        if match(t, #"^(let me |i want to |i'd like to )?(talk|speak|switch|change|hand (me|this) over|put me through|connect me|open|start|launch|call)( to| with)?( the)? chat ?gpt('s)?( voice| live| app)*( for me| now)?$"#) != nil { return .handOver }
        if match(t, #"^(no|okay|ok|it's okay),? (never ?mind|leave it|forget it|that's all|that's it)$"#) != nil { return .dismiss }
        if t.isEmpty { return .greet }
        if match(t, #"^(stop|cancel|never ?mind|be quiet|quiet|that's all|that is all|that will be all|that's it|thank you|thanks|no thanks|no thank you|(okay|ok|great|lovely|perfect),? (thank you|thanks)|good ?night|cancel that|leave it|nothing|nothing else|forget (it|that|about it)|goodbye|bye|stop talking|shut up|enough|that's enough|it's okay|don't worry( about it)?|(thanks|thank you) (a lot|so much|very much|alden))( that's all| for now)?$"#) != nil { return .dismiss }

        if match(t, #"^(please )?(can you )?((take|start|start taking|make|begin|open|record|new)( down)?( a| some| my)?( new| quick| long)? (note|notes|voice note|dictation)|note mode|note down|listen to this|take this down|note this down|write this down)( for me|,? please| now)?$"#) != nil { return .startNote }
        if isEndOfNote(t) { return .endNote }
        if match(t, #"^(please )?(read|play|repeat|tell me|give me|what was|what was in|what's in|what's|what is)( out| me)?( back)? (my |the |that )?(last |latest |previous )?(notes?|dictation)( back)?( to me)?$"#) != nil || match(t, #"^read (that|it|this) back( to me)?$"#) != nil { return .readNote }

        if let r = ReminderRequest.read(text, now: now, calendar: calendar(timeZone)) { return .reminder(r) }
        // "Call Sara at 5" and "remember to call Sara at 5" are for later, so they become reminders.
        if let m = match(text, #"^(?:remember|don't forget|don't let me forget|do not forget) (?:to remind me|to) (.+)$|^((?:call|phone|ring) .+)$"#, options: .caseInsensitive),
            case .set(let kind, let about, let date, let repeats)? = ReminderRequest.read("remind me \(m[2].isEmpty && !m[1].hasPrefix("at ") ? "to \(m[1])" : m[2].isEmpty ? m[1] : "to \(m[2])")", now: now, calendar: calendar(timeZone))
        { return .reminder(.set(kind, text: about, date: date, repeats: repeats)) }
        if let c = ContactRequest.read(text) { return .contact(c) }

        if let m = match(text, #"^(?:please )?(?:remember|note|don't forget|make a note|take a note)(?: down)?(?: that| this)?[,:]? (.+)$"#, options: .caseInsensitive),
            match(t, #"^(remember (when|what|who|where|how|me to|that time)|don't forget to|note (how|over))\b"#) == nil
        { return .remember(m[1]) }
        if let m = match(text, #"^(?:delete|erase) (?:what i (?:said|told you) about|everything about) (.+)$"#, options: .caseInsensitive) { return .forget(m[1]) }
        if let m = match(text, #"^(?:please )?forget (?:about |that |what i said about )?(.+)$"#, options: .caseInsensitive) { return .forget(m[1]) }
        if match(t, #"^who (do|have) i (know|talk(ed)? (to|about)|mention(ed)?)"#) != nil { return .people }

        if match(t, #"^(what time is it|what's the time|what is the time|tell me the time)( right)?( now)?( please)?$"#) != nil {
            return .answer("It's \(format(now, "h:mm a", timeZone))")
        }
        if match(t, #"^(what day is it|what's the date|what is the date|what's today's date|what day is today|which day is (it|today)|tell me the (date|day)|the date)( today)?$"#) != nil {
            return .answer("It's \(format(now, "EEEE, d MMMM", timeZone)).")
        }
        if let m = match(text, #"^(?:please )?(?:ask claude|ask the internet|go online and|search (?:the )?(?:web|internet|online)(?: for)?|look up(?! (?:at|to|and|from|when)\b)|google(?! (?:is|was|has|and)\b))[,:]? (.+)$"#, options: .caseInsensitive) {
            return .online(m[1])
        }
        if let sum = MoneyQuestion.answer(text) { return .answer(sum) }
        // Only the question itself goes: anything said after it stays here.
        let sentences = Listener.sentences(text)
        if let first = sentences.first, needsInternet((sentences.count == 1 ? t : first.lowercased())) { return .online(first) }
        return .think(text)
    }

    /// Whether a request could reveal, erase, send or spend anything, so needs certainty about who is asking.
    public static func isPrivate(_ request: String) -> Bool {
        switch route(request) {
        case .greet, .dismiss, .startNote, .endNote, .answer, .reminder(.set), .reminder(.needsTime), .reminder(.unclear), .reminder(.stop): false
        default: true
        }
    }
    /// "It's me", said when asked to say a little more.
    public static func saysItsMe(_ s: String) -> Bool {
        match(s.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)), #"^(yes,? |alden,? |no,? )*(it's|it is|its|this is) (only |really )?me\b.{0,20}$"#) != nil
    }

    /// The request without "um", "could you" and the like, which change nothing.
    static func plain(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while true {
            var next = sub(out, #"(?i)^(?:um+|uh+|er+|erm|hmm+|oh|well|so|actually|okay so|right so|please|kindly|just)[,.]? +(?=\S)"#, "")
            next = sub(next, #"(?i)^(?:(?:can|could|would|will) you (?:please |kindly |just )?|i (?:want|need|would like|'d like) (?:you )?to |i'd like (?:you )?to )(?=(?:set|start|cancel|call|text|message|ring|phone|remind|wake|take|make|remember|note|tell me the|read|stop|send|add|delete|turn off|forget|search|look up|google|ask|play|cancel|switch off|switch to|create|put|talk to|speak to|open)\b)"#, "")
            next = sub(next, #"(?i)(?:,? (?:please|kindly|thanks|thank you))+([.?!]*)$"#, "$1")
            if next == out || next.isEmpty { return out }
            out = next
        }
    }

    /// The part of a longer request that is the question, so nothing said around it goes online.
    public static func question(in s: String) -> String {
        let all = Listener.sentences(s)
        return all.last { $0.hasSuffix("?") } ?? all.first ?? s
    }

    /// Whether what was heard is roughly the line shown: at least half its words. Numbers may be written as digits.
    public static func matches(_ heard: String, line: String) -> Bool {
        func words(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let wanted = words(line), got = Set(words(heard))
        return !wanted.isEmpty && Double(wanted.filter(got.contains).count) >= 0.5 * Double(wanted.count)
    }

    /// Whether a question names someone the owner knows, or anyone's belongings: "Bilal's address".
    public static func mentionsSomeone(_ q: String, known names: [String]) -> Bool {
        let words = Set(q.lowercased().split { !$0.isLetter && $0 != "-" }.map(String.init))
        if names.contains(where: { $0.lowercased().split(separator: " ").contains { words.contains(String($0)) } }) { return true }
        return match(q, #"\b(?!(?:It|What|That|Who|Where|When|How|There|Here|Let|Today|He|She)['’]s)\p{Lu}\p{L}+(?:['’]s|s['’])(?= )"#) != nil
    }

    /// The owner asked for the internet in so many words, so there is no need to check.
    public static func namesTheInternet(_ s: String) -> Bool {
        match(s, #"^(?:please )?(?:ask claude|ask the internet|go online|search (?:the )?(?:web|internet|online)|look up|google)\b"#, options: .caseInsensitive) != nil
    }

    /// Only a whole sentence ends a note, so "I need to end my notes with a joke" stays in the note.
    public static func isEndOfNote(_ s: String) -> Bool {
        let t = s.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return match(t, #"^((ok|okay|right|and|alright),? )?(end|stop|finish|close|save|end of|that's the end of)( the| my| this| that)? ?(note|notes|dictation|note taking)( now|,? please)?$|^note over$"#) != nil
    }

    /// Said with the name while a note is open, so rougher hearing is safe: "Alden, and note".
    public static func endsNoteWhenNamed(_ s: String) -> Bool {
        let t = s.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return isEndOfNote(t) || match(t, #"^(|stop|done|end|finish|save it|that's it|that's all|(end|ends|and|in|an) ?(the )?(note|notes|no|nod|now|load))$"#) != nil
    }

    /// Things a phone cannot know by itself. Questions about the owner's own life always stay on the phone.
    static func needsInternet(_ t: String) -> Bool {
        let t = sub(t, "^(?:tell|give|show) me ", "tell ")
        // A question, or a bare topic. "The news was depressing" is only talk.
        let asks = match(t, #"^(what|what's|who|who's|how|how's|when|where|which|why|is|are|will|does|do|did|has|have|can|could|any|tell|check|find)\b"#) != nil
        guard asks || t.hasSuffix("?") || t.split(separator: " ").count <= 5 && match(t, #"\b(was|were|is|are|has|had|have|been|he|she|they|it)\b"#) == nil else { return false }
        if match(t, #"^will it (rain|snow|be (hot|cold|warm|sunny|windy|wet|dry))\b"#) != nil { return true }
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
/// "Forget it" agrees to forgetting something, but turns down anything else. Asked whether to cancel something, "cancel them" agrees.
public func yesOrNo(_ s: String, forgetting: Bool = false, cancelling: Bool = false) -> Bool? {
    let t = sub(Router.plain(s).lowercased(), #"^(?:(?:um+|uh+|er+|oh|well|actually)[,.]? )+"#, "").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    if cancelling, match(t, #"^(?:(?:yes|yeah|okay|ok|sure),? )?(?:please )?cancel (?:it|them|that|those|both|all|them all|all of them)$"#) != nil { return true }
    if match(t, #"^(no|nope|nah|don't|do not|cancel|stop|never ?mind|leave it|not now)\b"#) != nil { return false }
    let forget = "forget it|forget them|forget them all|forget that"
    if !forgetting, match(t, "^(\(forget))$") != nil { return false }
    // The whole reply must agree: "okay, what's the weather" is not a yes.
    let yes = "yes|yeah|yep|yup|haan|ji|absolutely|confirm|confirmed|that's right|correct|thank you|thanks|alden|sure|please|please do|do it|do that|go ahead|go on|go for it|of course|okay|ok|that's fine|that's all right" + (forgetting ? "|" + forget : "")
    if match(t, "^(\(yes))([,.! ]+(\(yes)))*$") != nil { return match(t, "^(thank you|thanks|alden)([,.! ]+(thank you|thanks|alden))*$") == nil ? true : nil }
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
