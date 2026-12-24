import Foundation
import Testing
@testable import Core

/// Ways people really say things, most of which an earlier version got wrong. Thursday 24 December 2026, 10:30 in London.
@Suite struct SpokenTests {
    let zone = TimeZone(identifier: "Europe/London")!
    var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = zone; return c }
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12, year: Int = 2026) -> Date { calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))! }
    func route(_ s: String) -> Route { Router.route(s, now: at(24, 10, 30), timeZone: zone) }
    func reminder(_ s: String) -> (text: String, date: Date, repeats: Reminder.Repeats?)? { if case .reminder(.set(_, let t, let d, let r)) = route(s) { (t, d, r) } else { nil } }

    @Test(arguments: [
        ("what's the monthly payment on a loan of 50 lakh at 8.5% for 20 years", "43,391.16"), ("what is 10% of 5 lakh", "50,000"), ("what is 5% of 2 crore", "1,000,000"),
        ("what is 10% of 1 crore 20 lakh", "1,200,000"), ("what is 2 hundred and 50 thousand divided by 2", "125,000"), ("what is fifteen percent of two hundred", "30"), ("what's 45 plus 55 minus 20", "80"),
        ("what is a 20% tip on 85", "17, making 102"), ("split 120 between 4", "30 each"),
    ]) func money(_ said: String, _ want: String) { if case .answer(let a) = route(said) { #expect(a.contains(want), "\(a)") } else { Issue.record("not answered: \(said)") } }
    @Test func moneyNeverGuesses() { #expect(MoneyQuestion.answer("what is 10% of a few lakh") == nil); #expect(MoneyQuestion.answer("we need to split 2 by 4 timbers") == nil) }

    @Test func days() {
        for (said, text, date, repeats) in [
            ("remind me to pay rent on the 1st at 9 am", "pay rent", at(1, 9, month: 1, year: 2027), nil), ("remind me the day after tomorrow at 5 pm to call Ali", "call Ali", at(26, 17), nil),
            ("remind me day after tomorrow at 5 pm to call Ali", "call Ali", at(26, 17), nil), ("remind me on Fridays at 5 pm to call Ali", "call Ali", at(25, 17), .weekly),
            ("remind me every weekday at 8 am to take my tablets", "take my tablets", at(25, 8), .weekdays), ("remind me at 1745 to leave", "leave", at(24, 17, 45), nil),
            ("remember to call Sara at 5 pm", "call Sara", at(24, 17), nil), ("call Sara at 5 pm", "call Sara", at(24, 17), nil), ("remind me at 5 pm to turn the oven on", "turn the oven on", at(24, 17), nil),
        ] as [(String, String, Date, Reminder.Repeats?)] {
            let got = reminder(said)
            #expect(got?.text == text, "\(said): \(got?.text ?? "nothing")"); #expect(got?.date == date, "\(said): \(String(describing: got?.date))"); #expect(got?.repeats == repeats, "\(said)")
        }
        // A day it can't place is asked about, never guessed.
        for said in ["remind me next month to pay rent", "remind me at the weekend to wash the car", "remind me at 5 actually make it 6 to call Ali"] { #expect(route(said) == .reminder(.unclear(.reminder)), "\(said)") }
    }
    @Test func weekdaysSkipTheWeekend() {
        let r = Reminder(kind: .alarm, text: "", date: at(25, 7), repeats: .weekdays)
        #expect(r.next(after: at(25, 8), calendar: calendar) == at(28, 7))
        #expect(Reminder(kind: .reminder, text: "rent", date: at(1, 9), repeats: .monthly).next(after: at(24, 9), calendar: calendar) == at(1, 9, month: 1, year: 2027))
    }
    @Test func lengths() {
        for (said, seconds) in [("set a timer for a hundred and twenty seconds", 120), ("set a timer for quarter of an hour", 900), ("set a timer for an hour and a quarter", 4_500), ("timer for 1 hour 30", 5_400), ("set a timer for ninety seconds", 90)] {
            #expect(reminder(said)?.date == at(24, 10, 30).addingTimeInterval(Double(seconds)), "\(said)")
        }
        #expect(route("the timer on the microwave is broken") == .think("the timer on the microwave is broken"))
    }
    @Test func morningIsNotEvening() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"), list = ReminderList(file: file)
        try list.add(Reminder(kind: .alarm, text: "", date: at(24, 19)))
        #expect(list.matching(.alarm, about: "7 a.m.", now: at(24, 10), calendar: calendar).isEmpty)
        #expect(list.matching(.alarm, about: "7 p.m.", now: at(24, 10), calendar: calendar).count == 1); #expect(list.matching(.alarm, about: "7", now: at(24, 10), calendar: calendar).count == 1)
    }

    @Test func fillersChangeNothing() {
        #expect(route("um cancel the timer") == .reminder(.cancel(.timer, about: nil))); #expect(route("could you please call Sara") == .contact(.call("Sara")))
        for s in ["no thanks", "okay thank you", "that's it", "good night", "cancel that", "forget it", "never mind"] { #expect(route(s) == .dismiss, "\(s)") }
        if case .answer = route("what time is it right now") {} else { Issue.record("the time went elsewhere") }
    }
    /// Ordinary talk must not call anybody or go online.
    @Test(arguments: ["phone battery is low", "ring size is 7", "dial down the volume", "text books are heavy", "look up at the sky", "Google is a big company", "the news was depressing", "he has a lot of current affairs books", "traffic was terrible today"])
    func onlyTalk(_ s: String) { #expect(route(s) == .think(s), "\(route(s))") }
    @Test func onlyTheQuestionGoesOnline() {
        #expect(route("what's the weather in Paris? Sara is off there on Friday.") == .online("what's the weather in Paris?"))
        #expect(Router.question(in: "Sara was asking me earlier. How far away is the moon? She is only six.") == "How far away is the moon?")
        #expect(Router.mentionsSomeone("what's the weather where Bilal lives", known: ["Bilal"])); #expect(Router.mentionsSomeone("what is Omar's share price", known: []))
        #expect(!Router.mentionsSomeone("What's the weather in Paris?", known: ["Sara"]))
    }
    @Test func yes() {
        #expect(yesOrNo("cancel them all", cancelling: true) == true); #expect(yesOrNo("cancel them all") == false); #expect(yesOrNo("haan ji") == true)
        #expect(yesOrNo("um no") == false); #expect(yesOrNo("thank you") == nil); #expect(yesOrNo("Alden") == nil)
    }
    @Test(arguments: ["talk to ChatGPT", "let me talk to chat GPT voice", "open ChatGPT", "can you switch to ChatGPT please"]) func handsOver(_ s: String) { #expect(route(s) == .handOver); #expect(Router.isPrivate(s)) }
    @Test func theLineOnScreen() {
        #expect(Router.matches("342 steps lead up to the lighthouse", line: "Three hundred and forty two steps lead up to the lighthouse."))
        #expect(!Router.matches("and now the football results from the north", line: "Three hundred and forty two steps lead up to the lighthouse."))
    }
    @Test func saidNaturally() {
        #expect(Spoken.text("It cost £3.5 million, up 5%.") == "It cost 3.5 million pounds, up 5 percent."); #expect(Spoken.text("Only £1 left.").contains("1 pound "))
        #expect(Spoken.sentences("Dr. Khan called about Mr. Ali at the surgery. He will ring back.").count <= 2)
    }
}
