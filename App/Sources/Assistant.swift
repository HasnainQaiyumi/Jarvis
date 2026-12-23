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
    private(set) var lastHeard = ""
    private(set) var lastReply = ""
    private(set) var ignoredVoices = 0
    private(set) var gate = Store.loadGate()
    private(set) var memoryVersion = 0
    private(set) var enrolCount = 0
    private(set) var enrolProblem: String?

    var voiceChoice: VoiceChoice { didSet { defaults.set(voiceChoice.rawValue, forKey: "voice") } }
    /// Learn from what the owner says even when not addressing the assistant.
    var learns: Bool { didSet { defaults.set(learns, forKey: "learns") } }
    var allowOnline: Bool { didSet { defaults.set(allowOnline, forKey: "online") } }

    static let enrolTarget = 8

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let ears = Ears()
    @ObservationIgnored private let voice = Voice()
    @ObservationIgnored private let prints = VoiceprintReader()
    @ObservationIgnored private var memory: Memory?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var followUpUntil = Date.distantPast
    @ObservationIgnored private var question: Question?
    @ObservationIgnored private var enrolSamples: [[Float]]?
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var starting = false

    private init() {
        voiceChoice = VoiceChoice(rawValue: UserDefaults.standard.string(forKey: "voice") ?? "") ?? .warm
        learns = UserDefaults.standard.object(forKey: "learns") as? Bool ?? true
        allowOnline = UserDefaults.standard.object(forKey: "online") as? Bool ?? true
        watchForInterruptions()
    }

    var loudness: Float { ears.tap?.loudness ?? 0 }
    var isOn: Bool { wanted }
    var isEnrolling: Bool { enrolSamples != nil }

    // MARK: On and off

    func start() async {
        guard gate != nil || isEnrolling, !starting else { return }
        guard state == .off || !ears.isRunning else { return }
        starting = true; defer { starting = false }
        wanted = true
        do {
            if memory == nil { memory = try Memory(file: Store.memoryFile) }
            state = .preparing("Getting my hearing ready")
            try await prints.prepare()
            state = .preparing("Finding my voice")
            // Without the voice model it can still talk, using an iOS voice.
            do { try await voice.prepare() } catch { Store.log("voice model: \(error.localizedDescription)") }
            guard wanted else { state = .off; return }
            let names = [Core.Character.name] + (memory?.people().map(\.name) ?? [])
            let heard = try await ears.start(names: names)
            state = .listening
            Store.log("listening")
            loop?.cancel()
            loop = Task { [weak self] in
                for await sentence in heard { await self?.handle(sentence) }
                self?.streamEnded()
            }
            startHeartbeat()
        } catch {
            Store.log("start failed: \(error.localizedDescription)")
            state = .problem(error.localizedDescription)
        }
    }

    func stop() async {
        wanted = false
        enrolSamples = nil
        loop?.cancel(); heartbeat?.cancel()
        voice.stop()
        await ears.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .off
        Store.log("stopped by owner")
    }

    func hush() { voice.stop() }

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

    private func handle(_ heard: Heard) async {
        if isEnrolling { return await enrol(heard) }
        guard let gate, let print = await prints.read(heard.samples), gate.isOwner(print) else {
            // Someone else, or too short to tell. The words and the sound are dropped here.
            ignoredVoices += 1
            return
        }
        let inConversation = Date.now < followUpUntil
        guard let request = WakePhrase.command(in: heard.text) ?? (inConversation ? heard.text : nil) else {
            if learns, heard.text.split(separator: " ").count >= 4 { remember(.init(kind: .heard, text: heard.text)) }
            return
        }
        lastHeard = request
        state = .thinking
        let reply = await answer(request)
        if let reply { await speak(reply) } else { state = .listening }
    }

    private func answer(_ request: String) async -> String? {
        if let question {
            self.question = nil
            switch (question, yesOrNo(request)) {
            case (.forget(let ids), true?):
                do { try memory?.remove(ids: ids); memoryVersion += 1; return "Forgotten." } catch { return "I couldn't erase that. Try from the memory screen." }
            case (.goOnline(let q), true?): return await online(q)
            case (_, false?): return "As you wish."
            case (_, nil): break  // they moved on, so treat it as a new request
            }
        }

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
            return found.count == 1 ? "You told me: \(first.text). Shall I forget it?" : "I have \(found.count) memories about that, including: \(first.text). Shall I forget them all?"
        case .people:
            let people = memory?.people().prefix(5) ?? []
            guard !people.isEmpty else { return "You haven't introduced me to anyone yet." }
            return "I know of " + people.map { p in p.relation.map { "\(p.name), your \($0)" } ?? p.name }.formatted(.list(type: .and)) + "."
        case .online(let q): return await online(q)
        case .think(let q):
            let reply = await Brain().think(q, memories: memory?.search(q) ?? [], recent: memory?.notes.filter { $0.kind == .talk }.suffix(4) ?? [])
            guard !Core.Character.wantsOnline(reply) else {
                guard allowOnline, Keychain.claudeKey != nil else { return "That's beyond what I can work out offline." }
                question = .goOnline(q)
                return "I'd need to go online for that. Only your question would be sent. Shall I?"
            }
            remember(.init(kind: .talk, text: q, reply: reply))
            return reply
        }
    }

    private func online(_ q: String) async -> String {
        guard allowOnline else { return "That needs the internet, and you've told me to stay offline." }
        guard let key = Keychain.claudeKey else { return "That needs the internet. Add a Claude key in Settings and I'll ask." }
        do {
            let reply = try await OnlineBrain().ask(q, key: key)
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
        return text.isEmpty ? Array(memory.notes.suffix(300).reversed()) : memory.search(text, limit: 100)
    }
    func people() -> [Person] { _ = memoryVersion; return memory?.people() ?? [] }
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
