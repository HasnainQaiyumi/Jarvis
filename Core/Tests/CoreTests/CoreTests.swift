import Foundation
import Testing
@testable import Core

@Suite struct WakePhraseTests {
    @Test(arguments: [
        ("Alden, what's the time?", "what's the time?"), ("Hey Alden what's the time?", "what's the time?"),
        ("Good evening, Alden.", ""), ("What's the time, Alden?", "What's the time"), ("Aldan, stop", "stop"),
    ]) func addressed(_ s: String, _ want: String) { #expect(WakePhrase.command(in: s) == want) }

    @Test(arguments: ["I was talking to Alden", "What a nice day", "", "My cousin Alden is late", "We met Alden yesterday"])
    func ignored(_ s: String) { #expect(WakePhrase.command(in: s) == nil) }
}

@Suite struct MoneyTests {
    // Expected values worked out separately with 50-digit decimals in Python.
    @Test func reference() {
        #expect(Money.cents(Money.loanPayment(principal: 300_000, yearlyRate: 5, months: 360)!) == 1610.46)
        #expect(Money.cents(Money.loanPayment(principal: 20_000, yearlyRate: 6, months: 60)!) == 386.66)
        #expect(Money.cents(Money.loanPayment(principal: 1_200, yearlyRate: 0, months: 12)!) == 100)
        #expect(Money.cents(Money.savings(start: 0, monthly: 500, yearlyRate: 6, months: 120)!) == 81_939.67)
        #expect(Money.cents(Money.savings(start: 10_000, monthly: 0, yearlyRate: 4, months: 60)!) == 12_209.97)
        let fast = Money.payoff(principal: 300_000, yearlyRate: 5, payment: 1810.46)!
        #expect(fast.months == 283)
        #expect(Money.payoff(principal: 100_000, yearlyRate: 12, payment: 900) == nil)
    }
    @Test(arguments: [
        ("What's 15% of 240?", "That's 36."), ("what is 7.5 percent of $1,200", "That's 90."),
        ("20% off 85", "That's 68."), ("80 plus 25%", "That's 100."), ("What's 12 times 8.5?", "That's 102."),
        ("100 divided by 3", "That's 33.33."), ("5 divided by 0", "You can't divide by zero, I'm afraid."),
        ("Split 240 between 5", "That's 48 each."), ("What is 5 minus 9", "That's minus 4."),
        ("If I save 500 a month for 10 years at 6%", "After 10 years you'd have 81,939.67, of which 21,939.67 is growth."),
        ("Mortgage of 300k at 5% over 30 years", "The payment is 1,610.46 a month, with 279,767.35 interest in total."),
    ]) func spoken(_ q: String, _ a: String) { #expect(MoneyQuestion.answer(q) == a) }

    @Test func extraPayments() {
        let a = MoneyQuestion.answer("Loan of 300,000 at 5% for 30 years if I pay an extra 200 a month")
        #expect(a?.contains("The payment is 1,610.46") == true)
        #expect(a?.contains("6 years and 5 months early") == true)
    }
    @Test(arguments: ["I need a loan", "Who is my 5 a.m. alarm for?", "I saved 3 kittens", "Tell me about the 2 brothers"])
    func notMoney(_ q: String) { #expect(MoneyQuestion.answer(q) == nil) }
}

@Suite struct MemoryTests {
    func fresh() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    @Test func survivesRestart() throws {
        let f = fresh()
        try Memory(file: f).add(Note(kind: .fact, text: "The car is parked on level 3"))
        let again = try Memory(file: f)
        #expect(again.search("where did I park the car").first?.text == "The car is parked on level 3")
    }
    @Test func survivesCrashMidWrite() throws {
        let f = fresh()
        try Memory(file: f).add(Note(kind: .fact, text: "one apple"))
        let h = try FileHandle(forWritingTo: f); try h.seekToEnd(); try h.write(contentsOf: Data(#"{"id":"broken"#.utf8)); try h.close()
        let m = try Memory(file: f)
        try m.add(Note(kind: .fact, text: "two pears"))
        #expect(try Memory(file: f).notes.map(\.text) == ["one apple", "two pears"])
    }
    @Test func rightMemoryWins() throws {
        let m = try Memory(file: fresh())
        try m.add(Note(kind: .heard, text: "I had coffee this morning"))
        try m.add(Note(kind: .fact, text: "Sara likes her coffee black"))
        try m.add(Note(kind: .heard, text: "Traffic was awful"))
        #expect(m.search("how does Sara like her coffee").first?.text == "Sara likes her coffee black")
        #expect(m.search("elephants").isEmpty)
    }
    @Test func forgetsForGood() throws {
        let f = fresh(), m = try Memory(file: f)
        try m.add(Note(kind: .fact, text: "secret plan")); try m.add(Note(kind: .fact, text: "keep this"))
        try m.remove(ids: Set(m.search("secret").map(\.id)))
        #expect(try Memory(file: f).notes.map(\.text) == ["keep this"])
        #expect(try !String(contentsOf: f, encoding: .utf8).contains("secret"))
    }
    @Test func knowsPeople() throws {
        let m = try Memory(file: fresh())
        try m.add(Note(kind: .heard, text: "I had lunch with my sister Sara"))
        try m.add(Note(kind: .heard, text: "Omar is my accountant"))
        try m.add(Note(kind: .heard, text: "Sara's flight lands at nine"))
        #expect(m.people().map(\.name) == ["Sara", "Omar"])
        #expect(m.people().map(\.relation) == ["sister", "accountant"])
        #expect(m.people().first?.mentions == 2)
    }
    @Test func fastWithYearsOfNotes() throws {
        let f = fresh(), e = JSONEncoder()
        var d = Data()
        for i in 0..<50_000 { d.append(try e.encode(Note(kind: .heard, text: "note \(i) about project \(i % 97) and lunch"))); d.append(10) }
        try d.write(to: f)
        let m = try Memory(file: f), t = Date()
        #expect(m.search("project 42").count == 6)
        #expect(Date().timeIntervalSince(t) < 5)
    }
}

@Suite struct RouterTests {
    @Test(arguments: [
        ("", Route.greet), ("Thank you.", .dismiss), ("never mind", .dismiss),
        ("Remember that my locker code is 4417", .remember("my locker code is 4417")),
        ("Forget about the locker", .forget("the locker")), ("Who do I know?", .people),
        ("What's 10% of 50?", .answer("That's 5.")),
        ("What's the weather in Paris?", .online("What's the weather in Paris?")),
        ("Look up the tallest building", .online("the tallest building")),
        ("What should I do this weekend?", .think("What should I do this weekend?")),
        ("Remember when we went to Rome?", .think("Remember when we went to Rome?")),
    ]) func routes(_ q: String, _ want: Route) { #expect(Router.route(q) == want) }

    @Test(arguments: ["What's the latest on my divorce?", "Is my current salary enough?", "What news did my doctor give me?"])
    func privateStaysOnPhone(_ q: String) { #expect(Router.route(q) == .think(q)) }

    @Test func time() {
        let d = Date(timeIntervalSince1970: 1_766_500_500)  // 14:35 UTC
        #expect(Router.route("What time is it?", now: d, timeZone: .gmt) == .answer("It's 2:35 p.m."))
    }
    @Test func confirmations() {
        #expect(yesOrNo("Yes, please.") == true); #expect(yesOrNo("No, don't") == false)
        #expect(yesOrNo("What time is it?") == nil); #expect(yesOrNo("Yesterday was fine") == nil)
        #expect(Character.wantsOnline("ONLINE.")); #expect(!Character.wantsOnline("You were online yesterday"))
    }
    @Test func promptIsBounded() {
        let long = (0..<50).map { Note(kind: .heard, text: String(repeating: "word\($0) ", count: 100)) }
        let p = Prompt.build(request: "hello", memories: long.map { Recollection([$0]) }, recent: long)
        #expect(p.count < 7_200); #expect(p.hasSuffix("REQUEST: hello"))
    }
}

@Suite struct VoiceGateTests {
    /// A fake speaker: a fixed direction plus wobble.
    func voice(_ seed: Int, _ take: Int, wobble: Float) -> [Float] {
        var a = SeededRandom(UInt64(seed)), b = SeededRandom(UInt64(seed * 1000 + take))
        return (0..<256).map { _ in a.next() + wobble * b.next() }
    }
    @Test func acceptsOwnerRejectsOthers() throws {
        let gate = try VoiceGate(samples: (0..<8).map { voice(1, $0, wobble: 0.5) })
        #expect((100..<200).allSatisfy { gate.isOwner(voice(1, $0, wobble: 0.5)) })
        #expect((2..<102).allSatisfy { !gate.isOwner(voice($0, 0, wobble: 0.5)) })
    }
    @Test func refusesBadEnrolment() {
        #expect(throws: VoiceGate.EnrolError.needMoreSamples) { try VoiceGate(samples: [[1, 0], [1, 0]]) }
        #expect(throws: VoiceGate.EnrolError.inconsistentSamples) { try VoiceGate(samples: (1...6).map { voice($0, 0, wobble: 0) }) }
    }
    @Test func rejectsRubbish() throws {
        let gate = try VoiceGate(samples: (0..<5).map { voice(1, $0, wobble: 0.3) })
        #expect(!gate.isOwner([])); #expect(!gate.isOwner([Float](repeating: 0, count: 256))); #expect(!gate.isOwner([Float](repeating: .nan, count: 256)))
    }
}
struct SeededRandom {
    var s: UInt64
    init(_ seed: UInt64) { s = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> Float { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Float(s % 20_001) / 10_000 - 1 }
}

@Suite struct ClaudeTests {
    func json(_ s: String) -> Data { Data(s.utf8) }
    @Test func sendsOnlyTheQuestion() throws {
        let o = try JSONSerialization.jsonObject(with: Claude.body(question: "Tallest building?")) as! [String: Any]
        let m = o["messages"] as! [[String: Any]]
        #expect(m.count == 1); #expect(m[0]["content"] as? String == "Tallest building?")
    }
    @Test func readsAnswers() throws {
        let ok = #"{"stop_reason":"end_turn","content":[{"type":"text","text":"Let me look."},{"type":"server_tool_use","id":"a"},{"type":"web_search_tool_result","content":[]},{"type":"text","text":"It is "},{"type":"text","text":"sunny."}]}"#
        #expect(try Claude.read(json(ok), status: 200) == .text("It is sunny."))
        #expect(try Claude.read(json(#"{"stop_reason":"refusal","content":[]}"#), status: 200) == .declined)
        #expect(throws: Claude.Failure.badKey) { try Claude.read(Data(), status: 401) }
        #expect(throws: Claude.Failure.busy) { try Claude.read(Data(), status: 529) }
        #expect(throws: Claude.Failure.unreadable) { try Claude.read(json("nope"), status: 200) }
    }
    @Test func resumesAfterPause() throws {
        guard case .paused(let d) = try Claude.read(json(#"{"stop_reason":"pause_turn","content":[{"type":"text","text":"x"}]}"#), status: 200) else { Issue.record("no pause"); return }
        let o = try JSONSerialization.jsonObject(with: Claude.body(question: "q", pausedContent: [d])) as! [String: Any]
        #expect((o["messages"] as! [[String: Any]]).map { $0["role"] as! String } == ["user", "assistant"])
    }
}

@Suite struct NoteTests {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).jsonl")
    var london: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; return c }
    /// Wednesday 23 December 2026, 3 p.m.
    let now = ISO8601DateFormatter().date(from: "2026-12-23T15:00:00Z")!

    func ramble(_ m: Memory, _ lines: [String], hoursAgo: Double, session: UUID? = UUID()) throws {
        for (i, l) in lines.enumerated() {
            try m.add(Note(kind: session == nil ? .heard : .note, text: l, session: session, date: now.addingTimeInterval(-hoursAgo * 3600 + Double(i) * 6)))
        }
    }
    let kitchen = ["Right so I finally got hold of the plumber.", "His name is Tariq I think.", "He said it'll be four hundred and eighty five pounds.",
        "And he can come on the ninth of January but only before eleven.", "Anyway the tiles are a separate thing.", "The tile shop wants a deposit of two hundred."]

    @Test func findsDetailInTheNextSentence() throws {
        let m = try Memory(file: file)
        try ramble(m, kitchen, hoursAgo: 30)
        for i in 0..<200 { try m.add(Note(kind: .heard, text: "Chatter number \(i) about lunch and the office", date: now.addingTimeInterval(-Double(i) * 900))) }
        try m.add(Note(kind: .talk, text: "What did the plumber quote me?", reply: "I don't know.", date: now.addingTimeInterval(-60)))
        let r = try #require(m.recall("What did the plumber quote me?", now: now, calendar: london).first)
        #expect(r.text.contains("four hundred and eighty five pounds")); #expect(r.text.contains("ninth of January"))
        #expect(r.kind == .note)
    }
    @Test func readsBackWordForWord() throws {
        let m = try Memory(file: file)
        try ramble(m, kitchen, hoursAgo: 30); try ramble(m, ["Second note.", "Just this."], hoursAgo: 1)
        let again = try Memory(file: file).dictated()
        #expect(again.map(\.text) == ["Second note. Just this.", kitchen.joined(separator: " ")])
        #expect(Set(again[1].ids).count == 6)
    }
    @Test func aQuestionMidNoteDoesNotSplitIt() throws {
        let m = try Memory(file: file), s = UUID()
        try m.add(Note(kind: .note, text: "One.", session: s)); try m.add(Note(kind: .talk, text: "Time?", reply: "Three."))
        try m.add(Note(kind: .note, text: "Two.", session: s))
        #expect(m.dictated().map(\.text) == ["One. Two."])
    }
    @Test func understandsDays() throws {
        let m = try Memory(file: file)
        try ramble(m, ["The dentist moved me to Friday."], hoursAgo: 28, session: nil)
        try ramble(m, ["The dentist rang again and it is Thursday now."], hoursAgo: 5, session: nil)
        #expect(m.recall("what did I say yesterday?", now: now, calendar: london).map(\.text) == ["The dentist moved me to Friday."])
        #expect(m.recall("what did I say about the dentist this morning", now: now, calendar: london).first?.text.contains("Thursday") == true)
        #expect(m.recall("what did I say on Tuesday", now: now, calendar: london).count == 1)
        #expect(m.recall("what did I say about elephants yesterday", now: now, calendar: london).isEmpty)
    }
    @Test func findsWordsCloseInMeaning() throws {
        let m = try Memory(file: file)
        try m.add(Note(kind: .fact, text: "The car is on level three"))
        #expect(m.recall("where is my vehicle").isEmpty)
        #expect(m.recall("where is my vehicle", related: ["car", "truck"]).count == 1)
    }
    @Test(arguments: ["take a note", "Take some notes, please.", "start a new note", "Listen to this", "Make a note.", "note mode"])
    func starts(_ s: String) { #expect(Router.route(s) == .startNote) }
    @Test(arguments: ["End note.", "Okay, end the note", "stop dictation", "Save the note please"])
    func ends(_ s: String) { #expect(Router.isEndOfNote(s)); #expect(Router.route(s) == .endNote) }
    @Test(arguments: ["I must end my notes with a joke", "Then he handed me the end note from the file", "Stop"])
    func staysInNote(_ s: String) { #expect(!Router.isEndOfNote(s)) }
    @Test(arguments: ["Read my last note", "read that back", "read me back the note", "What was my last note?"])
    func reads(_ s: String) { #expect(Router.route(s) == .readNote) }
    @Test func shortNotesStillWork() {
        #expect(Router.route("Make a note that the boiler code is 4471") == .remember("the boiler code is 4471"))
        #expect(Router.route("take a note: call Mum") == .remember("call Mum"))
        #expect(Router.route("How long do octopuses live?") == .think("How long do octopuses live?"))
    }
    @Test func soundsRightAloud() {
        #expect(Spoken.text("That's £81,939.67 a year, not $5.00.") == "That's 81,939 pounds and 67 pence a year, not 5 dollars.")
        #expect(Spoken.text("£3.05, €2 million, 2:35 p.m., 9:05") == "3 pounds and 5 pence, 2 million euros, 2 35 p.m., 9 oh 5")
        #expect(Spoken.sentences("Yes. It is 2 35 p.m. and all is well. Shall I go on? No.") == ["Yes. It is 2 35 p.m. and all is well.", "Shall I go on? No."])
        #expect(Spoken.sentences("One thing").count == 1); #expect(Spoken.sentences("").isEmpty)
    }
}

@Suite struct RobustnessTests {
    @Test(arguments: [
        ("olden what's the time", "what's the time"), ("All then, what's the time?", "what's the time?"), ("All done, what's the time?", "what's the time?"),
        ("Hey all them take a note", "take a note"), ("Hay Alden take a note", "take a note"), ("Pay all them, take a note.", "take a note"),
        ("Hold an end note", "end note"), ("Open end note", "end note"), ("Odin what was the time.", "what was the time"),
    ]) func misheardName(_ said: String, _ want: String) { #expect(WakePhrase.command(in: said) == want || WakePhrase.command(in: said + "?") == want) }
    @Test(arguments: ["All done!", "All then went home", "Open the window please", "All in all it was fine", "He also didn't call", "Hold an umbrella", "Or the other one"])
    func notTheName(_ s: String) { #expect(WakePhrase.command(in: s) == nil) }

    @Test(arguments: ["End note", "EndNote", "Endnotes", "Endnote.", "end the note, please"]) func endsNote(_ s: String) { #expect(Router.isEndOfNote(s)) }
    @Test(arguments: ["and note", "ends now.", "and Nod", "done", ""]) func endsNamed(_ s: String) {
        #expect(Router.endsNoteWhenNamed(s)); #expect(!Router.isEndOfNote(s))
    }
    /// "Okay" at the start of a new request must never confirm erasing something.
    @Test func onlyAClearYesConfirms() {
        for s in ["Okay, what's the weather", "Yes I was at the shop", "Sure is cold today", "ok so anyway"] { #expect(yesOrNo(s) == nil, "\(s)") }
        for s in ["Yes, go ahead.", "Yes please", "okay", "Go ahead"] { #expect(yesOrNo(s) == true, "\(s)") }
        #expect(yesOrNo("Yes, forget them all", forgetting: true) == true)
    }
    @Test func backupRestoresWithoutDoubles() throws {
        let dir = FileManager.default.temporaryDirectory, a = dir.appending(path: "\(UUID())"), b = dir.appending(path: "\(UUID())")
        let old = try Memory(file: a); try old.add(Note(kind: .fact, text: "The boiler code is 4471")); try old.add(Note(kind: .note, text: "Line", session: UUID()))
        let new = try Memory(file: b); try new.add(Note(kind: .fact, text: "Something newer"))
        let backup = try Data(contentsOf: a)
        #expect(try new.restore(backup) == 2); #expect(try new.restore(backup) == 0)
        #expect(try Memory(file: b).notes.count == 3); #expect(new.recall("boiler code").first?.text.contains("4471") == true)
        #expect(throws: (any Error).self) { try new.restore(Data("not a backup".utf8)) }
        #expect(new.notes.count == 3)
    }
    @Test func voiceCheckStrictness() throws {
        let g = try VoiceGate(samples: Array(repeating: [1, 2, 3], count: 4))
        #expect(g.adjusted(by: 0.08).threshold > g.threshold); #expect(g.adjusted(by: -1).threshold == 0.42)
        // A score of about 0.5 passes only for a very short phrase.
        let so: [Float] = [3, -0.35, 1.3]
        #expect(g.score(so) > 0.48 && g.score(so) < 0.54)
        #expect(g.isOwner(so, seconds: 1)); #expect(!g.isOwner(so, seconds: 2)); #expect(!g.isOwner(so, seconds: 5))
    }
}

/// Each of these was a real fault found in review.
@Suite struct ReviewTests {
    typealias S = Listener.Step
    func plan(_ s: String, talking: Bool = false, note: Bool = false) -> [S] { Listener.plan(s, inConversation: talking, takingNote: note) }

    @Test func severalSentencesAtOnce() {
        #expect(plan("He can come at 9 a.m. on Friday, but only before eleven. End note.", note: true) == [.line("He can come at 9 a.m. on Friday, but only before eleven."), .endNote])
        #expect(plan("only before eleven end note", note: true) == [.line("only before eleven"), .endNote])
        #expect(plan("I must add an end note.", note: true) == [.line("I must add an end note.")])
        #expect(plan("Alden, take a note. The plumber quoted £485.") == [.request("take a note", named: true), .line("The plumber quoted £485.")])
        #expect(plan("I'm home. Alden, what's the time?") == [.line("I'm home."), .request("what's the time?", named: true)])
        #expect(plan("Alden. What's the time?") == [.request("What's the time?", named: true)])
        #expect(plan("Alden, remember the code is 4471. It's for the boiler.") == [.request("remember the code is 4471. It's for the boiler.", named: true)])
        #expect(plan("Alden, what's the weather in Paris? I've been feeling ill.") == [.request("what's the weather in Paris?", named: true), .line("I've been feeling ill.")])
        #expect(plan("Alden.") == [.request("", named: true)]); #expect(plan("") == [])
        #expect(plan("And the day after?", talking: true) == [.request("And the day after?", named: false)])
        #expect(Listener.sentences("It costs 5.5 pounds. Dr. Khan agreed! 9 people came") == ["It costs 5.5 pounds.", "Dr. Khan agreed!", "9 people came"])
    }
    @Test func dictationIsNeverTakenForACommand() {
        for s in ["Also ask the plumber about the leak.", "Also, take the old tiles to the tip.", "Holden will bring the ladder on Friday.", "Alden is a nice name for a boy.", "Open the windows first."] {
            #expect(plan(s, note: true) == [.line(s)], "\(s)")
        }
        #expect(plan("Alden, what's the time?", note: true) == [.request("what's the time?", named: true)])
        #expect(plan("Alden, end note.", note: true) == [.endNote])
        #expect(plan("Holden will bring the ladder on Friday.") == [.line("Holden will bring the ladder on Friday.")])
    }
    @Test func nothingGoesOnlineByAccident() {
        #expect(yesOrNo("Forget it") == false); #expect(yesOrNo("Forget it", forgetting: true) == true)
        #expect(yesOrNo("Yes. Go ahead.") == true)
        #expect(Router.route("What did the plumber say about the price of tiles?") == .think("What did the plumber say about the price of tiles?"))
        #expect(Router.namesTheInternet("Ask Claude about tides")); #expect(!Router.namesTheInternet("Sara's latest scan showed a lump"))
    }
    @Test func forgettingIsPrecise() throws {
        let m = try Memory(file: FileManager.default.temporaryDirectory.appending(path: "\(UUID())"))
        for t in ["The dentist appointment is tomorrow at 3", "Sara lands at noon tomorrow", "The boiler man comes tomorrow"] { try m.add(Note(kind: .fact, text: t)) }
        #expect(m.about("the dentist appointment tomorrow").map(\.text) == ["The dentist appointment is tomorrow at 3"])
        #expect(m.about("the dentist visit").count == 1); #expect(m.about("elephants").isEmpty)
    }
    @Test func todayCanMeanWhenItHappens() throws {
        let m = try Memory(file: FileManager.default.temporaryDirectory.appending(path: "\(UUID())"))
        try m.add(Note(kind: .fact, text: "My dentist appointment is on Thursday at 3", date: .now.addingTimeInterval(-3 * 86_400)))
        #expect(m.recall("What time is my dentist appointment today?").count == 1)
    }
    @Test func moneyNeverCrashesOrGuesses() {
        #expect(MoneyQuestion.answer("10,000,000,000 times 10,000,000,000")?.contains("more than") == true)
        #expect(Money.say(.infinity).contains("more than")); #expect(Money.say(.nan).contains("more than"))
        _ = MoneyQuestion.answer("99999999999999999999 million plus 1")
        #expect(MoneyQuestion.answer("Mortgage on a 500,000 house with 20% down at 5% over 30 years")?.contains("Borrowing 400,000, the payment is 2,147.29") == true)
        #expect(MoneyQuestion.answer("Payment on a loan of 300,000 at 5 1/2% over 30 years")?.contains("1,703.37") == true)
        #expect(MoneyQuestion.answer("I have 10,000 in savings and save 500 a month at 4% for 5 years")?.contains("45,") == true)
        for q in ["Invest 50 a week for 10 years at 5%", "How much can I borrow if I pay 1,500 a month over 30 years at 5%", "20% of 500 plus 10% of 300", "Split 240 between 4 with a 10% tip", "Save 5,000 a year for 10 years"] {
            #expect(MoneyQuestion.answer(q) == nil, "\(q)")
        }
        #expect(MoneyQuestion.answer("1 divided by 300") == "That's about 0.0033."); #expect(MoneyQuestion.answer("1 divided by 2") == "That's 0.5.")
        #expect(MoneyQuestion.answer("100 divided by 8") == "That's 12.50."); #expect(Money.full(1.0 / 3) == "0.33333333"); #expect(Money.full(1200) == "1200")
    }
    @Test func yearsOfMemoriesStayQuick() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID())")
        var data = Data()
        for i in 0..<20_000 { data.append(try JSONEncoder().encode(Note(kind: .heard, text: i % 100 == 0 ? "I saw my cousin Bilal about job \(i)" : "We talked for a while about the garden and the number \(i)"))); data.append(10) }
        try data.write(to: file)
        var m: Memory!
        func timed(_ what: String, _ f: () throws -> Void) rethrows -> Duration { let t = try ContinuousClock().measure(f); print("TIME \(what) \(t)"); return t }
        _ = try timed("load") { m = try Memory(file: file) }
        #expect(m.people().first?.mentions == 200)
        #expect(timed("people") { _ = m.people() } < .milliseconds(20))
        _ = timed("recall") { _ = m.recall("what did Bilal say about the garden") }
    }
}
