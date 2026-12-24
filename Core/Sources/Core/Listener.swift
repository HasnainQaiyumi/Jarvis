import Foundation

/// Sorts out what was just said, sentence by sentence, because the recogniser often returns several at once:
/// "He's coming at eleven. End note." is a line for the note and then an instruction.
public enum Listener {
    public enum Step: Equatable, Sendable {
        /// Meant for the assistant. `named` is false for a follow-up said without the name.
        case request(String, named: Bool)
        /// Ordinary speech, or a line of the open note.
        case line(String)
        case endNote
    }

    public static func plan(_ text: String, inConversation: Bool, takingNote: Bool) -> [Step] {
        let pieces = sentences(text)
        var steps: [Step] = [], taking = takingNote, talking = inConversation && !takingNote, named = false, i = 0
        while i < pieces.count {
            let piece = pieces[i]
            i += 1
            if taking {
                let command = WakePhrase.command(in: piece, strict: true)
                if Router.isEndOfNote(piece) || command.map(Router.endsNoteWhenNamed) == true {
                    steps.append(.endNote); taking = false
                } else if let command, isClearlyARequest(command + (piece.hasSuffix("?") ? "?" : "")) {
                    steps.append(.request(command, named: true))
                } else if let m = match(piece, #"^(.+?)[,;:]? (?:and )?(?:end note|endnote)[.!]?$"#, options: .caseInsensitive),
                    match(m[1], #"\b(an?|the|my|this|that|each|every|to)$"#, options: .caseInsensitive) == nil
                {
                    steps += [.line(m[1]), .endNote]; taking = false
                } else { steps.append(.line(piece)) }
                continue
            }
            let command = WakePhrase.command(in: piece)
            if command != nil { named = true }
            guard let request = command ?? (talking ? piece : nil) else { steps.append(.line(piece)); continue }
            if request.isEmpty, i < pieces.count { talking = true; continue }  // "Alden. What's the time?"
            talking = false
            switch Router.route(request) {
            case .startNote:
                steps.append(.request(request, named: named)); taking = true
            case .think, .remember:
                // The rest usually belongs with it: "Remember the code is 4471. It's for the boiler."
                var whole = [request]
                while i < pieces.count, WakePhrase.command(in: pieces[i]) == nil { whole.append(pieces[i]); i += 1 }
                steps.append(.request(whole.count == 1 ? request : whole.map(closed).joined(separator: " "), named: named))
            default:
                steps.append(.request(request, named: named))
            }
            named = false
        }
        return steps
    }

    /// Inside a note, words are kept unless they are plainly for the assistant.
    private static func isClearlyARequest(_ s: String) -> Bool {
        if case .think = Router.route(s) {
            return match(s, #"^(what|who|when|where|which|how|why|can you|could you|tell me)\b|^(did|do|does|is|are)\b.*\?$"#, options: .caseInsensitive) != nil
        }
        return true
    }

    private static func closed(_ s: String) -> String { s.last.map { ".?!".contains($0) } == true ? s : s + "." }

    private static let shortened: Set<String> = ["mr.", "mrs.", "ms.", "dr.", "st.", "a.m.", "p.m.", "vs.", "e.g.", "i.e."]

    public static func sentences(_ text: String) -> [String] {
        let words = text.split(whereSeparator: \.isWhitespace)
        var out: [String] = [], current: [Substring] = []
        for (i, w) in words.enumerated() {
            current.append(w)
            guard let last = w.last, ".?!".contains(last), !shortened.contains(w.lowercased()), !(w.count == 2 && last == "."),
                i + 1 == words.count || words[i + 1].first.map({ $0.isUppercase || $0.isNumber || "\"“£$€".contains($0) }) == true
            else { continue }
            out.append(current.joined(separator: " ")); current = []
        }
        if !current.isEmpty { out.append(current.joined(separator: " ")) }
        return out
    }
}
