import Foundation

public struct Note: Codable, Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case fact        // told to remember
        case heard       // the owner speaking near the phone
        case talk        // a conversation with the assistant
    }
    public let id: UUID
    public let date: Date
    public let kind: Kind
    public let text: String
    public let reply: String?

    public init(kind: Kind, text: String, reply: String? = nil, date: Date = .now, id: UUID = UUID()) {
        self.id = id; self.date = date; self.kind = kind; self.text = text; self.reply = reply
    }
}

public struct Person: Sendable, Equatable, Identifiable {
    public var id: String { name.lowercased() }
    public let name: String
    public var relation: String?
    public var mentions: Int
    public var lastMentioned: Date
}

/// Everything the assistant remembers. One line per memory in a file that never leaves the phone.
public final class Memory {
    public private(set) var notes: [Note] = []
    private let file: URL
    private var index: [[String]] = []

    public init(file: URL) throws {
        self.file = file
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let decoder = JSONDecoder()
        // A line cut short by a crash is skipped; the rest still loads.
        for line in try Data(contentsOf: file).split(separator: UInt8(ascii: "\n")) {
            if let note = try? decoder.decode(Note.self, from: Data(line)) { insert(note) }
        }
    }

    public func add(_ note: Note) throws {
        var line = try JSONEncoder().encode(note)
        line.append(UInt8(ascii: "\n"))
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            // Close off a half-written last line, so it cannot swallow this one.
            if end > 0, let r = try? FileHandle(forReadingFrom: file) {
                try r.seek(toOffset: end - 1)
                if try r.read(upToCount: 1) != Data([UInt8(ascii: "\n")]) { line.insert(UInt8(ascii: "\n"), at: 0) }
                try r.close()
            }
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: file)
        }
        insert(note)
    }

    public func remove(ids: Set<UUID>) throws {
        let kept = notes.filter { !ids.contains($0.id) }
        var data = Data()
        for note in kept { data.append(try JSONEncoder().encode(note)); data.append(UInt8(ascii: "\n")) }
        try data.write(to: file, options: .atomic)
        notes = []; index = []
        kept.forEach(insert)
    }

    public func removeAll() throws { try remove(ids: Set(notes.map(\.id))) }

    /// Best matches first. Rare words count more, facts beat chatter, recent beats old.
    public func search(_ query: String, limit: Int = 6, now: Date = .now) -> [Note] {
        let wanted = Set(Self.words(query))
        guard !wanted.isEmpty else { return [] }
        var seenIn: [String: Int] = [:]
        for words in index { for w in Set(words) where wanted.contains(w) { seenIn[w, default: 0] += 1 } }
        let total = Double(notes.count)
        return notes.indices.compactMap { i -> (Note, Double)? in
            let hits = wanted.intersection(index[i])
            guard !hits.isEmpty else { return nil }
            var score = hits.reduce(0) { $0 + log(1 + total / Double(seenIn[$1] ?? 1)) }
            score *= notes[i].kind == .fact ? 1.6 : 1
            let days = max(0, now.timeIntervalSince(notes[i].date) / 86_400)
            return (notes[i], score * (1 + 0.3 / (1 + days / 30)))
        }
        .sorted { $0.1 == $1.1 ? $0.0.date > $1.0.date : $0.1 > $1.1 }
        .prefix(limit).map(\.0)
    }

    public func people() -> [Person] {
        var found: [String: Person] = [:]
        for note in notes {
            for (name, relation) in Self.introductions(note.text) {
                var p = found[name.lowercased()] ?? Person(name: name, relation: nil, mentions: 0, lastMentioned: note.date)
                p.relation = relation
                found[name.lowercased()] = p
            }
        }
        for note in notes {
            let words = Set(note.text.lowercased().split { !$0.isLetter }.map(String.init))
            for key in found.keys where words.contains(key) {
                found[key]!.mentions += 1
                found[key]!.lastMentioned = max(found[key]!.lastMentioned, note.date)
            }
        }
        return found.values.sorted { $0.mentions == $1.mentions ? $0.name < $1.name : $0.mentions > $1.mentions }
    }

    private func insert(_ note: Note) {
        notes.append(note)
        index.append(Self.words(note.text))
    }

    static let relations =
        "wife|husband|partner|fiancée?|girlfriend|boyfriend|mother|mum|mom|father|dad|sister|brother|son|daughter|cousin|uncle|aunt|grandmother|grandfather|friend|boss|manager|colleague|client|doctor|lawyer|accountant|teacher|neighbour|neighbor|landlord|trainer"

    /// "my sister Sara", "Sara is my sister", "my sister's name is Sara"
    static func introductions(_ text: String) -> [(String, String)] {
        let name = #"(\p{Lu}[\p{L}'-]+)"#
        var out: [(String, String)] = []
        if let m = match(text, #"\b[Mm]y (?:\w+ )?(\#(relations))(?:'s name is| is called| is named|,)? \#(name)"#) { out.append((m[2], m[1])) }
        if let m = match(text, #"\#(name) is my (?:\w+ )?(\#(relations))\b"#) { out.append((m[1], m[2])) }
        return out
    }

    static let common: Set<String> = Set(
        "a an and are as at be been but by can did do does for from had has have he her him his how i if in is it its me my of on or our she so that the their them they this to was we were what when where which who will with you your about tell remember know said say please would could should there then just not no yes am".split(separator: " ").map(String.init))

    static func words(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "'s", with: "").split { !$0.isLetter && !$0.isNumber }
            .map(String.init).filter { !common.contains($0) }.map(stem)
    }

    /// Light trimming so "likes" finds "like" and "parked" finds "park".
    static func stem(_ w: String) -> String {
        for end in ["ing", "ed", "es", "s"] where w.count > end.count + 2 && w.hasSuffix(end) && !w.hasSuffix("ss") {
            return trimE(String(w.dropLast(end.count)))
        }
        return trimE(w)
    }
    private static func trimE(_ w: String) -> String { w.count > 3 && w.hasSuffix("e") ? String(w.dropLast()) : w }
}
