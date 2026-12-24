import Foundation

/// A call or message the owner asked for. The phone still asks before calling, and Messages waits for Send.
public enum ContactRequest: Equatable, Sendable {
    case call(String)
    case message(String, text: String)

    /// Reads "call Sara", "ring my sister", "text Sara I'm running late", "message Sara saying hello".
    public static func read(_ request: String) -> ContactRequest? {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".?!,"))
        func m(_ p: String) -> [String]? { match(text, "^(?:please )?(?:can you |could you |would you )?(?:please )?" + p, options: .caseInsensitive) }
        // "Send Ahmed a message saying I'm here"
        if let x = m("send (.+?) an? (?:text|message)(?:,? (?:saying|to say|that says))?(?: that)? (.+)$"), x[1].split(separator: " ").count <= 3, match(x[1], "^(me|it|them|us)$", options: .caseInsensitive) == nil {
            return .message(tidy(x[1]), text: sentence(x[2]))
        }
        if let x = m("(?:call|phone|ring|dial) ([\\d +()-]{3,})$"), let n = number(x[1]) { return .call(n) }
        if let x = m("(?:call|phone|ring|dial|telephone|give) (.+?)(?: a (?:call|ring))?(?: back)?(?: on (?:his|her|their|the) (?:mobile|phone|cell|landline))?(?:,? please| now| for me)*$") {
            // "Call it a day", "call me Boss", "ring the changes", "give me an idea"
            guard match(x[1], #"^(me|it|him|her|them|us|this|that|a|an|the|off|back|in)\b"#, options: .caseInsensitive) == nil || match(x[1], #"^the (doctor|dentist|office|bank|vet|school|plumber|garage)"#, options: .caseInsensitive) != nil,
                match(text, #"\bgive\b"#, options: .caseInsensitive) == nil || match(text, #" a (call|ring)\b"#, options: .caseInsensitive) != nil,
                x[1].split(separator: " ").count <= 4,
                // "Phone battery is low", "ring size is 7", "dial down the volume"
                match(x[1], #"\b(is|are|was|were|has|have|down|up|size|number|battery|if|when|and|or|because|at|on|in)\b"#, options: .caseInsensitive) == nil
            else { return nil }
            return .call(tidy(x[1]))
        }
        if let x = m("(?:send (?:a )?(?:text|message)(?: message)? to|text|message) (my .+?|the .+?|\(family)|(?-i:\\p{Lu}).*?)(?:,? (?:saying|to say|that says|and say|and tell (?:him|her|them))(?: that)?|[,:]) (.+)$") {
            return .message(tidy(x[1]), text: sentence(x[2]))
        }
        // No joining word: one name, or "my sister", then the message.
        if let x = m(#"(?:text|message) (my [\w'-]+|\#(family)|\p{L}+(?= i(?:'m|'ll|'ve| am| will)\b)|(?-i:\p{Lu})[\p{L}'-]+(?: (?-i:\p{Lu})[\p{L}'-]+)?(?= ))(?: that)? (.+)$"#), x[1].lowercased() != "me" {
            // "Sara I'm late": the capital I belongs to the message.
            let words = x[1].split(separator: " ").map(String.init)
            if words.count == 2, words[0].lowercased() != "my", words[1] == "I" || words[1].hasPrefix("I'") { return .message(words[0], text: sentence(words[1] + " " + x[2])) }
            return .message(tidy(x[1]), text: sentence(x[2]))
        }
        if let x = m("(?:send (?:a )?(?:text|message) to|text|message) (my .+|\(family)|(?-i:\\p{Lu}).*)$"), x[1].split(separator: " ").count <= 3, match(x[1], #"^(me|it|the|a|an)\b"#, options: .caseInsensitive) == nil { return .message(tidy(x[1]), text: "") }
        return nil
    }

    /// Said without a capital letter.
    private static let family = "mum|mom|mummy|mama|mother|dad|daddy|papa|baba|father|gran|grandma|grandpa|auntie|uncle|sis|bro"

    private static func tidy(_ s: String) -> String { sub(s, "(?i)^(my|the) ", "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func sentence(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    /// Who was meant, from the names in Contacts. More than one means the owner has to say which.
    public static func pick(_ wanted: String, from names: [String]) -> [String] {
        func plain(_ s: String) -> [String] { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let w = plain(wanted)
        guard !w.isEmpty else { return [] }
        let exact = names.filter { plain($0) == w }
        var seen = Set<String>()
        if !exact.isEmpty { return exact.filter { seen.insert($0).inserted } }
        return names.filter { seen.insert($0).inserted }.filter { name in let n = plain(name); return w.allSatisfy(n.contains) }
    }

    /// Digits said or written as a number to dial.
    public static func number(_ s: String) -> String? {
        let digits = s.filter { $0.isNumber || $0 == "+" }
        return digits.count >= 3 && s.allSatisfy({ $0.isNumber || " +-()".contains($0) }) ? digits : nil
    }
}

/// When a sideloaded app stops opening, read from the profile it was signed with.
public enum Signing {
    public static func expiry(_ profile: Data) -> Date? {
        guard let a = profile.range(of: Data("<plist".utf8)), let b = profile.range(of: Data("</plist>".utf8), in: a.lowerBound..<profile.endIndex),
            let plist = try? PropertyListSerialization.propertyList(from: profile[a.lowerBound..<b.upperBound], format: nil) as? [String: Any]
        else { return nil }
        return plist["ExpirationDate"] as? Date
    }
}

/// Words heard while the assistant is talking.
public enum Interruption {
    /// Whether to stop talking: its name, or a plain "stop", and not its own voice coming back through the microphone.
    public static func isMeant(_ heard: String, whileSaying spoken: String) -> Bool {
        // A lone "stop" counts even while it is reading a reminder that says stop.
        if match(heard.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)), "^(stop|wait|quiet|enough)$") != nil { return true }
        guard !isEcho(heard, of: spoken) else { return false }
        if WakePhrase.command(in: heard, strict: true) != nil { return true }
        let t = Router.plain(heard).lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return match(t, #"^(ok |okay |please |no |thank you |thanks )*(stop|stop it|stop talking|be quiet|quiet|enough|that's enough|shut up|hold on|wait|cancel|never ?mind|shush|hush|thank you|thanks)( stop| please| now)*$"#) != nil
    }

    /// True when most of the words heard were just being spoken.
    public static func isEcho(_ heard: String, of spoken: String) -> Bool {
        func words(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let h = words(heard), s = words(Spoken.text(spoken)) + words(spoken)
        guard !h.isEmpty, !s.isEmpty else { return false }
        // In order, too: the owner may well use some of the same words.
        let pairs = Set(zip(s, s.dropFirst()).map { "\($0) \($1)" })
        if h.count == 1 { return s.contains(h[0]) }
        let found = zip(h, h.dropFirst()).filter { pairs.contains("\($0) \($1)") }.count
        return Double(found) >= 0.5 * Double(h.count - 1)
    }
}
