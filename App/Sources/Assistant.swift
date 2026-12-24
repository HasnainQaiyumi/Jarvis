@preconcurrency import AVFoundation
import Core
import Observation
import UIKit

/// The main loop: hear, check whose voice it is, decide, answer, remember.
@MainActor @Observable
final class Assistant {
    static let shared = Assistant()

    enum State: Equatable { case off, preparing(String), listening, thinking, speaking, problem(String) }
    private enum Question { case forget(Set<UUID>), goOnline(String) }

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

    static let enrolTarget = 8

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored let ears = Ears()
    @ObservationIgnored let voice = Voice()
    // Replaced in tests.
    @ObservationIgnored var useMicrophone = true
    @ObservationIgnored var onlineBrain = OnlineBrain()
    @ObservationIgnored var think: (String, [Recollection], [Note]) async -> String = { await Brain().think($0, memories: $1, recent: $2) }
    @ObservationIgnored private let prints = VoiceprintReader()
    @ObservationIgnored private var memory: Memory?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var followUpUntil = Date.distantPast
    @ObservationIgnored private var question: Question?
    @ObservationIgnored private var questionUntil = Date.distantPast
    @ObservationIgnored private var enrolSamples: [[Float]]?
    @ObservationIgnored private var noteSession: UUID?
    @ObservationIgnored private var starting = false

    private init() {
        voiceChoice = VoiceChoice(rawValue: UserDefaults.standard.string(forKey: "voice") ?? "") ?? .warm
        learns = UserDefaults.standard.object(forKey: "learns") as? Bool ?? true
        strictness = UserDefaults.standard.integer(forKey: "strictness")
        allowOnline = UserDefaults.standard.object(forKey: "online") as? Bool ?? true
        watchForInterruptions()
    }

    var loudness: Float { ears.tap?.loudness ?? 0 }
    var isOn: Bool { wanted }
    var isEnrolling: Bool { enrolSamples != nil }

    // MARK: On and off

    func start() async {
        guard gate != nil || isEnrolling else { return }
        wanted = true
        if !isEnrolling { defaults.set(true, forKey: "on") }
        guard !starting, state == .off || !ears.isRunning else { return }
        starting = true; defer { starting = false }
        do {
            if memory == nil { memory = try Memory(file: Store.memoryFile) }
            state = .preparing("Waking up")
            guard await prints.prepare() else { throw Ears.Problem.noVoiceprint }
            // Without the voice model it can still talk, using an iOS voice.
            if await !voice.prepare() { Store.log("voice model did not load") }
            guard wanted else { state = .off; return }
            let names = Core.Character.expectedPhrases + (memory?.people().map(\.name) ?? [])
            let heard = try await ears.start(names: names, microphone: useMicrophone)
            // Stopped while starting: the microphone must not stay on.
            guard wanted else { await ears.stop(); state = .off; return }
            state = .listening
            Store.log("listening")
            loop?.cancel()
            loop = Task { [weak self] in
                for await sentence in heard { await self?.handle(sentence) }
                self?.streamEnded()
            }
            startHeartbeat()
            if useMicrophone { await Watchdog.askPermission(); Watchdog.alive() }
        } catch {
            Store.log("start failed: \(error.localizedDescription)")
            state = .problem(error.localizedDescription)
        }
    }

    func stop() async {
        wanted = false
        defaults.set(false, forKey: "on")
        Watchdog.stop()
        enrolSamples = nil; question = nil; hint = nil
        endNote()
        loop?.cancel(); heartbeat?.cancel()
        voice.stop()
        await ears.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .off
        Store.log("stopped by owner")
    }

    func hush() { voice.stop() }

    /// The note button: the same as saying it.
    func toggleNote() async {
        if noteSession == nil { await speak(beginNote()) } else { await finishNote() }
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
        guard gate != nil, !isEnrolling, defaults.bool(forKey: "on"), !ears.isRunning, state != .speaking else { return }
        await start()
    }

    // MARK: Learning the owner's voice

    func beginEnrolment() async {
        await stop()
        enrolSamples = []; enrolCount = 0; enrolProblem = nil
        await start()
    }

    private func enrol(_ heard: Heard) async {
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
            await speak("Good. I know your voice now, and I'll ignore everyone else's. I'm \(Core.Character.name).")
        } catch {
            enrolSamples = []; enrolCount = 0
            enrolProblem = "Those samples didn't sound alike. Let's try again somewhere quieter."
        }
    }

    // MARK: Hearing

    func handle(_ heard: Heard) async {
        if isEnrolling { return await enrol(heard) }
        guard let gate = gate?.adjusted(by: Float(strictness) * 0.07) else { return }
        let print = await prints.read(heard.samples), seconds = Double(heard.samples.count) / 16_000
        if let noteSession {
            // Whoever is clearly someone else is dropped; a mumbled or very short sentence is kept.
            if let print, !gate.mayBeOwner(print, seconds: seconds) { ignoredVoices += 1; return }
            let command = WakePhrase.command(in: heard.text)
            if Router.isEndOfNote(heard.text) || command.map(Router.endsNoteWhenNamed) == true {
                return await finishNote()
            }
            if command == nil {
                if remember(.init(kind: .note, text: heard.text, session: noteSession)) { noteLength = (noteLength ?? 0) + 1 } else {
                    endNote()
                    await speak("I've had to stop. I couldn't save that last part; the phone may be out of space.")
                }
                return
            }
        }
        guard let print, gate.isOwner(print, seconds: seconds) else {
            // Someone else, or too short to tell. The words and the sound are dropped here.
            ignoredVoices += 1
            if WakePhrase.command(in: heard.text) != nil {
                hint = print == nil ? "That was too short for me to be sure it was you." : "I heard my name, but it didn't sound like you."
            }
            return
        }
        hint = nil
        let inConversation = Date.now < followUpUntil
        guard let request = WakePhrase.command(in: heard.text) ?? (inConversation ? heard.text : nil) else {
            if learns, heard.text.split(separator: " ").count >= 4 { remember(.init(kind: .heard, text: heard.text)) }
            return
        }
        lastHeard = request
        lastSource = nil
        state = .thinking
        let reply = await answer(request)
        guard wanted else { return }
        if let reply { await speak(reply) } else { state = .listening }
    }

    private func endNote() { noteSession = nil; noteLength = nil }

    private func answer(_ request: String) async -> String? {
        if let question, Date.now < questionUntil {
            self.question = nil
            switch (question, yesOrNo(request)) {
            case (.forget(let ids), true?):
                do { try memory?.remove(ids: ids); memoryVersion += 1; return "Forgotten." } catch { return "I couldn't erase that. Try from the memory screen." }
            case (.goOnline(let q), true?): return await online(q)
            case (_, false?): return "As you wish."
            case (_, nil): break  // they moved on, so treat it as a new request
            }
        }

        question = nil
        questionUntil = .now + 45
        switch Router.route(request) {
        case .greet: return ["Yes?", "I'm here.", "Go ahead."].randomElement()
        case .dismiss: followUpUntil = .distantPast; return nil
        case .answer(let text): return text
        case .remember(let text):
            return remember(.init(kind: .fact, text: text)) ? "Noted." : "I couldn't save that. The phone may be out of space."
        case .forget(let text):
            let found = memory?.search(text, limit: 5) ?? []
            guard let first = found.first else { return "I have nothing about that." }
            question = .forget(Set(found.map(\.id)))
            return found.count == 1 ? "You told me: \(first.text). To forget it, say: yes, go ahead." : "I have \(found.count) memories about that, including: \(first.text). To forget them all, say: yes, go ahead."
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
        case .online(let q): return await online(q)
        case .think(let q):
            let found = memory?.recall(q, related: Thesaurus.related(to: q)) ?? []
            let reply = await think(q, found, memory?.notes.filter { $0.kind == .talk }.suffix(4) ?? [])
            guard !Core.Character.wantsOnline(reply) else {
                guard allowOnline, Keychain.claudeKey != nil else { return "That's beyond what I can work out offline." }
                question = .goOnline(q)
                return "I'd need to go online for that. Only your question would be sent. If that's all right, say: yes, go ahead."
            }
            lastSource = found.first
            remember(.init(kind: .talk, text: q, reply: reply))
            return reply
        }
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
        lastReply = text
        state = .speaking
        ears.tap?.setMuted(true)
        await voice.say(text, as: voiceChoice)
        try? await Task.sleep(for: .milliseconds(250))
        ears.tap?.setMuted(false)
        followUpUntil = .now + 12
        guard wanted else { return }
        state = .listening
        if !ears.isRunning { restartSoon("microphone stopped while speaking") }
    }

    // MARK: Memory

    @discardableResult private func remember(_ note: Note) -> Bool {
        do { try memory?.add(note); memoryVersion += 1; return memory != nil } catch { Store.log("memory: \(error.localizedDescription)"); return false }
    }
    func openMemory() { if memory == nil { memory = try? Memory(file: Store.memoryFile) } }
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
        let added = try memory.restore(Data(contentsOf: file))
        memoryVersion += 1
        return added
    }
    func forget(_ ids: Set<UUID>) { try? memory?.remove(ids: ids); memoryVersion += 1 }
    func forgetEverything() { try? memory?.removeAll(); memoryVersion += 1 }

    // MARK: Staying alive

    private func startHeartbeat() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let place = UIApplication.shared.applicationState == .active ? "front" : "background"
                Store.log("alive \(place) engine=\(self.ears.isRunning) battery=\(Int(UIDevice.current.batteryLevel * 100))%")
                if self.ears.isRunning, self.useMicrophone { Watchdog.alive() }
                if self.wanted, !self.ears.isRunning, self.state != .speaking { await self.restart("engine had stopped") }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func streamEnded() { if wanted, !Task.isCancelled { restartSoon("recogniser ended") } }

    /// Restarts from a fresh task: a restart cancels the listening loop, so the loop must not run it itself.
    private func restartSoon(_ why: String) { Task { await restart(why) } }

    private func restart(_ why: String) async {
        guard wanted, !starting else { return }
        Store.log("restarting: \(why)")
        loop?.cancel()
        await ears.stop()
        await start()
    }

    private func watchForInterruptions() {
        let center = NotificationCenter.default
        Task { [weak self] in
            for await note in center.notifications(named: AVAudioSession.interruptionNotification).map({ $0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt }) {
                if note == AVAudioSession.InterruptionType.ended.rawValue { await self?.restart("call or other sound ended") } else { Store.log("interrupted") }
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
