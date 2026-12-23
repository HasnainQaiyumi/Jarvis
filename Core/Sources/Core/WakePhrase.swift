import Foundation

/// Decides whether a sentence was meant for the assistant.
public enum WakePhrase {
    private static let openers: Set<String> = [
        "hey", "hi", "hello", "ok", "okay", "so", "um", "uh", "good", "morning", "afternoon", "evening", "right",
    ]

    /// The request with the name removed, or nil when the assistant was not addressed.
    /// Returns an empty string when only the name was said.
    public static func command(in sentence: String) -> String? {
        let words = sentence.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        let bare = words.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }

        // "Hey Alden, what's the time?"
        if let i = bare.prefix(4).firstIndex(where: Character.heardAs.contains),
            bare[..<i].allSatisfy(openers.contains)
        {
            return tidy(words[(i + 1)...])
        }
        // "What's the time, Alden?" Needs the comma or question mark, so "I spoke to Alden" is ignored.
        if words.count > 1, Character.heardAs.contains(bare[bare.count - 1]),
            words[words.count - 2].hasSuffix(",") || words[words.count - 1].hasSuffix("?")
        {
            return tidy(words.dropLast())
        }
        return nil
    }

    private static func tidy(_ words: ArraySlice<String>) -> String {
        words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.!;:-"))
    }
}
