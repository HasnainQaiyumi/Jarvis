@preconcurrency import AVFoundation
import SherpaOnnx
import Speech

/// One finished sentence with the sound it came from, held in memory only.
struct Heard: Sendable {
    let text: String
    let samples: [Float]
    /// When the sentence began, by the clock.
    var began = Date.now
    /// Not speech: the note button, queued behind anything already said.
    var isNoteButton = false
}

/// Receives microphone buffers on the audio thread, keeps the last 30 seconds in memory, and feeds
/// the speech recogniser. While muted nothing is kept, so the assistant never hears itself.
/// In a quiet room nothing is passed on at all, which saves most of the battery.
final class MicTap: @unchecked Sendable {
    private let lock = NSLock()
    private let toRecogniser: AVAudioConverter
    private let toPrint: AVAudioConverter
    private let recogniserFormat: AVAudioFormat
    private let printFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let output: AsyncStream<AnalyzerInput>.Continuation
    private var ring: [Float] = []
    private var dropped = 0
    private var muted = false
    private var arrived = Date.now
    private var level: Float = 0
    /// Seconds of sound received, and when the last loud part was. Counted in audio, not clock time.
    private var clock = 0.0
    private var lastSound = -100.0
    /// The room's own noise level, learned as it goes.
    private var room: Float = 0.002
    private var waiting: [(buffer: AVAudioPCMBuffer, samples: [Float], at: Date)] = []
    /// Clock times for positions in the sound passed on, since quiet stretches are left out of it.
    private var marks: [(end: Int, at: Date)] = []

    init?(input: AVAudioFormat, recogniser: AVAudioFormat, output: AsyncStream<AnalyzerInput>.Continuation) {
        guard let a = AVAudioConverter(from: input, to: recogniser),
            let b = AVAudioConverter(from: input, to: printFormat)
        else { return nil }
        toRecogniser = a; toPrint = b; recogniserFormat = recogniser; self.output = output
    }

    func receive(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        arrived = .now
        guard !muted, let small = Self.convert(buffer, with: toPrint, to: printFormat),
            let data = small.floatChannelData?[0],
            let forRecogniser = Self.convert(buffer, with: toRecogniser, to: recogniserFormat)
        else { return }
        let new = Array(UnsafeBufferPointer(start: data, count: Int(small.frameLength)))
        clock += Double(new.count) / 16_000
        level = (new.reduce(0) { $0 + $1 * $1 } / Float(max(1, new.count))).squareRoot()
        // Falls quickly to the quiet between words, climbs slowly, so long speech isn't taken for noise.
        room = level < room ? room * 0.7 + level * 0.3 : min(room * 1.003, 0.01)
        if level > max(0.003, room * 2.5) { lastSound = clock }

        waiting.append((forRecogniser, new, .now))
        guard clock - lastSound < 1.5 else {
            // Quiet: hold only the last half second, so the start of the next word isn't cut off.
            while waiting.reduce(0, { $0 + $1.samples.count }) > 8_000 { waiting.removeFirst() }
            return
        }
        for (buffer, samples, at) in waiting {
            ring.append(contentsOf: samples)
            marks.append((dropped + ring.count, at))
            output.yield(AnalyzerInput(buffer: buffer))
        }
        waiting = []
        if ring.count > 16_000 * 40 { let cut = ring.count - 16_000 * 30; ring.removeFirst(cut); dropped += cut; marks.removeAll { $0.end <= dropped } }
    }

    func setMuted(_ on: Bool) { lock.withLock { muted = on; if on { level = 0; waiting = []; lastSound = -100 } } }
    var loudness: Float { lock.withLock { level } }
    var quietFor: TimeInterval { lock.withLock { clock - lastSound } }

    /// When the microphone last sent anything, even silence.
    var lastArrival: Date { lock.withLock { arrived } }

    /// Seconds passed on to the recogniser, for tests.
    var heard: Double { lock.withLock { Double(dropped + ring.count) / 16_000 } }

    func time(at second: Double) -> Date {
        lock.withLock { marks.first { Double($0.end) >= second * 16_000 }?.at ?? .now }
    }

    func samples(from start: Double, to end: Double) -> [Float] {
        lock.withLock {
            let a = max(0, Int(start * 16_000) - dropped), b = min(ring.count, Int(end * 16_000) - dropped)
            return a < b ? Array(ring[a..<b]) : []
        }
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, with c: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let size = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size) else { return nil }
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let source = buffer
        var error: NSError?
        c.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData
            return source
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }
}

/// Microphone in, finished sentences out. Uses Apple's on-phone recogniser.
@MainActor
final class Ears {
    enum Problem: LocalizedError {
        case noMicrophone, noLanguage, noSpeechFiles, audio, noVoiceprint
        var errorDescription: String? {
            switch self {
            case .noMicrophone: "Alden needs the microphone. Turn it on in Settings, Apps, Alden."
            case .noLanguage: "English speech recognition isn't available on this iPhone."
            case .noSpeechFiles: "Apple's speech files couldn't be fetched. Connect to Wi-Fi once and try again."
            case .noVoiceprint: "The voice check couldn't load. Reinstall Alden."
            case .audio: "The microphone couldn't start. Another app may be using it."
            }
        }
    }

    private var engine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var tasks: [Task<Void, Never>] = []
    private(set) var tap: MicTap?
    /// The recogniser has part of a sentence, and whether it has been asked to finish it.
    private var pending = false
    private var asked = false
    private var usesMicrophone = true
    private var out: AsyncStream<Heard>.Continuation?
    /// False once the recogniser has stopped, even if the microphone is still on.
    private var alive = false
    private var heardAtLastResult = 0.0
    /// Told about words as they come, before the sentence is finished.
    var overheard: ((String, [Float]) -> Void)?
    /// For tests, where there is no speaker or microphone.
    var pretendsToHearOver = false
    /// Ask iOS to take the phone's own sound out of the microphone.
    var talkOver = true

    /// Whether the microphone can stay open while the assistant speaks. Only through the phone's own speaker.
    var hearsOverItself: Bool {
        if pretendsToHearOver { return true }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        return talkOver && usesMicrophone && isRunning && session.isEchoCancelledInputEnabled && session.currentRoute.outputs.allSatisfy { $0.portType == .builtInSpeaker }
        #else
        return false
        #endif
    }

    /// The engine says it's running but no sound arrives. Seen on some iPhones after a call.
    var isDeaf: Bool { usesMicrophone && isRunning && (tap?.lastArrival ?? .now) < .now - 15 }

    /// With `microphone` off, sound comes from `hear(_:)` instead, so tests can play a voice in.
    func start(names: [String], microphone: Bool = true) async throws -> AsyncStream<Heard> {
        await stop()
        usesMicrophone = microphone
        if microphone { guard await AVAudioApplication.requestRecordPermission() else { throw Problem.noMicrophone } }
        let recogniser = try await Self.recogniser()
        let transcriber = recogniser.module
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw Problem.noLanguage }

        let (inputs, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        var mic = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        if microphone {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            // Always the iPhone's own microphone: using a headset's would turn all its music to phone-call quality.
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
            // Otherwise iOS silences every vibration and keyboard tap while the microphone is on.
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            if session.isEchoCancelledInputAvailable { try? session.setPrefersEchoCancelledInput(talkOver) }
            do { try session.setActive(true) } catch {
                // Never let the extra stop ordinary listening.
                guard session.isEchoCancelledInputAvailable, talkOver else { throw error }
                try? session.setPrefersEchoCancelledInput(false)
                try session.setActive(true)
            }
            #endif
            // A fresh engine each time: an old one can hold on to a microphone setup that no longer exists.
            engine = AVAudioEngine()
            mic = engine.inputNode.outputFormat(forBus: 0)
        }
        guard mic.sampleRate > 0, let tap = MicTap(input: mic, recogniser: format, output: feed) else { throw Problem.audio }
        if microphone { Self.install(tap, on: engine.inputNode, format: mic) }
        self.tap = tap

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let context = AnalysisContext()
        context.contextualStrings[.general] = names
        try await analyzer.setContext(context)
        try await analyzer.start(inputSequence: inputs)
        self.analyzer = analyzer
        if microphone {
            engine.prepare()
            do { try engine.start() } catch { await stop(); throw Problem.audio }
        }

        let (heard, out) = AsyncStream.makeStream(of: Heard.self)
        self.out = out; alive = true; heardAtLastResult = 0
        let take: @MainActor (AttributedString, CMTimeRange, Bool) -> Void = { [weak self] text, range, isFinal in
            guard let self, self.tap === tap else { return }
            self.heardAtLastResult = tap.heard
            self.pending = !isFinal
            self.asked = false
            if let overheard = self.overheard, range.end.seconds.isFinite, range.start.seconds.isFinite {
                overheard(String(text.characters), tap.samples(from: max(range.start.seconds, range.end.seconds - 3) - 0.25, to: range.end.seconds + 0.25))
            }
            guard isFinal else { return }
            let text = String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            // Without a usable time, take the last few seconds rather than fail.
            let timed = range.start.seconds.isFinite && range.end.seconds.isFinite && range.end > range.start
            let end = timed ? range.end.seconds : tap.heard, start = timed ? range.start.seconds : max(0, end - 4)
            out.yield(Heard(text: text, samples: tap.samples(from: start - 0.25, to: end + 0.25), began: tap.time(at: start)))
        }
        tasks.append(Task { [weak self] in
            do {
                switch recogniser {
                case .new(let t): for try await r in t.results { take(r.text, r.range, r.isFinal) }
                case .old(let t): for try await r in t.results { take(r.text, r.range, r.isFinal) }
                }
            } catch { Store.log("recogniser stopped: \(error.localizedDescription)") }
            if let self, self.tap === tap { self.alive = false }
            out.finish()
        })
        // The recogniser likes to wait for more. After a short silence, ask it to finish the sentence.
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.pending, !self.asked, tap.quietFor > 0.8 else { continue }
                self.asked = true
                try? await analyzer.finalize(through: nil)
            }
        })
        return heard
    }

    /// Apple's newest recogniser, or the older dictation one where that isn't available.
    private enum Recogniser {
        case new(SpeechTranscriber), old(DictationTranscriber)
        var module: any SpeechModule { switch self { case .new(let t): t; case .old(let t): t } }
    }
    /// The best one whose speech files are on the phone or can be fetched. British English first.
    private static func recogniser() async throws -> Recogniser {
        var problem: Error = Problem.noLanguage
        for newest in [true, false] where !newest || SpeechTranscriber.isAvailable {
            for name in ["en-GB", "en-US"] {
                let wanted = Locale(identifier: name), choice: Recogniser
                if newest {
                    guard let l = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else { continue }
                    choice = .new(SpeechTranscriber(locale: l, preset: .progressiveTranscription))
                } else {
                    guard let l = await DictationTranscriber.supportedLocale(equivalentTo: wanted) else { continue }
                    choice = .old(DictationTranscriber(locale: l, preset: .progressiveLongDictation))
                }
                do {
                    if let request = try await AssetInventory.assetInstallationRequest(supporting: [choice.module]) { try await request.downloadAndInstall() }
                    return choice
                } catch {
                    Store.log("speech files for \(name): \(error.localizedDescription)")
                    problem = Problem.noSpeechFiles
                }
            }
        }
        throw problem
    }

    /// Queues the note button behind everything already said, so the last sentence isn't lost.
    func pressNoteButton() async -> Bool {
        guard isRunning, let analyzer, let out else { return false }
        try? await Task.sleep(for: .milliseconds(400))
        try? await analyzer.finalize(through: nil)
        let limit = Date.now.addingTimeInterval(1.5)
        while pending, Date.now < limit { try? await Task.sleep(for: .milliseconds(50)) }
        out.yield(Heard(text: "", samples: [], isNoteButton: true))
        return true
    }

    /// Two minutes of sound passed on without a single word back. Could be traffic, or a stuck recogniser.
    var seemsStuck: Bool { (tap?.heard ?? 0) - heardAtLastResult > 120 }

    func stop() async {
        tasks.forEach { $0.cancel() }
        tasks = []
        if tap != nil, usesMicrophone { engine.inputNode.removeTap(onBus: 0) }
        if usesMicrophone { engine.stop() }
        tap = nil; pending = false; asked = false; alive = false
        out?.finish(); out = nil
        await analyzer?.cancelAndFinishNow()
        analyzer = nil
    }

    var isRunning: Bool { alive && (usesMicrophone ? engine.isRunning : tap != nil) }

    /// Outside the main actor on purpose: the block runs on the audio thread.
    nonisolated private static func install(_ tap: MicTap, on node: AVAudioInputNode, format: AVAudioFormat) {
        node.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in tap.receive(buffer) }
    }
}

/// Turns a stretch of speech into a voiceprint, on the phone.
actor VoiceprintReader {
    private var extractor: SherpaOnnxSpeakerEmbeddingExtractorWrapper?

    func prepare() -> Bool {
        if extractor == nil {
            autoreleasepool {
                var config = sherpaOnnxSpeakerEmbeddingExtractorConfig(model: Models.path("speaker.onnx"), numThreads: 2)
                let made = SherpaOnnxSpeakerEmbeddingExtractorWrapper(config: &config)
                if made.impl != nil { extractor = made }
            }
        }
        return extractor != nil
    }
    func read(_ samples: [Float]) -> [Float]? {
        guard samples.count >= 9_600, let extractor else { return nil }  // 0.6 s
        return autoreleasepool {
            let stream = extractor.createStream()
            stream.acceptWaveform(samples: samples)
            stream.inputFinished()
            let print = extractor.compute(stream: stream)
            return print.isEmpty ? nil : print
        }
    }
}
