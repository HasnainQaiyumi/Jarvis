import Foundation

/// Decides whether a sentence was meant for the assistant.
public enum WakePhrase {
    private static let openers: Set<String> = [
        "hey", "hay", "he", "pay", "hi", "hello", "ok", "okay", "so", "um", "uh", "good", "morning", "afternoon", "evening", "right", "alright", "yo", "listen", "there", "hiya",
    ]

    /// How requests begin.
    private static let requests: Set<String> = Set(
        "what what's whats who who's when where where's how why which take make start read remember forget tell note end endnote endnotes are do does did ask look calculate split please thanks thank explain give find search remind wake cancel call text set".split(separator: " ").map(String.init))

    /// The request with the name removed, or nil when the assistant was not addressed.
    /// Returns an empty string when only the name was said.
    /// `strict` accepts only the name itself, for use inside a note, where a wrong guess would lose the owner's words.
    public static func command(in sentence: String, strict: Bool = false) -> String? {
        let words = sentence.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        let bare = words.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }

        // "Hey Alden, what's the time?"
        if let i = bare.prefix(4).firstIndex(where: Character.heardAs.contains),
            bare[..<i].allSatisfy(openers.contains)
        {
            return tidy(words[(i + 1)...])
        }
        // The name misheard: "All then, what's the time?"
        let skip = bare.first.map(openers.contains) == true ? 1 : 0
        for length in [2, 1] where !strict && bare.count > skip + length {
            let start = bare[skip..<(skip + length)].joined(separator: " ")
            let known = length == 2 ? Character.heardAsPair : Character.heardAsLoosely
            let next = bare[skip + length], asks = ["can", "could", "would"].contains(next) && bare.count > skip + length + 1 && bare[skip + length + 1] == "you"
            if known.contains(start), requests.contains(next) || asks { return tidy(words[(skip + length)...]) }
        }
        // "What's the time, Alden?" Needs the comma or question mark, so "I spoke to Alden" is ignored.
        if words.count > 1, Character.heardAs.contains(bare[bare.count - 1]),
            words[words.count - 2].hasSuffix(",") || words[words.count - 1].hasSuffix("?")
                // The comma is often left out: "Remind me at 5 Alden".
                || !strict && requests.contains(bare[0]) && !["to", "with", "about", "and", "called", "named", "is", "was", "by", "from", "for", "of", "the", "tell", "ask", "call", "text", "like", "did", "does", "do", "or"].contains(bare[words.count - 2])
        {
            return tidy(words.dropLast())
        }
        return nil
    }

    private static func tidy(_ words: ArraySlice<String>) -> String {
        words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.!;:-"))
    }
}
