@preconcurrency import AVFoundation
import Core
import Observation
import UIKit

/// The main loop: hear, check whose voice it is, decide, answer, remember.
@MainActor @Observable
final class Assistant {
    static let shared = Assistant()

    enum State: Equatable { case off, preparing(String), listening, thinking, speaking, problem(String) }
    private enum Question { case forget(Set<UUID>), goOnline(String), when(Reminder.Kind, String), cancel(Set<UUID>) }

    private(set) var state = State.off
    private var wanted = false
    private(set) var lastHeard = ""
    private(set) var lastReply = ""
    /// The owner's own words behind the last answer, so details can be checked.
    private(set) var lastSource: Recollection?
    /// Sentences saved so far in the note being dictated, or nil when not taking one.
    private(set) var noteLength: Int?
    private(set) var ignoredVoices = 0
    /// Why it didn't answer when its name was said.
    private(set) var hint: String?
    private(set) var gate = Store.loadGate()
    private(set) var memoryVersion = 0
    private(set) var enrolCount = 0
    private(set) var enrolProblem: String?

    var voiceChoice: VoiceChoice { didSet { defaults.set(voiceChoice.rawValue, forKey: "voice") } }
    /// Learn from what the owner says even when not addressing the assistant.
    var learns: Bool { didSet { defaults.set(learns, forKey: "learns") } }
    /// -1 relaxed, 0 normal, 1 strict.
    var strictness: Int { didSet { defaults.set(strictness, forKey: "strictness") } }
    var allowOnline: Bool { didSet { defaults.set(allowOnline, forKey: "online") } }

    /// Keep listening while speaking, so the owner can cut in.
    var talkOver: Bool { didSet { defaults.set(talkOver, forKey: "talkOver"); if oldValue != talkOver { restartSoon("talking over changed") } } }

    static let enrolTarget = 8

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored let ears = Ears()
    @ObservationIgnored let voice = Voice()
    // Replaced in tests.
    @ObservationIgnored var useMicrophone = true
    @ObservationIgnored var onlineBrain = OnlineBrain()
    @ObservationIgnored var think: (String, [Recollection], [Note]) async -> String = { await Brain().think($0, memories: $1, recent: $2) }
    @ObservationIgnored let reminders = Reminders()
    @ObservationIgnored var reach = Reach()
    @ObservationIgnored private let prints = VoiceprintReader()
    @ObservationIgnored private var memory: Memory?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    /// Speech that began in this stretch needs no name. Timed from when it was said, not when it was dealt with.
    @ObservationIgnored private var followUp = Date.distantPast...Date.distantPast
    @ObservationIgnored private var pressing = false
    @ObservationIgnored private var lastStart = Date.distantPast
    @ObservationIgnored private var quickFailures = 0
    @ObservationIgnored private var lastUnstick = Date.distantPast
    @ObservationIgnored private var question: Question?
    @ObservationIgnored private var questionUntil = Date.distantPast
    @ObservationIgnored private var enrolSamples: [[Float]]?
    @ObservationIgnored private var noteSession: UUID?
    @ObservationIgnored private var starting = false
    /// What is being said, and when the last few things were, so words heard meanwhile can be told apart from it.
    @ObservationIgnored private var saying: String?
    /// When the current words began, if the microphone is open over them.
    @ObservationIgnored private var openSince: Date?
    @ObservationIgnored private var said: [(text: String, span: ClosedRange<Date>)] = []
    @ObservationIgnored private var checkingInterruption = false
    /// Something private asked for by a voice that was probably the owner's, waiting for a few more words.
    @ObservationIgnored private var held: (request: String, named: Bool, samples: [Float], until: Date)?
    @ObservationIgnored private var dueTask: Task<Void, Never>?
    @ObservationIgnored private var recovering = false

    private init() {
        voiceChoice = VoiceChoice(rawValue: UserDefaults.standard.string(forKey: "voice") ?? "") ?? .warm
        learns = UserDefaults.standard.object(forKey: "learns") as? Bool ?? true
        strictness = UserDefaults.standard.integer(forKey: "strictness")
        allowOnline = UserDefaults.standard.object(forKey: "online") as? Bool ?? true
        talkOver = UserDefaults.standard.object(forKey: "talkOver") as? Bool ?? true
        watchForInterruptions()
        ears.overheard = { [weak self] text, samples in self?.overheard(text, samples) }
    }

    var loudness: Float { ears.tap?.loudness ?? 0 }
    var isOn: Bool { wanted }
    var isEnrolling: Bool { enrolSamples != nil }

    // MARK: On and off

    func start() async {
        guard gate != nil || isEnrolling else { return }
        wanted = true
        if !isEnrolling { defaults.set(true, forKey: "on") }
        // Already on its way: whoever asked can rely on it being ready.
        while starting { try? await Task.sleep(for: .milliseconds(50)); if Task.isCancelled { return } }
        guard wanted, state == .off || !ears.isRunning else { return }
        starting = true; defer { starting = false }
        lastStart = .now; pressing = false
        loop?.cancel()
        do {
            if memory == nil { memory = try Memory(file: Store.memoryFile) }
            state = .preparing("Waking up")
            guard await prints.prepare() else { throw Ears.Problem.noVoiceprint }
            guard wanted else { state = .off; return }
            ears.talkOver = talkOver
            let names = Core.Character.expectedPhrases + (memory?.people().map(\.name) ?? [])
            let heard = try await ears.start(names: names, microphone: useMicrophone)
            // Stopped while starting: the microphone must not stay on.
            guard wanted else { await ears.stop(); state = .off; return }
            // After the microphone, because iOS only lets that begin while the app is open and this takes seconds.
            // Without the voice model it can still talk, using an iOS voice.
            if await !voice.prepare() { Store.log("voice model did not load") }
            guard wanted else { await ears.stop(); state = .off; return }
            state = .listening
            Store.log("listening")
            loop?.cancel()
            loop = Task { [weak self] in
                for await sentence in heard { await self?.deal(with: sentence) }
                self?.streamEnded()
            }
            startHeartbeat()
            announcedUpTo = max(announcedUpTo, .now - 60)
            waitForNext()
            Backup.runIfDue()
            // Not waited for: a restart must not be held up by a question on the screen.
            if useMicrophone { Task { await Watchdog.askPermission(); await Reminders.askPermission(); if self.wanted { Watchdog.alive(); Expiry.warn() } } }
        } catch is CancellationError {
            state = .off
        } catch {
            Store.log("start failed: \(error.localizedDescription)")
            state = .problem(error.localizedDescription)
            guard useMicrophone else { return }
            // Keep trying, and don't fail in silence behind a locked screen.
            startHeartbeat()
            if !recovering, UIApplication.shared.applicationState != .active { Watchdog.now("I couldn't start listening. Open me and I'll try again.") }
        }
    }

    func stop() async {
        if noteSession != nil, ears.isRunning {
            // Let the last sentence of an open note arrive first.
            await pressNote()
            let limit = Date.now.addingTimeInterval(2)
            while noteSession != nil, Date.now < limit { try? await Task.sleep(for: .milliseconds(50)) }
        }
        wanted = false
        defaults.set(false, forKey: "on")
        Watchdog.stop()
        enrolSamples = nil; question = nil; hint = nil; held = nil; afterSpeaking = nil
        endNote()
        loop?.cancel(); heartbeat?.cancel(); dueTask?.cancel()
        voice.stop()
        await ears.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .off
        Store.log("stopped by owner")
    }

    /// Dealt with in turn, and on a task of its own, so restarting the microphone can't cut an answer off halfway.
    private func deal(with heard: Heard) async {
        let before = dealing
        let task = Task { await before?.value; await handle(heard) }
        dealing = task
        await task.value
    }
    @ObservationIgnored private var dealing: Task<Void, Never>?

    func hush() { cutOff = true; voice.stop() }

    /// The note button: the same as saying it, and dealt with in the same order as speech.
    func pressNote() async {
        guard !pressing else { return }
        pressing = true
        if await !ears.pressNoteButton() { await handle(Heard(text: "", samples: [], isNoteButton: true)) }
    }
    private func beginNote() -> String {
        noteSession = UUID(); noteLength = 0
        return "Go ahead. I'll keep quiet until you say, end note."
    }
    private func finishNote() async {
        let count = noteLength ?? 0
        endNote()
        await speak(count == 0 ? "Nothing to save, so I've left it." : "Saved, word for word.")
    }

    /// Opening the app picks up where it left off, including after iOS closed it or a call took the microphone.
    func cameToFront() async {
        // Whoever picks the phone up later shouldn't find the last answer on it.
        if lastSpoke < .now - 300, state != .speaking { lastHeard = ""; lastReply = ""; lastSource = nil }
        guard gate != nil, !isEnrolling, defaults.bool(forKey: "on"), !ears.isRunning, state != .speaking else { return }
        await start()
    }

    // MARK: Learning the owner's voice

    func beginEnrolment() async {
        await stop()
        enrolSamples = []; enrolCount = 0; enrolProblem = nil
        await start()
    }

    static let enrolLines = [
        "The kettle always boils faster when nobody is watching it.",
        "I would like my coffee strong and my mornings quiet.",
        "Seven green bicycles leaned against the harbour wall.",
        "Please keep my plans, my numbers and my secrets to yourself.",
        "The train to the coast leaves at a quarter past nine.",
        "Rain is only a problem if you forgot your umbrella.",
        "Three hundred and forty two steps lead up to the lighthouse.",
        "From now on, this is the only voice you answer to.",
    ]

    private func enrol(_ heard: Heard) async {
        // Someone talking nearby must not become the owner.
        guard Router.matches(heard.text, line: Self.enrolLines[min(enrolCount, Self.enrolLines.count - 1)]) else {
            enrolProblem = "That didn't match. Read the sentence above, when nobody else is talking."
            return
        }
        guard heard.samples.count > 24_000, let print = await prints.read(heard.samples) else {
            enrolProblem = "A little longer, please. Read the whole sentence."
            return
        }
        enrolProblem = nil
        enrolSamples?.append(print)
        enrolCount = enrolSamples?.count ?? 0
        guard let samples = enrolSamples, samples.count >= Self.enrolTarget else { return }
        do {
            let new = try VoiceGate(samples: samples)
            try Store.save(new)
            gate = new
            enrolSamples = nil
            defaults.set(true, forKey: "on")
            await speak("Good. I know your voice now, and I'll ignore everyone else's. I'm \(Core.Character.name).")
        } catch {
            enrolSamples = []; enrolCount = 0
            enrolProblem = "Those samples didn't sound alike. Let's try again somewhere quieter."
        }
    }

    // MARK: Hearing

    func handle(_ heard: Heard) async {
        if heard.isNoteButton {
            pressing = false
            if noteSession == nil { await speak(beginNote()) } else { await finishNote() }
            return
        }
        if isEnrolling { return await enrol(heard) }
        let print = await prints.read(heard.samples), seconds = Double(heard.samples.count) / 16_000
        guard wanted, let gate = gate?.adjusted(by: Float(strictness) * 0.07) else { return }
        var sure = print.map { gate.certainty($0, seconds: seconds) } ?? .other
        // Numbers only, for tuning the voice check. The words are never logged.
        Store.log(String(format: "voice %.1fs score %.2f mark %.2f %@", seconds, print.map(gate.score) ?? -1, gate.threshold, "\(sure)"))
        // Heard while it was talking: its own voice coming back, or someone speaking over it.
        let over = saying != nil && openSince.map { heard.began >= $0 } ?? false ? saying : said.last { $0.span.contains(heard.began) }?.text
        // "Alden, it's only me" is also what it has just asked for, so that one isn't taken for an echo.
        let confirming = held != nil && WakePhrase.command(in: heard.text).map(Router.saysItsMe) == true
        if let over, sure == .other || (!confirming && Interruption.isEcho(heard.text, of: over)) { return }
        if sure == .owner, seconds >= 2 { doubts = 0; lockedUntil = .distantPast }
        if let held {
            self.held = nil
            if Date.now < held.until, confirming {
                // Both recordings are judged together, however sure the second one sounds.
                if sure != .other, let both = await prints.read(held.samples + heard.samples), gate.isOwnerTogether(both) {
                    hint = nil; doubts = 0
                    return await respond(to: held.request, named: held.named)
                }
                doubts += 1
                if doubts >= 3 { doubts = 0; lockedUntil = .now + 600 }
                return await speak("I still can't tell. Ask me again, a little closer to the phone.")
            }
            if Date.now < held.until, sure != .other, Router.saysItsMe(heard.text) {
                self.held = held
                return await speak("With my name, please: \(Core.Character.name), it's only me.")
            }
        }
        if sure == .owner, over == nil, let print { learnVoice(print, seconds) }
        let isOwner = sure != .other
        let takingNote = noteSession != nil
        let steps = Listener.plan(heard.text, inConversation: followUp.contains(heard.began), takingNote: takingNote)
        // In a note, whoever is clearly someone else is dropped, but a mumbled or very short sentence is kept.
        // Otherwise anyone but the owner, or too short to tell, is dropped here, words and sound.
        guard isOwner || (takingNote && over == nil && print.map { gate.mayBeOwner($0, seconds: seconds) } ?? true) else {
            ignoredVoices += 1
            let addressed = steps.contains { if case .request(_, true) = $0 { true } else { false } }
            if addressed { hint = print == nil ? "That was too short for me to be sure it was you." : "I heard my name, but it didn't sound like you." }
            return
        }
        hint = nil
        for step in steps {
            guard wanted else { return }
            switch step {
            case .endNote: await finishNote()
            case .line(let text): if takingNote || (over == nil && sure == .owner) { await keep(text) }
            case .request(let request, let named):
                guard isOwner else { hint = "I heard my name, but it didn't sound like you."; continue }
                // Talking over it takes the name, so a passing remark isn't taken for an answer.
                guard over == nil || named else { continue }
                // Several sentences share one score, so somebody else's could ride in on the owner's.
                if sure == .owner, needsCertainty(request), Listener.sentences(heard.text).count > 1, await !isOneVoice(heard.samples, gate) { sure = .probably }
                if sure == .probably, needsCertainty(request) {
                    guard lockedUntil < .now else {
                        await speak("I've had a few tries that didn't sound like you, so I'm keeping private things to myself for a few minutes. You can still use the screen.")
                        continue
                    }
                    held = (request, named, heard.samples, .now + 25)
                    await speak("I'm not quite sure that's you. Say: \(Core.Character.name), it's only me.")
                    continue
                }
                await respond(to: request, named: named)
            }
        }
    }

    /// Whether the start and the end of a stretch of speech both sound like the owner.
    private func isOneVoice(_ samples: [Float], _ gate: VoiceGate) async -> Bool {
        let half = samples.count / 2
        for part in [samples[..<half], samples[half...]] {
            guard let print = await prints.read(Array(part)), gate.certainty(print, seconds: Double(half) / 16_000) != .other else { return false }
        }
        return true
    }
    /// Failed tries at "it's only me", and until when only a clear voice will do.
    @ObservationIgnored private var doubts = 0
    @ObservationIgnored private var lockedUntil = Date.distantPast
    @ObservationIgnored private var lastSpoke = Date.distantPast

    /// A request typed, or passed on by Siri or a shortcut, on an unlocked phone.
    func typed(_ request: String) async -> String {
        openMemory()
        let reply = await answer(request, named: true), action = afterSpeaking
        afterSpeaking = nil
        if let action { await action() }
        return reply ?? "As you wish."
    }

    private func needsCertainty(_ request: String) -> Bool {
        if Router.route(request) == .dismiss { return false }
        if let question, Date.now < questionUntil {
            // "When should I remind you?" "At five." gives nothing away.
            if case .when(let kind, let text) = question, ReminderRequest.complete(kind, text: text, with: request) != nil { return false }
            return true
        }
        return Router.isPrivate(request)
    }

    /// Words arriving while it speaks. Its name or "stop", in a voice that could be the owner's, and it stops talking.
    private func overheard(_ text: String, _ samples: [Float]) {
        guard let saying, !checkingInterruption, Interruption.isMeant(text, whileSaying: saying) else { return }
        checkingInterruption = true
        Task {
            defer { checkingInterruption = false }
            guard let gate, let print = await prints.read(samples), gate.couldBeOwner(print), self.saying == saying else { return }
            Store.log("interrupted")
            hush()
        }
    }

    /// Keeps the voiceprint in step with how the owner really sounds, day to day.
    private func learnVoice(_ print: [Float], _ seconds: Double) {
        guard var new = gate, new.learn(print, seconds: seconds) else { return }
        gate = new
        if lastVoiceSave < .now - 300 { lastVoiceSave = .now; try? Store.save(new) }
    }
    @ObservationIgnored private var lastVoiceSave = Date.distantPast

    private func keep(_ text: String) async {
        guard let noteSession else {
            if learns, text.split(separator: " ").count >= 4 { remember(.init(kind: .heard, text: text)) }
            return
        }
        if remember(.init(kind: .note, text: text, session: noteSession)) { noteLength = (noteLength ?? 0) + 1 } else {
            endNote()
            await speak("I've had to stop. I couldn't save that last part; the phone may be out of space.")
        }
    }

    private func respond(to request: String, named: Bool) async {
        lastHeard = request
        lastSource = nil
        state = .thinking
        afterSpeaking = nil
        cutOff = false
        let reply = await answer(request, named: named)
        guard wanted else { return }
        let action = afterSpeaking
        afterSpeaking = nil
        if let reply { await speak(reply) } else { state = .listening }
        // "Alden, stop" during "Calling Sara" means don't call.
        if let action, wanted, !cutOff { await action() }
    }

    /// Set by an answer that needs doing once it's been said, such as opening a call.
    @ObservationIgnored private var afterSpeaking: (() async -> Void)?
    @ObservationIgnored private var cutOff = false

    private func endNote() { noteSession = nil; noteLength = nil }

    private func answer(_ request: String, named: Bool) async -> String? {
        if let question, Date.now < questionUntil {
            self.question = nil
            if case .when(let kind, let text) = question {
                if Router.route(request) == .dismiss { return "As you wish." }
                if let done = ReminderRequest.complete(kind, text: text, with: request) { return await answer(done) }
            }
            let agreed = if case .forget = question { yesOrNo(request, forgetting: true) } else if case .cancel = question { yesOrNo(request, cancelling: true) } else { yesOrNo(request) }
            switch (question, agreed) {
            case (.forget(let ids), true?):
                do { try memory?.remove(ids: ids); memoryVersion += 1; Backup.runIfDue(now: true); return "Forgotten." } catch { return "I couldn't erase that. Try from the memory screen." }
            case (.goOnline(let q), true?): return await online(q)
            case (.cancel(let ids), true?):
                do { try reminders.cancel(ids); waitForNext(); return "Cancelled." } catch { return "I couldn't cancel those." }
            case (.when, true?): break
            case (_, false?): return "As you wish."
            case (_, nil): break  // they moved on, so treat it as a new request
            }
        }

        question = nil
        questionUntil = .now + 45
        switch Router.route(request) {
        case .greet: return ["Yes?", "I'm here.", "Go ahead."].randomElement()
        case .dismiss: followUp = .distantPast ... .distantPast; return nil
        case .answer(let text): return text
        case .remember(let text):
            return remember(.init(kind: .fact, text: text)) ? "Noted." : "I couldn't save that. The phone may be out of space."
        case .forget(let text):
            guard UIApplication.shared.isProtectedDataAvailable else { return "Unlock your phone first, then ask me again." }
            let found = memory?.about(text) ?? []
            guard let first = found.first else { return "I have nothing about that." }
            question = .forget(Set(found.map(\.id)))
            return found.count == 1 ? "You told me: \(first.text). To forget it, say: yes, go ahead." : "I have \(found.count) memories about that: \(found.prefix(3).map(\.text).joined(separator: "; "))\(found.count > 3 ? "; and \(found.count - 3) more" : ""). To forget them all, say: yes, go ahead."
        case .reminder(let r): return await answer(r)
        case .contact(let c):
            let plan = await reach.plan(c, people: memory?.people() ?? [])
            afterSpeaking = plan.action
            return plan.reply
        case .handOver:
            let plan = await reach.handOver()
            afterSpeaking = plan.action
            return plan.reply
        case .startNote:
            return beginNote()
        case .endNote: return "I'm not taking a note at the moment."
        case .readNote:
            guard let last = memory?.dictated().first else { return "You haven't dictated a note yet." }
            lastSource = last
            return last.text
        case .people:
            let people = memory?.people().prefix(5) ?? []
            guard !people.isEmpty else { return "You haven't introduced me to anyone yet." }
            return "I know of " + people.map { p in p.relation.map { "\(p.name), your \($0)" } ?? p.name }.formatted(.list(type: .and)) + "."
        case .online(let q):
            // Without the name it may not have been meant for the assistant, so check before anything leaves the phone.
            // The same goes for a question with somebody's name in it.
            let personal = Router.mentionsSomeone(q, known: memory?.people().map(\.name) ?? [])
            guard (named && !personal) || Router.namesTheInternet(request) || !allowOnline || Keychain.claudeKey == nil else { return askToGoOnline(q) }
            return await online(q)
        case .think(let q):
            let found = memory?.recall(q, related: Thesaurus.related(to: q)) ?? []
            let reply = await think(q, found, memory?.notes.filter { $0.kind == .talk }.suffix(4) ?? [])
            guard !Core.Character.wantsOnline(reply) else {
                guard allowOnline, Keychain.claudeKey != nil else { return "That's beyond what I can work out offline." }
                return askToGoOnline(Router.question(in: q))
            }
            lastSource = found.first
            remember(.init(kind: .talk, text: q, reply: reply))
            return reply
        }
    }

    private func answer(_ request: ReminderRequest) async -> String {
        switch request {
        case .set(let kind, let text, let date, let repeats):
            defer { waitForNext() }
            return await reminders.set(kind, text, date, repeats)
        case .needsTime(let kind, let text):
            question = .when(kind, text)
            return kind == .timer ? "For how long?" : kind == .alarm ? "For what time?" : "When should I remind you?"
        case .list(let kind): return reminders.list.summary(kind)
        case .stop(let kind):
            if reminders.silence() || reminders.list.justWentOff(kind) { return "Stopped." }
            // Never quietly cancels tomorrow's alarm instead.
            return "Nothing is ringing. To cancel one, say: cancel the \(kind.rawValue)."
        case .unclear(let kind):
            return "I can't work with that day. Ask me again with \(kind == .alarm ? "a time" : "a day and a time"), such as tomorrow at nine."
        case .cancel(let kind, let about):
            let found = reminders.list.matching(kind, about: about), word = kind?.rawValue ?? "reminder"
            guard let first = found.first else { return "I have no \(word) like that." }
            guard found.count == 1 else {
                question = .cancel(Set(found.map(\.id)))
                return "That's \(found.count) \(word)s. To cancel them all, say: yes, go ahead."
            }
            if let again = first.repeats {
                question = .cancel([first.id])
                return "That one repeats \(again.name). To cancel it for good, say: yes, go ahead."
            }
            do { try reminders.cancel([first.id]) } catch { return "I couldn't cancel that." }
            waitForNext()
            return "Cancelled\(first.text.isEmpty ? "" : ": \(first.text)")."
        }
    }

    /// Says the next reminder aloud when it's due, if it's listening then. iOS shows it either way.
    private func waitForNext() {
        dueTask?.cancel()
        let from = max(announcedUpTo, .now - 120)
        guard let first = reminders.list.coming(now: from).first, let due = first.next(after: from) else { return }
        dueTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)), clock: .continuous)
            // Not over a conversation, and never into an open note.
            while !Task.isCancelled, let self, self.wanted, !self.canAnnounce, Date.now < due + 60 { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled, let self, self.wanted else { return }
            // Everything due at that moment, not only the first.
            let all = self.reminders.list.coming(now: from).filter { $0.next(after: from).map { $0 <= due + 1 } ?? false }
            self.announcedUpTo = due + 1
            // On its own, so setting another reminder meanwhile can't cut it short.
            if self.canAnnounce, !all.isEmpty { Task { await self.speak(all.map(\.announcement).joined(separator: " ")) } }
            self.waitForNext()
        }
    }
    private var canAnnounce: Bool { state == .listening && noteSession == nil && !followUp.contains(.now) }
    @ObservationIgnored private var announcedUpTo = Date.now
    func cancelReminder(_ id: UUID) { try? reminders.cancel([id]); memoryVersion += 1; waitForNext() }
    func comingReminders() -> [Reminder] { _ = memoryVersion; return reminders.list.coming() }

    private func askToGoOnline(_ q: String) -> String {
        question = .goOnline(q)
        return "I'd need to go online for that, and would send only this: \(q)\(q.hasSuffix("?") ? "" : ".") If that's all right, say: yes, go ahead."
    }

    private func online(_ q: String) async -> String {
        guard allowOnline else { return "That needs the internet, and you've told me to stay offline." }
        guard let key = Keychain.claudeKey else { return "That needs the internet. Add a Claude key in Settings and I'll ask." }
        do {
            let reply = try await onlineBrain.ask(q, key: key)
            remember(.init(kind: .talk, text: q, reply: reply))
            return reply
        } catch { return OnlineBrain.explain(error) }
    }

    func speak(_ text: String) async {
        // One thing at a time: a reminder may come due while something else is being said.
        let was = wanted
        while saying != nil { try? await Task.sleep(for: .milliseconds(50)) }
        // Stopped while waiting its turn.
        if was, !wanted { return }
        lastReply = text
        state = .speaking
        saying = text
        let began = Date.now, open = !isEnrolling && gate != nil && ears.hearsOverItself
        openSince = open ? began : nil
        if open { ears.overhears = true } else { ears.setMuted(true) }
        await voice.say(text, as: voiceChoice)
        try? await Task.sleep(for: .milliseconds(250))
        if open { ears.overhears = false } else { ears.setMuted(false) }
        if open { said = said.suffix(3) + [(text, began ... .now)] }
        saying = nil
        lastSpoke = .now
        followUp = .now ... .now + (question == nil ? 8 : 20)
        guard wanted else { return }
        state = .listening
        if !ears.isRunning { restartSoon("microphone stopped while speaking") }
    }

    // MARK: Memory

    @discardableResult private func remember(_ note: Note) -> Bool {
        do { try memory?.add(note); memoryVersion += 1; return memory != nil } catch { Store.log("memory: \(error.localizedDescription)"); return false }
    }
    func openMemory() { if memory == nil { memory = try? Memory(file: Store.memoryFile); memoryVersion += 1 } }
    func notes(matching text: String) -> [Note] {
        _ = memoryVersion
        guard let memory else { return [] }
        return text.isEmpty ? Array(memory.notes.suffix(300).filter { $0.kind != .note }.reversed()) : memory.search(text, limit: 100)
    }
    func dictated() -> [Recollection] { _ = memoryVersion; return memory?.dictated() ?? [] }
    func people() -> [Person] { _ = memoryVersion; return memory?.people() ?? [] }
    func restore(from file: URL) throws -> Int {
        openMemory()
        let open = file.startAccessingSecurityScopedResource()
        defer { if open { file.stopAccessingSecurityScopedResource() } }
        guard let memory else { throw CocoaError(.fileReadUnknown) }
        let added = try memory.restore(Backup.read(file))
        memoryVersion += 1
        return added
    }
    func forget(_ ids: Set<UUID>) { try? memory?.remove(ids: ids); memoryVersion += 1; Backup.runIfDue(now: true) }
    func forgetEverything() { try? memory?.removeAll(); memoryVersion += 1; Backup.runIfDue(now: true) }
    /// Starts daily backups in a folder, first bringing back anything already saved there.
    func backUp(to folder: URL) async throws -> Int {
        openMemory()
        var added = 0
        // It may have to come down from iCloud first.
        if let old = try await Task.detached(operation: { try Backup.choose(folder) }).value, !old.isEmpty {
            guard let memory else { Backup.forget(); throw CocoaError(.fileReadUnknown) }
            do { added = try memory.restore(old) } catch { Backup.forget(); throw error }
            memoryVersion += 1
        }
        Backup.runIfDue(now: true)
        return added
    }

    // MARK: Staying alive

    private func startHeartbeat() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let place = UIApplication.shared.applicationState == .active ? "front" : "background"
                Store.log("alive \(place) engine=\(self.ears.isRunning) battery=\(Int(UIDevice.current.batteryLevel * 100))%")
                Backup.runIfDue()
                if self.ears.isDeaf, self.state != .speaking { await self.restart("no sound arriving") }
                let stuck = self.ears.seemsStuck && self.lastUnstick < .now - 600 && self.state == .listening
                if self.ears.isRunning, self.useMicrophone, !stuck { Watchdog.alive() }
                if stuck {
                    self.lastUnstick = .now
                    Store.log("no words for a while")
                    if await !self.ears.renew(replay: false) { await self.restart("recogniser stuck") }
                }
                if self.wanted, !self.ears.isRunning, self.state != .speaking { await self.restart("engine had stopped") }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func streamEnded() { if wanted, !Task.isCancelled { restartSoon("recogniser ended") } }

    /// Restarts from a fresh task: a restart cancels the listening loop, so the loop must not run it itself.
    private func restartSoon(_ why: String) { Task { await restart(why) } }

    /// After a call. iOS often refuses the microphone for the first few seconds, and may close the app soon after,
    /// so this asks for a little time, tries several times, and says so at once if it can't.
    private func recover() async {
        guard wanted, !recovering else { return }
        recovering = true
        defer { recovering = false }
        var time = UIBackgroundTaskIdentifier.invalid
        time = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(time); time = .invalid }
        defer { if time != .invalid { UIApplication.shared.endBackgroundTask(time) } }
        defer { ears.alone = false }
        for (i, wait) in [0.3, 1, 2, 3, 5, 6].enumerated() {
            try? await Task.sleep(for: .seconds(wait))
            guard wanted else { return }
            quickFailures = 0
            // iOS is stricter about a shared microphone from the background, so the last tries ask for it alone.
            ears.alone = i >= 4
            await restart("call or other sound ended")
            if ears.isRunning { return }
        }
        if wanted, UIApplication.shared.applicationState != .active { Watchdog.now("A call or another app took the microphone, and iOS won't give it back until you open me.") }
    }

    private func restart(_ why: String) async {
        guard wanted, !starting else { return }
        Store.log("restarting: \(why)")
        // Something that keeps failing straight away is tried less and less often, up to once a minute.
        quickFailures = lastStart > .now - 20 ? quickFailures + 1 : 0
        if quickFailures > 1 {
            let asked = lastStart
            try? await Task.sleep(for: .seconds(min(60, 1 << min(quickFailures, 6))))
            // Something else may have brought it back meanwhile.
            if lastStart != asked, ears.isRunning, !ears.isDeaf { return }
        }
        loop?.cancel()
        await ears.stop()
        // Stop may have been pressed meanwhile, and starting again would turn the microphone back on.
        guard wanted, !starting else { return }
        await start()
    }

    private func watchForInterruptions() {
        let center = NotificationCenter.default
        Task { [weak self] in
            for await note in center.notifications(named: AVAudioSession.interruptionNotification).map({ $0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt }) {
                if note == AVAudioSession.InterruptionType.ended.rawValue { await self?.recover() } else { Store.log("microphone taken"); self?.voice.stop() }
            }
        }
        Task { [weak self] in
            for await _ in center.notifications(named: AVAudioSession.mediaServicesWereResetNotification).map({ _ in () }) {
                self?.voice.rebuild()
                await self?.restart("iOS reset its audio")
            }
        }
        Task { [weak self] in
            for await _ in center.notifications(named: .AVAudioEngineConfigurationChange).map({ _ in () }) {
                try? await Task.sleep(for: .milliseconds(500))
                if let self, self.wanted, !self.ears.isRunning, self.state != .speaking { await self.restart("microphone changed") }
            }
        }
    }
}

#if DEBUG
/// Fixed moments for screenshots.
extension Assistant {
    func show(_ scene: String) {
        memory = try? Memory(file: Store.folder.appending(path: "demo-\(UUID()).jsonl"))
        let s = UUID(), day = Date.now.addingTimeInterval(-86_400)
        for (i, t) in ["Right, so I finally got hold of the plumber.", "He said it'll be £485 and he can come on the ninth of January, but only before eleven.",
            "The tile shop wants a deposit of £200."].enumerated() { try? memory?.add(Note(kind: .note, text: t, session: s, date: day.addingTimeInterval(Double(i) * 6))) }
        try? memory?.add(Note(kind: .fact, text: "My sister Sara likes her coffee black"))
        try? memory?.add(Note(kind: .talk, text: "What did the plumber quote me?", reply: "£485, and he can come on the ninth of January before eleven."))
        if reminders.list.coming().isEmpty {
            try? reminders.list.add(Reminder(kind: .reminder, text: "call the plumber", date: .now.addingTimeInterval(86_400)))
            try? reminders.list.add(Reminder(kind: .alarm, text: "", date: .now.addingTimeInterval(40_000), repeats: .daily))
        }
        memoryVersion += 1
        gate = scene.hasPrefix("enrol") ? nil : try? VoiceGate(samples: Array(repeating: [1, 2, 3], count: 4))
        wanted = !["off", "enrol"].contains(scene)
        state = wanted ? .listening : .off
        switch scene {
        case "answer":
            state = .speaking
            lastHeard = "What did the plumber quote me?"
            lastReply = "£485, and he can come on the ninth of January, but only before eleven."
            lastSource = memory?.dictated().first
        case "note": noteLength = 14
        case "hint": hint = "I heard my name, but it didn't sound like you."
        case "problem": state = .problem(Ears.Problem.noMicrophone.localizedDescription)
        case "preparing": state = .preparing("Waking up")
        case "enrol2": enrolSamples = []; enrolCount = 3; enrolProblem = "A little longer, please. Read the whole sentence."
        default: break
        }
    }
}
#endif
