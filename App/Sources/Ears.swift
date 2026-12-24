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
    let recogniserFormat: AVAudioFormat
    private let printFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var output: AsyncStream<AnalyzerInput>.Continuation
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
    private var waiting: [(buffer: AVAudioPCMBuffer, at: Date)] = []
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
        guard !muted, buffer.frameLength > 0 else { return }
        clock += Self.seconds(buffer)
        level = Self.loudness(buffer)
        // Falls quickly to the quiet between words, climbs slowly, so long speech isn't taken for noise.
        room = level < room ? room * 0.7 + level * 0.3 : min(room * 1.003, 0.01)
        if level > max(0.003, room * 2.5) { lastSound = clock }

        // iOS reuses its buffers, so keep a copy. Converting waits until there is something to hear.
        guard let kept = Self.copy(buffer) else { return }
        waiting.append((kept, .now))
        guard clock - lastSound < 1.5 else {
            // Quiet: hold only the last half second, so the start of the next word isn't cut off.
            while waiting.reduce(0, { $0 + Self.seconds($1.buffer) }) > 0.5 { waiting.removeFirst() }
            return
        }
        for (buffer, at) in waiting {
            guard let small = Self.convert(buffer, with: toPrint, to: printFormat), let data = small.floatChannelData?[0],
                let forRecogniser = Self.convert(buffer, with: toRecogniser, to: recogniserFormat)
            else { continue }
            ring.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(small.frameLength)))
            marks.append((dropped + ring.count, at))
            output.yield(AnalyzerInput(buffer: forRecogniser))
        }
        waiting = []
        if ring.count > 16_000 * 40 { let cut = ring.count - 16_000 * 30; ring.removeFirst(cut); dropped += cut; marks.removeAll { $0.end <= dropped } }
    }

    /// Sends the sound to a new recogniser, starting with what the last one hadn't finished.
    /// Returns where in the sound the new one begins.
    func redirect(to new: AsyncStream<AnalyzerInput>.Continuation, from second: Double) -> Double {
        lock.withLock {
            let start = min(dropped + ring.count, max(dropped, Int(second * 16_000)))
            output = new
            if let again = AVAudioConverter(from: printFormat, to: recogniserFormat) {
                var i = start - dropped
                while i < ring.count {
                    let n = min(4_096, ring.count - i)
                    if let b = AVAudioPCMBuffer(pcmFormat: printFormat, frameCapacity: AVAudioFrameCount(n)), let to = b.floatChannelData?[0] {
                        b.frameLength = AVAudioFrameCount(n)
                        for k in 0..<n { to[k] = ring[i + k] }
                        if let out = Self.convert(b, with: again, to: recogniserFormat) { output.yield(AnalyzerInput(buffer: out)) }
                    }
                    i += n
                }
            }
            return Double(start) / 16_000
        }
    }

    private static func seconds(_ b: AVAudioPCMBuffer) -> Double { Double(b.frameLength) / b.format.sampleRate }
    private static func loudness(_ b: AVAudioPCMBuffer) -> Float {
        guard let data = b.floatChannelData?[0] else { return 1 }  // can't tell, so let it through
        let n = Int(b.frameLength), step = b.stride
        var sum: Float = 0
        for i in 0..<n { let x = data[i * step]; sum += x * x }
        return (sum / Float(max(1, n))).squareRoot()
    }
    private static func copy(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let new = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength) else { return nil }
        new.frameLength = b.frameLength
        let from = UnsafeMutableAudioBufferListPointer(b.mutableAudioBufferList), to = UnsafeMutableAudioBufferListPointer(new.mutableAudioBufferList)
        for (f0, t) in zip(from, to) { if let f = f0.mData, let d = t.mData { memcpy(d, f, Int(min(f0.mDataByteSize, t.mDataByteSize))) } }
        return new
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
    private var results: Task<Void, Never>?
    private var finisher: Task<Void, Never>?
    /// Goes up with every start and stop, so a start that was overtaken knows to give up.
    private var generation = 0
    private var names: [String] = []
    private var muted = false
    private var renewing = false
    private var lastRenewal = Date.distantPast
    /// Where the last finished sentence ended, in seconds of sound passed on.
    private var lastFinal = 0.0
    private var lastText = ""
    private var lastChange = Date.distantPast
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
    /// Only worth copying sound for `overheard` while the assistant is talking.
    var overhears = false
    /// Ask for the microphone without sharing it, which iOS may allow from the background when sharing is refused.
    var alone = false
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

    func setMuted(_ on: Bool) { muted = on; tap?.setMuted(on) }

    /// With `microphone` off, sound comes from `hear(_:)` instead, so tests can play a voice in.
    func start(names: [String], microphone: Bool = true) async throws -> AsyncStream<Heard> {
        await stop()
        generation += 1
        let mine = generation
        usesMicrophone = microphone
        self.names = names
        if microphone { guard await AVAudioApplication.requestRecordPermission() else { throw Problem.noMicrophone } }
        let recogniser = try await Self.recogniser()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [recogniser.module]) else { throw Problem.noLanguage }
        // Stopped or started again meanwhile.
        guard mine == generation else { throw CancellationError() }

        let (inputs, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        var mic = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        if microphone {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            // Always the iPhone's own microphone: using a headset's would turn all its music to phone-call quality.
            try session.setCategory(.playAndRecord, mode: .default, options: alone ? [.defaultToSpeaker, .allowBluetoothA2DP] : [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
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
        tap.setMuted(muted)
        self.tap = tap
        let (heard, out) = AsyncStream.makeStream(of: Heard.self)
        self.out = out
        lastFinal = 0; lastRenewal = .distantPast
        do { try await listen(to: inputs, with: recogniser, from: 0) } catch { if mine == generation { await stop() }; throw error }
        if microphone {
            engine.prepare()
            do { try engine.start() } catch {
                Store.log("microphone refused: \((error as NSError).domain) \((error as NSError).code)")
                await stop()
                throw Problem.audio
            }
        }
        return heard
    }

    /// Sets a recogniser going on sound whose first moment is `zero` seconds into everything passed on.
    private func listen(to inputs: AsyncStream<AnalyzerInput>, with recogniser: Recogniser, from zero: Double) async throws {
        let mine = generation, analyzer = SpeechAnalyzer(modules: [recogniser.module])
        let context = AnalysisContext()
        context.contextualStrings[.general] = names
        try await analyzer.setContext(context)
        try await analyzer.start(inputSequence: inputs)
        guard mine == generation else { await analyzer.cancelAndFinishNow(); throw CancellationError() }
        self.analyzer = analyzer
        alive = true; pending = false; asked = false; heardAtLastResult = tap?.heard ?? 0
        results = Task { [weak self] in
            do {
                switch recogniser {
                case .new(let t): for try await r in t.results { self?.take(r.text, r.range, r.isFinal, zero, analyzer) }
                case .old(let t): for try await r in t.results { self?.take(r.text, r.range, r.isFinal, zero, analyzer) }
                }
            } catch { Store.log("recogniser stopped: \(error.localizedDescription)") }
            // From a fresh task, since replacing the recogniser cancels this one.
            Task { [weak self] in await self?.ended(analyzer) }
        }
    }

    private func take(_ said: AttributedString, _ range: CMTimeRange, _ isFinal: Bool, _ zero: Double, _ analyzer: SpeechAnalyzer) {
        guard self.analyzer === analyzer, let tap, let out else { return }
        heardAtLastResult = tap.heard
        pending = !isFinal
        asked = false
        let text = String(said.characters)
        if text != lastText { lastText = text; lastChange = .now }
        let timed = range.start.seconds.isFinite && range.end.seconds.isFinite
        if overhears, timed { overheard?(text, tap.samples(from: zero + max(range.start.seconds, range.end.seconds - 3) - 0.25, to: zero + range.end.seconds + 0.25)) }
        guard isFinal else { return finishWhenQuiet(tap, analyzer) }
        // Without a usable time, take the last few seconds rather than fail.
        let usable = timed && range.end > range.start
        let end = usable ? zero + range.end.seconds : tap.heard, start = usable ? zero + range.start.seconds : max(0, end - 4)
        lastFinal = end
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        out.yield(Heard(text: words, samples: tap.samples(from: start - 0.25, to: end + 0.25), began: tap.time(at: start)))
    }

    /// The recogniser likes to wait for more. After a short silence, or once the words stop changing
    /// under a noisy television, ask it to finish the sentence. Runs only while there is a sentence to finish.
    private func finishWhenQuiet(_ tap: MicTap, _ analyzer: SpeechAnalyzer) {
        guard finisher == nil else { return }
        finisher = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { return }
                guard self.pending else { self.finisher = nil; return }
                guard !self.asked, tap.quietFor > 0.8 || self.lastChange < .now - 1 else { continue }
                self.asked = true
                try? await analyzer.finalize(through: nil)
            }
        }
    }

    /// The recogniser gave up by itself. Replace it and leave the microphone alone: from the background,
    /// iOS may not give the microphone back.
    private func ended(_ old: SpeechAnalyzer) async {
        guard analyzer === old else { return }
        if await renew(replay: true) { return }
        guard analyzer === old || analyzer == nil else { return }
        alive = false
        out?.finish()
    }

    /// A new recogniser on the same microphone. False if it couldn't be done.
    func renew(replay: Bool) async -> Bool {
        // One that fails straight away needs a proper restart, not another go.
        guard let tap, out != nil, !renewing, lastRenewal < .now - 5 else { return false }
        renewing = true; defer { renewing = false }
        lastRenewal = .now
        let mine = generation, old = analyzer
        do {
            let recogniser = try await Self.recogniser()
            guard await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [recogniser.module]) == tap.recogniserFormat, mine == generation else { return false }
            results?.cancel(); finisher?.cancel(); finisher = nil; analyzer = nil
            let (inputs, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
            let zero = tap.redirect(to: feed, from: replay ? lastFinal : tap.heard)
            await old?.cancelAndFinishNow()
            try await listen(to: inputs, with: recogniser, from: zero)
            Store.log("new recogniser")
            return true
        } catch {
            Store.log("no new recogniser: \(error.localizedDescription)")
            return false
        }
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
        generation += 1
        results?.cancel(); finisher?.cancel()
        results = nil; finisher = nil
        if tap != nil, usesMicrophone { engine.inputNode.removeTap(onBus: 0) }
        if usesMicrophone { engine.stop() }
        tap = nil; pending = false; asked = false; alive = false
        out?.finish(); out = nil
        let old = analyzer
        analyzer = nil
        await old?.cancelAndFinishNow()
    }

    var isRunning: Bool { alive && tap != nil && (!usesMicrophone || engine.isRunning) }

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
