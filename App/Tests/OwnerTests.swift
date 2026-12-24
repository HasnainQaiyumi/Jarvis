@testable import Alden
import AVFoundation
import Core
import Speech
import XCTest

/// A pretend owner talks to the real app through every feature. The owner and the strangers are
/// other voices from the voice model, so the voice check is really tested.
@MainActor final class OwnerTests: XCTestCase {
    let app = Assistant.shared
    static let synth = Synth()
    static let owner = 26, strangers = [11, 20, 31]
    static let script = [
        "The kettle always boils faster when nobody is watching it.", "I would like my coffee strong and my mornings quiet.",
        "Seven green bicycles leaned against the harbour wall.", "Please keep my plans, my numbers and my secrets to yourself.",
        "The train to the coast leaves at a quarter past nine.", "Rain is only a problem if you forgot your umbrella.",
        "Three hundred and forty two steps lead up to the lighthouse.", "From now on, this is the only voice you answer to.",
    ]

    static var made: [String: [Float]] = [:]
    func sound(_ text: String, _ who: Int) async -> [Float] {
        if let s = Self.made["\(who) \(text)"] { return s }
        _ = await Self.synth.prepare()
        let s = await Self.synth.speak(text, number: who, pace: 1)
        Self.made["\(who) \(text)"] = s
        return s
    }
    /// The app's own health log shows restarts and failures that the checks alone would miss.
    override func tearDown() async throws {
        let log = (try? String(contentsOf: Store.logFile, encoding: .utf8)) ?? ""
        for line in log.split(separator: "\n").suffix(60) { print("LOG \(name) \(line)") }
        try? FileManager.default.removeItem(at: Store.logFile)
    }
    /// As if the recogniser had written it down perfectly.
    func say(_ text: String, _ who: Int = owner) async {
        let used = cpu(), began = Date.now, s = await sound(text, who), ready = Date.now, made = cpu()
        defer { print(String(format: "SAY %.1fs (cpu %.1f) to make, %.1fs (cpu %.1f) to handle, ears %@: %@", ready.timeIntervalSince(began), made - used, Date.now.timeIntervalSince(ready), cpu() - made, app.ears.isRunning ? "on" : "off", text)) }
        await app.handle(Heard(text: text, samples: (0..<(s.count * 2 / 3)).map { s[$0 * 3 / 2] }, began: began))
    }
    func freshOwner() async {
        app.voice.silent = true; app.useMicrophone = false
        app.openMemory(); app.forgetEverything(); Keychain.set("")
        app.strictness = 0; app.learns = true; app.allowOnline = true
        await app.beginEnrolment()
        for line in Self.script { await say(line) }
        XCTAssertFalse(app.isEnrolling, app.enrolProblem ?? "")
        XCTAssertNotNil(app.gate)
    }

    func testEveryFeature() async throws {
        await freshOwner()
        // Answers, exact money, memory.
        await say("Alden, what's the time?"); XCTAssertTrue(app.lastReply.hasPrefix("It's "), app.lastReply)
        await say("Alden, what is the monthly payment on a loan of £250,000 at 5% over 30 years?")
        print("REPLY money: \(app.lastReply)"); XCTAssertTrue(app.lastReply.contains("1,342.05"), app.lastReply)
        await say("Alden, remember that my car is parked on level three."); XCTAssertEqual(app.lastReply, "Noted.")
        await say("Alden, where is my car parked?"); print("REPLY car: \(app.lastReply)")
        XCTAssertTrue(app.lastSource?.text.contains("level three") == true); XCTAssertTrue(app.lastReply.lowercased().contains("three") || app.lastReply.contains("3"), app.lastReply)
        await say("Alden, where did I leave my vehicle?"); XCTAssertTrue(app.lastSource?.text.contains("car") == true, "close in meaning")

        // Strangers.
        let before = app.notes(matching: "").count, reply = app.lastReply
        for who in Self.strangers {
            await say("Alden, forget everything about my car.", who)
            await say("I was telling my friend about the football last night.", who)
        }
        XCTAssertEqual(app.notes(matching: "").count, before); XCTAssertEqual(app.lastReply, reply); XCTAssertNotNil(app.hint)

        // Rambling note, with a stranger talking over it and a question in the middle.
        await say("Alden, take a note."); XCTAssertEqual(app.noteLength, 0)
        for line in ["Right, so I finally got hold of the plumber.", "He said it will be four hundred and eighty five pounds.", "He can come on the ninth of January, but only before eleven."] { await say(line) }
        await say("Do you want some tea before we go out later?", Self.strangers[0])
        await say("Alden, what's the time?"); XCTAssertNotNil(app.noteLength)
        await say("The tile shop wants a deposit of two hundred."); XCTAssertEqual(app.noteLength, 4)
        await say("End note."); XCTAssertNil(app.noteLength); XCTAssertEqual(app.lastReply, "Saved, word for word.")
        // Everything in one breath, and by button.
        await say("Alden, take a note. The gardener comes on Mondays. End note."); XCTAssertNil(app.noteLength)
        XCTAssertEqual(app.dictated().first?.text, "The gardener comes on Mondays.")
        app.forget(Set(app.dictated().first?.ids ?? []))
        await app.pressNote(); XCTAssertEqual(app.noteLength, 0); await app.pressNote(); XCTAssertNil(app.noteLength)
        await say("Alden, read my last note.")
        XCTAssertEqual(app.lastReply, "Right, so I finally got hold of the plumber. He said it will be four hundred and eighty five pounds. He can come on the ninth of January, but only before eleven. The tile shop wants a deposit of two hundred.")
        await say("Alden, what did the plumber quote me?"); print("REPLY plumber: \(app.lastReply)")
        XCTAssertTrue(app.lastSource?.text.contains("four hundred and eighty five") == true)

        // Overheard speech is learned; people are known.
        await say("I had lunch with my cousin Bilal at the harbour today."); XCTAssertTrue(app.people().contains { $0.name == "Bilal" })

        // Erasing needs a clear yes.
        await say("Alden, forget about my car."); XCTAssertTrue(app.lastReply.contains("go ahead"))
        await say("Okay, what's the date today?"); XCTAssertFalse(app.notes(matching: "car parked level").isEmpty)
        await say("Alden, forget about my car."); await say("Yes, go ahead."); XCTAssertEqual(app.lastReply, "Forgotten.")
        XCTAssertFalse(app.notes(matching: "car").contains { $0.kind == .fact })

        // Survives a restart, and a backup survives losing everything.
        XCTAssertEqual(try Memory(file: Store.memoryFile).dictated().first?.ids.count, 4)
        let backup = FileManager.default.temporaryDirectory.appending(path: "backup.jsonl")
        try? FileManager.default.removeItem(at: backup); try FileManager.default.copyItem(at: Store.memoryFile, to: backup)
        app.forgetEverything(); XCTAssertTrue(app.notes(matching: "").isEmpty)
        XCTAssertGreaterThan(try app.restore(from: backup), 4); XCTAssertEqual(app.dictated().count, 1)
        await app.stop(); XCTAssertEqual(app.state, .off)
    }

    /// Only the question leaves the phone. A stand-in for Claude records what was sent.
    func testOnlineSendsOnlyTheQuestion() async throws {
        await freshOwner()
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FakeClaude.self]
        app.onlineBrain = OnlineBrain(network: URLSession(configuration: config))
        await say("Alden, remember that my secret code is four four seven one.")
        await say("Alden, what's the weather in Paris?"); XCTAssertTrue(app.lastReply.contains("Claude key"), app.lastReply)
        try XCTSkipUnless(Keychain.set("test-key"))
        await say("Alden, what's the weather in Paris?"); XCTAssertEqual(app.lastReply, "Sunny.")
        let sent = FakeClaude.sent.last ?? ""
        XCTAssertTrue(sent.contains("weather in Paris")); XCTAssertFalse(sent.contains("four four")); XCTAssertFalse(sent.contains("secret"))
        // A hard question asks first.
        app.think = { _, _, _ in "ONLINE" }
        let count = FakeClaude.sent.count
        await say("Alden, explain how tides form in detail."); XCTAssertEqual(FakeClaude.sent.count, count); XCTAssertTrue(app.lastReply.contains("go ahead"))
        await say("No, leave it."); XCTAssertEqual(FakeClaude.sent.count, count)
        await say("Alden, explain how tides form in detail."); await say("Yes, go ahead."); XCTAssertEqual(FakeClaude.sent.count, count + 1)
        // Said without the name, just after an answer: checks before anything leaves the phone.
        await say("What's the latest news about the harbour?"); XCTAssertEqual(FakeClaude.sent.count, count + 1); XCTAssertTrue(app.lastReply.contains("go ahead"), app.lastReply)
        await say("Forget it."); XCTAssertEqual(FakeClaude.sent.count, count + 1)
        app.allowOnline = false
        await say("Alden, what's the weather in Paris?"); XCTAssertEqual(FakeClaude.sent.count, count + 1)
        app.think = { await Brain().think($0, memories: $1, recent: $2) }; Keychain.set("")
        await app.stop()
    }

    /// Real sound all the way through: microphone path, Apple's recogniser, voice check, answer.
    func testSpokenAloud() async throws {
        print("RECOGNISER available=\(SpeechTranscriber.isAvailable) locales=\(await SpeechTranscriber.supportedLocales.count) thinking=\(Brain.problem ?? "ready")")
        await freshOwner(); await app.stop(); await app.start()
        try XCTSkipUnless(app.state == .listening, "no speech recogniser in this simulator: \(app.state)")
        for (line, want) in [("Alden, what's the time?", "It's"), ("Alden, remember that the boiler code is four four seven one.", "Noted")] {
            await play(await sound(line, Self.owner)); try await Task.sleep(for: .seconds(4))
            print("HEARD '\(line)' as '\(app.lastHeard)' -> '\(app.lastReply)'"); XCTAssertTrue(app.lastReply.contains(want), app.lastReply)
        }
        await app.stop()
    }

    /// Silence costs nothing, and soft speech in a noisy room still opens the microphone gate.
    func testQuietRoomSavesBatteryAndSoftSpeechGetsThrough() async throws {
        let speech = await sound("Alden, what did I say about the plumber yesterday?", Self.owner)
        for (name, noise, volume) in [("quiet room", Float(0.0008), Float(0.1)), ("noisy room", 0.006, 0.25)] {
            let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
            let (_, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
            let tap = try XCTUnwrap(MicTap(input: format, recogniser: AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!, output: feed))
            func room(_ s: [Float]) { for b in buffers(s.map { $0 * volume + Float.random(in: -noise...noise) }, format) { tap.receive(b) } }
            let before = cpu()
            room([Float](repeating: 0, count: 24_000 * 60))
            let idle = tap.heard
            print(String(format: "CPU \(name): %.2fs of processor for 60s of silence", cpu() - before))
            room(speech); room([Float](repeating: 0, count: 24_000 * 5))
            let got = tap.heard - idle, length = Double(speech.count) / 24_000
            print("GATE \(name): \(idle)s of 60s silence passed on; \(got)s for \(length)s of speech")
            XCTAssertLessThan(idle, 6, name); XCTAssertGreaterThan(got, length * 0.95, name); XCTAssertLessThan(got, length + 3, name)
        }
    }

    /// Processor seconds this app has used so far.
    func cpu() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    /// Nothing may keep working in the background of the app when there is nothing to do.
    func testDoingNothingCostsNothing() async throws {
        await app.stop()
        try await Task.sleep(for: .seconds(3))
        var before = cpu(); try await Task.sleep(for: .seconds(10))
        let off = (cpu() - before) * 10
        // Speech recognition that can't start, retried in the background.
        await freshOwner()
        try await Task.sleep(for: .seconds(3))
        before = cpu(); try await Task.sleep(for: .seconds(10))
        let failing = (cpu() - before) * 10
        await app.stop()
        print(String(format: "CPU stopped %.1f%%, unable to listen %.1f%%", off, failing))
        XCTAssertLessThan(off, 15); XCTAssertLessThan(failing, 15)
    }

    func play(_ s: [Float]) async {
        let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        for b in buffers([Float](repeating: 0, count: 12_000) + s + [Float](repeating: 0, count: 48_000), format) {
            app.ears.tap?.receive(b); try? await Task.sleep(for: .milliseconds(60))
        }
    }
    func buffers(_ s: [Float], _ format: AVAudioFormat) -> [AVAudioPCMBuffer] {
        stride(from: 0, to: s.count, by: 2_048).map { start in
            let part = s[start..<min(s.count, start + 2_048)]
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(part.count))!
            b.frameLength = b.frameCapacity
            for (i, x) in part.enumerated() { b.floatChannelData![0][i] = x }
            return b
        }
    }
}

final class FakeClaude: URLProtocol {
    nonisolated(unsafe) static var sent: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let s = request.httpBodyStream {
            s.open(); var chunk = [UInt8](repeating: 0, count: 4096)
            while case let n = s.read(&chunk, maxLength: 4096), n > 0 { body.append(contentsOf: chunk[..<n]) }
        }
        Self.sent.append(String(decoding: body, as: UTF8.self))
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"stop_reason":"end_turn","content":[{"type":"text","text":"Sunny."}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
