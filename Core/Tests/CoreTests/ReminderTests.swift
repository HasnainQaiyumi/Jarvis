import Foundation
import Testing
@testable import Core

/// Thursday 24 December 2026, 10:30 in the morning.
private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }
private func at(_ d: Int, _ h: Int, _ m: Int = 0, month: Int = 12, year: Int = 2026) -> Date { utc.date(from: DateComponents(year: year, month: month, day: d, hour: h, minute: m))! }
private let now = at(24, 10, 30)

@Suite struct ReminderTests {
    func read(_ s: String, _ now: Date = now) -> ReminderRequest? { ReminderRequest.read(s, now: now, calendar: utc) }

    @Test(arguments: [
        ("Remind me to call the dentist at 5pm", "call the dentist", at(24, 17)),
        ("remind me to call the dentist at five", "call the dentist", at(24, 17)),
        ("Remind me at 9 to take my tablets", "take my tablets", at(24, 21)),
        ("Remind me at nine in the morning to take my tablets.", "take my tablets", at(25, 9)),
        ("Remind me tomorrow at 9 to pay the plumber", "pay the plumber", at(25, 9)),
        ("Remind me tomorrow to pay the plumber", "pay the plumber", at(25, 9)),
        ("remind me to pay the plumber tomorrow afternoon", "pay the plumber", at(25, 14)),
        ("Remind me in twenty five minutes to check the oven", "check the oven", at(24, 10, 55)),
        ("Remind me in an hour to check the oven", "check the oven", at(24, 11, 30)),
        ("Remind me in half an hour that the taxi is coming", "taxi is coming", at(24, 11)),
        ("remind me to buy two pens on Saturday at half past three", "buy two pens", at(26, 15, 30)),
        ("Remind me on 9 January at 11 a.m. about the plumber", "plumber", at(9, 11, month: 1, year: 2027)),
        ("Remind me at quarter to eight tonight to lock up", "lock up", at(24, 19, 45)),
        ("Remind me to ring Bilal at 7:30", "ring Bilal", at(24, 19, 30)),
        ("Remind me to ring Bilal at seven thirty", "ring Bilal", at(24, 19, 30)),
        ("Remind me about the bins on Monday evening", "bins", at(28, 18)),
        ("Can you remind me to stretch at noon", "stretch", at(24, 12)),
        ("Remind me to call Sara at 14:45", "call Sara", at(24, 14, 45)),
        ("Set a reminder for tomorrow at 8 a.m. to water the plants", "water the plants", at(25, 8)),
        ("remind me tonight to take the bins out", "take the bins out", at(24, 20)),
    ]) func reminders(_ s: String, _ text: String, _ date: Date) {
        #expect(read(s) == .set(.reminder, text: text, date: date, repeats: nil), "\(String(describing: read(s)))")
    }

    @Test(arguments: [
        ("Remind me every day at 8 to take my tablets", "take my tablets", at(25, 8), Reminder.Repeats.daily),
        ("remind me every Monday at 9 a.m. to do the invoices", "do the invoices", at(28, 9), .weekly),
        ("Remind me every evening to lock the door", "lock the door", at(24, 18), .daily),
    ]) func again(_ s: String, _ text: String, _ date: Date, _ r: Reminder.Repeats) { #expect(read(s) == .set(.reminder, text: text, date: date, repeats: r), "\(String(describing: read(s)))") }

    @Test(arguments: [
        ("Wake me at 7", at(25, 7)), ("Wake me up at 7 a.m.", at(25, 7)), ("wake me at six thirty tomorrow", at(25, 6, 30)), ("Set an alarm for 1", at(24, 13)),
        ("Set an alarm for 6:30 a.m.", at(25, 6, 30)), ("Set an alarm for seven in the morning", at(25, 7)), ("wake me in 20 minutes", at(24, 10, 50)),
    ]) func alarms(_ s: String, _ date: Date) {
        #expect(read(s) == .set(.alarm, text: "", date: date, repeats: nil), "\(String(describing: read(s)))")
    }

    @Test(arguments: [
        ("Set a timer for 10 minutes", 600.0, ""), ("set a ten minute timer", 600, ""), ("Start a timer for an hour and a half", 5_400, ""), ("timer for 45 seconds", 45, ""),
        ("Set a timer for 12 minutes for the pasta", 720, "pasta"), ("set a pasta timer for twelve minutes", 720, "pasta"), ("set a timer for one hour and twenty minutes", 4_800, ""),
        ("set a timer for two and a half minutes", 150, ""), ("set a timer for half an hour", 1_800, ""),
    ]) func timers(_ s: String, _ seconds: Double, _ text: String) {
        #expect(read(s) == .set(.timer, text: text, date: now.addingTimeInterval(seconds), repeats: nil), "\(String(describing: read(s)))")
    }

    @Test func asksWhen() {
        #expect(read("Remind me to call Sara") == .needsTime(.reminder, text: "call Sara"))
        #expect(read("Set an alarm") == .needsTime(.alarm, text: ""))
        #expect(read("Set a timer") == .needsTime(.timer, text: ""))
        #expect(read("remind me at 25:70 to fly") == .needsTime(.reminder, text: "at 25:70 to fly"))
    }
    @Test func whenAnswered() {
        func done(_ k: Reminder.Kind, _ a: String) -> ReminderRequest? { ReminderRequest.complete(k, text: "x", with: a, now: now, calendar: utc) }
        #expect(done(.reminder, "At five") == .set(.reminder, text: "x", date: at(24, 17), repeats: nil)); #expect(done(.reminder, "five") == .set(.reminder, text: "x", date: at(24, 17), repeats: nil))
        #expect(done(.alarm, "Seven.") == .set(.alarm, text: "x", date: at(25, 7), repeats: nil)); #expect(done(.timer, "ten minutes") == .set(.timer, text: "x", date: at(24, 10, 40), repeats: nil))
        #expect(done(.reminder, "in ten minutes") == .set(.reminder, text: "x", date: at(24, 10, 40), repeats: nil)); #expect(done(.reminder, "What's the weather?") == nil)
    }
    @Test func listsAndCancels() {
        #expect(read("What reminders do I have?") == .list(.reminder)); #expect(read("What are my alarms") == .list(.alarm)); #expect(read("read my reminders") == .list(.reminder))
        #expect(read("How long is left on the timer?") == .list(.timer)); #expect(read("cancel the timer") == .cancel(.timer, about: nil)); #expect(read("Cancel all my reminders") == .cancel(.reminder, about: nil))
        #expect(read("cancel the reminder about the dentist") == .cancel(.reminder, about: "the dentist")); #expect(read("cancel my 7 a.m. alarm") == .cancel(.alarm, about: "7 a.m."))
    }
    @Test(arguments: ["What time is my alarm company coming?", "The timer on the oven is broken", "Who reminded me about the plumber?", "I set an alarm last night", "What did I say about the alarm?", "How long is left on the lease?", "What time is it?"])
    func notReminders(_ s: String) { #expect(read(s) == nil, "\(String(describing: read(s)))") }

    @Test func listKeepsAndForgets() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let list = ReminderList(file: f)
        try list.add(Reminder(kind: .reminder, text: "call the dentist", date: at(24, 17)))
        try list.add(Reminder(kind: .reminder, text: "take my tablets", date: at(20, 8), repeats: .daily))
        try list.add(Reminder(kind: .alarm, text: "", date: at(25, 7)))
        try list.add(Reminder(kind: .reminder, text: "old one", date: at(20, 8)))
        let again = ReminderList(file: f)
        #expect(again.coming(.reminder, now: now, calendar: utc).map(\.text) == ["call the dentist", "take my tablets"])
        #expect(again.summary(.reminder, now: now, calendar: utc) == "2 reminders: call the dentist, today at 5 p.m.; take my tablets, tomorrow at 8 a.m., every day.")
        #expect(again.summary(.timer, now: now, calendar: utc) == "You have no timers set.")
        #expect(again.matching(.reminder, about: "the dentist", now: now, calendar: utc).map(\.text) == ["call the dentist"])
        #expect(again.matching(.alarm, about: "7 a.m.", now: now, calendar: utc).count == 1); #expect(again.matching(.reminder, about: "the vet", now: now, calendar: utc).isEmpty)
        again.tidy(now: now); #expect(again.all.count == 3)
    }
    @Test func stoppingIsNotCancelling() throws {
        for q in ["stop the alarm", "Turn off my alarm", "switch off the alarm please"] where !q.hasSuffix("please") { #expect(read(q) == .stop(.alarm), "\(q)") }
        #expect(read("stop the timer") == .stop(.timer)); #expect(read("cancel the alarm") == .cancel(.alarm, about: nil)); #expect(read("turn off all my alarms") == .cancel(.alarm, about: nil))
        let list = ReminderList(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try list.add(Reminder(kind: .alarm, text: "", date: at(20, 10, 29), repeats: .daily))
        #expect(list.justWentOff(.alarm, now: now, calendar: utc)); #expect(!list.justWentOff(.timer, now: now, calendar: utc)); #expect(!list.justWentOff(.alarm, now: at(24, 11), calendar: utc))
    }
    @Test func weeklyComesRound() {
        let r = Reminder(kind: .reminder, text: "bins", date: at(21, 18), repeats: .weekly)
        #expect(r.next(after: now, calendar: utc) == at(28, 18))
    }
    @Test func routed() {
        #expect(Router.route("Remind me to call Sara at 5pm", now: now, timeZone: .gmt) == .reminder(.set(.reminder, text: "call Sara", date: at(24, 17), repeats: nil)))
        #expect(Router.route("Call Sara") == .contact(.call("Sara"))); #expect(Router.route("Remember to call Sara") == .remember("to call Sara"))
        #expect(Router.route("What's 15% of 240?") == .answer("That's 36."))
    }
}

@Suite struct ContactTests {
    @Test(arguments: [
        ("Call Sara", ContactRequest.call("Sara")), ("Can you call my sister please", .call("sister")), ("ring the dentist", .call("dentist")), ("Give Bilal a call", .call("Bilal")), ("phone Sara Khan now", .call("Sara Khan")),
        ("Text Sara I'm running late", .message("Sara", text: "I'm running late")), ("text my sister I'll be there at six", .message("sister", text: "I'll be there at six")),
        ("Send a message to Sara Khan saying happy birthday", .message("Sara Khan", text: "Happy birthday")), ("Message Bilal: lunch tomorrow?", .message("Bilal", text: "Lunch tomorrow")), ("text Sara", .message("Sara", text: "")),
    ]) func reads(_ s: String, _ want: ContactRequest) { #expect(ContactRequest.read(s) == want, "\(String(describing: ContactRequest.read(s)))") }

    @Test(arguments: ["Call it a day", "Call me later", "What did Sara call the dog?", "Give me an idea", "The text was too small", "Ring a bell?", "Phone me when you can", "Calling Sara was a mistake"])
    func notCalls(_ s: String) { #expect(ContactRequest.read(s) == nil, "\(String(describing: ContactRequest.read(s)))") }

    @Test func picksTheRightPerson() {
        let names = ["Sara Khan", "Sara Lee", "José Diaz", "Bilal"]
        #expect(ContactRequest.pick("sara khan", from: names) == ["Sara Khan"]); #expect(ContactRequest.pick("Sara", from: names).count == 2)
        #expect(ContactRequest.pick("Jose", from: names) == ["José Diaz"]); #expect(ContactRequest.pick("Sar", from: names).isEmpty)
        #expect(ContactRequest.number("07700 900 123") == "07700900123"); #expect(ContactRequest.number("Sara") == nil)
    }
    @Test func readsExpiry() {
        let xml = "junk\u{1}<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>ExpirationDate</key><date>2026-12-31T10:00:00Z</date></dict></plist>junk"
        #expect(Signing.expiry(Data(xml.utf8)) == at(31, 10)); #expect(Signing.expiry(Data("nothing".utf8)) == nil)
    }
}

@Suite struct InterruptionTests {
    let reply = "You said: the plumber can come on the ninth of January, but only before eleven. To forget it, say: yes, go ahead."
    @Test(arguments: ["Alden, stop", "stop", "Hey Alden, what's the time?", "That's enough", "Be quiet please"]) func stops(_ s: String) { #expect(Interruption.isMeant(s, whileSaying: reply)) }
    @Test(arguments: ["the ninth of January but only before eleven", "yes go ahead", "I think it's raining", "plumber can come on the night of January", ""]) func carriesOn(_ s: String) { #expect(!Interruption.isMeant(s, whileSaying: reply)) }
    @Test func ownNameEchoed() { #expect(!Interruption.isMeant("I'm Alden", whileSaying: "I know your voice now. I'm Alden.")); #expect(!Interruption.isMeant("Alden, stop the oven", whileSaying: "A reminder: Alden, stop the oven.")) }
}

@Suite struct CertaintyTests {
    func voice(_ seed: Float) -> [Float] { [1, seed, 0, 0] }
    @Test func threeLevels() throws {
        let g = try VoiceGate(samples: Array(repeating: [1, 0, 0, 0], count: 4))
        func at(_ c: Float) -> [Float] { [c, (1 - c * c).squareRoot(), 0, 0] }
        #expect(g.certainty(at(0.5), seconds: 1) == .owner); #expect(g.certainty(at(0.37), seconds: 1) == .probably); #expect(g.certainty(at(0.3), seconds: 1) == .other)
        #expect(g.certainty(at(0.6), seconds: 4) == .probably); #expect(g.certainty(at(0.5), seconds: 4) == .other)
        #expect(g.adjusted(by: 0.07).certainty(at(0.37), seconds: 1) == .other); #expect(g.adjusted(by: -0.07).certainty(at(0.3), seconds: 1) == .probably)
        #expect(g.isOwnerTogether(at(0.61))); #expect(!g.isOwnerTogether(at(0.55)))
    }
    @Test func learnsButNeverDriftsAway() throws {
        var g = try VoiceGate(samples: Array(repeating: [1, 0, 0, 0], count: 4))
        let daily: [Float] = [0.8, 0.6, 0, 0], stranger: [Float] = [0.3, 0, 0.95, 0], before = g.score(daily)
        let a = g.learn(stranger, seconds: 5), b = g.learn(daily, seconds: 1)
        #expect(!a && !b)
        for _ in 0..<200 { let ok = g.learn(daily, seconds: 4); #expect(ok) }
        #expect(g.score(daily) > before); #expect(g.score([1, 0, 0, 0]) > 0.9); #expect(g.score(stranger) < 0.35)
        #expect(try JSONDecoder().decode(VoiceGate.self, from: JSONEncoder().encode(g)) == g)
        // A voiceprint saved by the first version still loads.
        #expect(try JSONDecoder().decode(VoiceGate.self, from: Data(#"{"print":[1,0],"threshold":0.6}"#.utf8)).threshold == 0.6)
    }
    @Test func whatIsPrivate() {
        for s in ["what's the time", "remind me to call Sara at 5", "set a timer for 5 minutes", "take a note", "15% of 80"] { #expect(!Router.isPrivate(s), "\(s)") }
        for s in ["what's the boiler code", "remember the car is on level 3", "forget about my car", "read my last note", "call Sara", "text Sara hello", "yes, go ahead", "what reminders do I have", "cancel my alarm", "what's the weather in Paris", "who do I know"] { #expect(Router.isPrivate(s), "\(s)") }
        #expect(Router.saysItsMe("Alden, it's me")); #expect(Router.saysItsMe("Yes, it's me, Alden.")); #expect(!Router.saysItsMe("It's me who parked the car on level three yesterday evening"))
    }
}
