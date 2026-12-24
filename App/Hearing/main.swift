import AVFoundation
import Core
import Foundation
import FoundationModels
import Speech

/// Speaks test sentences in many voices into the app's real listening code and reports what it understood.
@MainActor func run() async {
    setvbuf(stdout, nil, _IOLBF, 0)
    print("RECOGNISER available=\(SpeechTranscriber.isAvailable) THINKING \(Brain.problem ?? "ready")")
    let voices = CommandLine.arguments.dropFirst().compactMap { Int($0) }
    if Brain.problem == nil, voices.contains(26) {
        let note = "Right, so I finally got hold of the plumber. He said it'll be £485 and he can come on the ninth of January, but only before eleven."
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        if let memory = try? Memory(file: file) {
            try? memory.add(Note(kind: .note, text: note, session: UUID()))
            for q in ["What did the plumber quote me?", "When can the plumber come?", "What did the electrician say?", "Set an alarm for seven.", "What is 17.5% of 2,340?", "Why is the sky blue?", "Who won the match last night?"] {
                print("THINK \(q) -> \(await Brain().think(q, memories: memory.recall(q), recent: []))")
            }
        }
    }
    print("OLDER RECOGNISER locales=\(await DictationTranscriber.supportedLocales.count)")
    let synth = Synth(), ears = Ears()
    guard await synth.prepare() else { return print("no voices") }
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    let lines = ["Alden, what's the time?", "Hey Alden, take a note.", "Yes, go ahead.", "He said it'll be four hundred and eighty five pounds, on the ninth of January.", "End note.", "Alden, what's the payment on a loan of two hundred and fifty thousand at five percent over thirty years?"]
    do {
        let heard = try await ears.start(names: Core.Character.expectedPhrases, microphone: false)
        print("LISTENING")
        let inbox = Inbox()
        let reader = Task { for await h in heard { await inbox.add(h) } }
        var right = 0, total = 0
        for voice in voices {
            for (i, line) in lines.enumerated() {
                let speech = await synth.speak(line, number: voice, pace: 1)
                let all = [Float](repeating: 0, count: 12_000) + speech + [Float](repeating: 0, count: 60_000)
                for start in stride(from: 0, to: all.count, by: 2_048) {
                    let part = all[start..<min(all.count, start + 2_048)]
                    let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(part.count))!
                    b.frameLength = b.frameCapacity
                    for (j, x) in part.enumerated() { b.floatChannelData![0][j] = x * 0.3 + Float.random(in: -0.002...0.002) }
                    ears.tap?.receive(b)
                    try? await Task.sleep(for: .milliseconds(80))
                }
                let deadline = Date.now.addingTimeInterval(8)
                while await inbox.isEmpty, Date.now < deadline { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .milliseconds(600))
                let got = await inbox.take(), text = got.map(\.text).joined(separator: " | ")
                let seconds = got.reduce(0) { $0 + Double($1.samples.count) } / 16_000
                let request = got.first.flatMap { WakePhrase.command(in: $0.text) }
                let ok = switch i {
                case 0: request.map { Router.route($0) }.map { if case .answer = $0 { true } else { false } } ?? false
                case 1: request.map { Router.route($0) == .startNote } ?? false
                case 2: got.first.map { yesOrNo($0.text) == true } ?? false
                case 3: text.contains("485") || text.lowercased().contains("eighty")
                case 4: got.first.map { Router.isEndOfNote($0.text) } ?? false
                default: request.map { Router.route($0) }.map { if case .answer(let a) = $0 { a.contains("1,342.05") } else { false } } ?? false
                }
                total += 1; right += ok ? 1 : 0
                print("HEARD \(ok ? "ok  " : "MISS") voice \(voice) '\(line)' -> '\(text)' (\(String(format: "%.1f", seconds))s kept of \(String(format: "%.1f", Double(speech.count) / 24_000))s)")
            }
        }
        reader.cancel()
        print("SCORE \(right) of \(total)")
    } catch { print("PROBLEM \(error)") }
}

actor Inbox {
    private var items: [Heard] = []
    var isEmpty: Bool { items.isEmpty }
    func add(_ h: Heard) { items.append(h) }
    func take() -> [Heard] { defer { items = [] }; return items }
}

await run()
