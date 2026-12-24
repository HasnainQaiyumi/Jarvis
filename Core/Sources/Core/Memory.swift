import Foundation

public struct Note: Codable, Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case fact        // told to remember
        case heard       // the owner speaking near the phone
        case talk        // a conversation with the assistant
        case note        // dictated in note mode, word for word
    }
    public let id: UUID
    public let date: Date
    public let kind: Kind
    public let text: String
    public let reply: String?
    /// Sentences dictated in one go share a session.
    public let session: UUID?

    public init(kind: Kind, text: String, reply: String? = nil, session: UUID? = nil, date: Date = .now, id: UUID = UUID()) {
        self.id = id; self.date = date; self.kind = kind; self.text = text; self.reply = reply; self.session = session
    }
}

/// Something remembered, in the owner's exact words, with the sentences around it for context.
public struct Recollection: Sendable, Equatable, Identifiable {
    public var id: UUID { ids[0] }
    public let ids: [UUID]
    public let date: Date
    public let kind: Note.Kind
    public let text: String

    init(_ notes: ArraySlice<Note>) {
        ids = notes.map(\.id); date = notes.first!.date; kind = notes.first!.kind
        text = notes.map(\.text).joined(separator: " ")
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
    /// Every word said, how often and when last, and who has been introduced. Kept up to date as
    /// memories arrive, so years of them don't slow the app down.
    private var spoken: [String: (count: Int, last: Date)] = [:]
    private var introduced: [String: (name: String, relation: String)] = [:]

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
        try replace(with: notes.filter { !ids.contains($0.id) })
    }

    private func replace(with kept: [Note]) throws {
        var data = Data()
        for note in kept { data.append(try JSONEncoder().encode(note)); data.append(UInt8(ascii: "\n")) }
        try data.write(to: file, options: .atomic)
        notes = []; index = []; spoken = [:]; introduced = [:]
        kept.forEach(insert)
    }

    /// Adds memories from a backup, skipping ones already here. Returns how many were new.
    @discardableResult public func restore(_ backup: Data) throws -> Int {
        let decoder = JSONDecoder(), known = Set(notes.map(\.id))
        let found = backup.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Note.self, from: Data($0)) }
        guard !found.isEmpty || backup.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let new = found.filter { !known.contains($0.id) }
        guard !new.isEmpty else { return 0 }
        let all = (notes + new).sorted { $0.date < $1.date }
        try replace(with: all)
        return new.count
    }

    public func removeAll() throws { try remove(ids: Set(notes.map(\.id))) }

    /// Best matches first. Rare words count more, facts and notes beat chatter, recent beats old.
    /// `related` holds words close in meaning ("car" for "vehicle"), which count for less.
    public func search(_ query: String, related: Set<String> = [], limit: Int = 6, now: Date = .now) -> [Note] {
        ranked(query, related: related, within: nil, now: now).prefix(limit).map { notes[$0] }
    }

    /// What "forget about X" would erase: memories holding every word of X. If none do, only the closest one.
    public func about(_ topic: String) -> [Note] {
        let wanted = Set(Self.words(topic)).subtracting(Self.asking)
        guard !wanted.isEmpty else { return [] }
        let all = notes.indices.filter { wanted.isSubset(of: index[$0]) }.map { notes[$0] }
        return all.isEmpty ? search(topic, limit: 1) : all
    }

    /// What the owner said about something, with the sentences either side, because the detail asked
    /// for is often in the sentence after the one that matches. Understands "yesterday" and the like.
    public func recall(_ query: String, related: Set<String> = [], limit: Int = 5, now: Date = .now, calendar: Calendar = .current) -> [Recollection] {
        let when = When.find(in: query, now: now, calendar: calendar)
        var hits = ranked(when?.rest ?? query, related: related, within: when?.range, now: now)
        // "Today" may be when it happens, not when it was said: "what time is the dentist today?"
        if hits.isEmpty, when != nil { hits = ranked(query, related: related, within: nil, now: now) }
        // "What did I say yesterday?" has no topic, so everything from then counts, in order.
        if hits.isEmpty, let when, Self.words(when.rest).allSatisfy(Self.asking.contains) {
            hits = notes.indices.filter { when.range.contains(notes[$0].date) && notes[$0].kind != .talk }
        }
        var taken = Set<Int>(), found: [Recollection] = []
        for i in hits where !taken.contains(i) && found.count < limit {
            var low = i, high = i
            while low > 0, i - low < 2, !taken.contains(low - 1), joined(low - 1, low) { low -= 1 }
            while high + 1 < notes.count, high - i < 4, !taken.contains(high + 1), joined(high, high + 1) { high += 1 }
            taken.formUnion(low...high)
            found.append(Recollection(notes[low...high]))
        }
        return found
    }

    /// Dictated notes, newest first, each whole.
    public func dictated() -> [Recollection] {
        // Something else said mid-note is stored in between, so gather by session, not position.
        var order: [UUID] = [], parts: [UUID: [Note]] = [:]
        for n in notes where n.kind == .note {
            let key = n.session ?? n.id
            if parts[key] == nil { order.append(key) }
            parts[key, default: []].append(n)
        }
        return order.reversed().map { Recollection(parts[$0]![...]) }
    }

    private func joined(_ a: Int, _ b: Int) -> Bool {
        let (x, y) = (notes[a], notes[b])
        return x.kind == y.kind && x.session == y.session && (x.kind == .note || x.kind == .heard)
            && y.date.timeIntervalSince(x.date) < 180
    }

    private func ranked(_ query: String, related: Set<String>, within range: Range<Date>?, now: Date) -> [Int] {
        let wanted = Set(Self.words(query)).subtracting(Self.asking)
        let near = Set(related.flatMap(Self.words)).subtracting(wanted)
        guard !wanted.isEmpty else { return [] }
        var seenIn: [String: Int] = [:]
        for words in index { for w in Set(words) where wanted.contains(w) || near.contains(w) { seenIn[w, default: 0] += 1 } }
        let total = Double(notes.count)
        func weight(_ w: String) -> Double { log(1 + total / Double(seenIn[w] ?? 1)) }
        return notes.indices.compactMap { i -> (Int, Double)? in
            if let range, !range.contains(notes[i].date) { return nil }
            let words = Set(index[i])
            var score = wanted.intersection(words).reduce(0) { $0 + weight($1) }
            score += near.intersection(words).reduce(0) { $0 + 0.4 * weight($1) }
            guard score > 0 else { return nil }
            // Old questions to the assistant look just like the new one, so they must not win.
            let trust: Double = switch notes[i].kind { case .fact: 1.6; case .note: 1.4; case .heard: 1; case .talk: 0.3 }
            let days = max(0, now.timeIntervalSince(notes[i].date) / 86_400)
            return (i, score * trust * (1 + 0.3 / (1 + days / 30)))
        }
        .sorted { $0.1 == $1.1 ? notes[$0.0].date > notes[$1.0].date : $0.1 > $1.1 }.map(\.0)
    }

    /// Words that ask rather than describe: "what did I say about the plumber" is about the plumber.
    static let asking: Set<String> = Set("talk mention note told tell said spoke happen anything something everything exact exactly detail thing".split(separator: " ").map { stem(String($0)) })

    public func people() -> [Person] {
        introduced.map { key, who in
            Person(name: who.name, relation: who.relation, mentions: spoken[key]?.count ?? 0, lastMentioned: spoken[key]?.last ?? .distantPast)
        }
        .sorted { $0.mentions == $1.mentions ? $0.name < $1.name : $0.mentions > $1.mentions }
    }

    private func insert(_ note: Note) {
        notes.append(note)
        index.append(Self.words(note.text))
        for w in Set(note.text.lowercased().split { !$0.isLetter }.map(String.init)) {
            let before = spoken[w]
            spoken[w] = ((before?.count ?? 0) + 1, max(before?.last ?? .distantPast, note.date))
        }
        for (name, relation) in Self.introductions(note.text) {
            introduced[name.lowercased()] = (introduced[name.lowercased()]?.name ?? name, relation)
        }
    }

    static let relations =
        "wife|husband|partner|fiancée?|girlfriend|boyfriend|mother|mum|mom|father|dad|sister|brother|son|daughter|cousin|uncle|aunt|grandmother|grandfather|friend|boss|manager|colleague|client|doctor|lawyer|accountant|teacher|neighbour|neighbor|landlord|trainer"

    /// "my sister Sara", "Sara is my sister", "my sister's name is Sara"
    static func introductions(_ text: String) -> [(String, String)] {
        guard text.contains("my ") || text.contains("My ") else { return [] }
        var out: [(String, String)] = []
        if let m = mine.flatMap({ match(text, $0) }) { out.append((m[2], m[1])) }
        if let m = theirs.flatMap({ match(text, $0) }) { out.append((m[1], m[2])) }
        return out
    }
    private static let name = #"(\p{Lu}[\p{L}'-]+)"#
    private static let mine = try? NSRegularExpression(pattern: #"\b[Mm]y (?:\w+ )?(\#(relations))(?:'s name is| is called| is named|,)? \#(name)"#)
    private static let theirs = try? NSRegularExpression(pattern: #"\#(name) is my (?:\w+ )?(\#(relations))\b"#)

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
