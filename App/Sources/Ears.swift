@preconcurrency import AVFoundation
import SherpaOnnx
import Speech

/// One finished sentence with the sound it came from, held in memory only.
struct Heard: Sendable {
    let text: String
    let samples: [Float]
}

/// Receives microphone buffers on the audio thread, keeps the last 30 seconds in memory, and feeds
/// the speech recogniser. While muted nothing is kept, so the assistant never hears itself.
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
    private var level: Float = 0
    private var lastSound = Date.distantPast

    init?(input: AVAudioFormat, recogniser: AVAudioFormat, output: AsyncStream<AnalyzerInput>.Continuation) {
        guard let a = AVAudioConverter(from: input, to: recogniser),
            let b = AVAudioConverter(from: input, to: printFormat)
        else { return nil }
        toRecogniser = a; toPrint = b; recogniserFormat = recogniser; self.output = output
    }

    func receive(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !muted, let small = Self.convert(buffer, with: toPrint, to: printFormat),
            let data = small.floatChannelData?[0],
            let forRecogniser = Self.convert(buffer, with: toRecogniser, to: recogniserFormat)
        else { return }
        let new = UnsafeBufferPointer(start: data, count: Int(small.frameLength))
        ring.append(contentsOf: new)
        if ring.count > 16_000 * 40 { let cut = ring.count - 16_000 * 30; ring.removeFirst(cut); dropped += cut }
        level = (new.reduce(0) { $0 + $1 * $1 } / Float(max(1, new.count))).squareRoot()
        if level > 0.008 { lastSound = .now }
        output.yield(AnalyzerInput(buffer: forRecogniser))
    }

    func setMuted(_ on: Bool) { lock.withLock { muted = on; if on { level = 0 } } }
    var loudness: Float { lock.withLock { level } }
    var quietFor: TimeInterval { lock.withLock { Date.now.timeIntervalSince(lastSound) } }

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
        case noMicrophone, noLanguage, audio, noVoiceprint
        var errorDescription: String? {
            switch self {
            case .noMicrophone: "Alden needs the microphone. Turn it on in Settings, Apps, Alden."
            case .noLanguage: "English speech recognition isn't available on this iPhone."
            case .noVoiceprint: "The voice check couldn't load. Reinstall Alden."
            case .audio: "The microphone couldn't start. Another app may be using it."
            }
        }
    }

    private let engine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var tasks: [Task<Void, Never>] = []
    private(set) var tap: MicTap?
    private var pending = false

    func start(names: [String]) async throws -> AsyncStream<Heard> {
        await stop()
        guard await AVAudioApplication.requestRecordPermission() else { throw Problem.noMicrophone }
        var chosen = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-GB"))
        if chosen == nil { chosen = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let locale = chosen else { throw Problem.noLanguage }

        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw Problem.noLanguage }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
        try session.setActive(true)

        let (inputs, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let mic = engine.inputNode.outputFormat(forBus: 0)
        guard mic.sampleRate > 0, let tap = MicTap(input: mic, recogniser: format, output: feed) else { throw Problem.audio }
        Self.install(tap, on: engine.inputNode, format: mic)
        self.tap = tap

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let context = AnalysisContext()
        context.contextualStrings[.general] = names
        try await analyzer.setContext(context)
        try await analyzer.start(inputSequence: inputs)
        self.analyzer = analyzer
        engine.prepare()
        do { try engine.start() } catch { await stop(); throw Problem.audio }

        let (heard, out) = AsyncStream.makeStream(of: Heard.self)
        tasks.append(Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard result.isFinal else { self?.pending = true; continue }
                    self?.pending = false
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    let range = result.range
                    out.yield(Heard(text: text, samples: tap.samples(from: range.start.seconds - 0.25, to: range.end.seconds + 0.25)))
                }
            } catch { Store.log("recogniser stopped: \(error.localizedDescription)") }
            out.finish()
        })
        // The recogniser likes to wait for more. After a short silence, ask it to finish the sentence.
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.pending, tap.quietFor > 0.8 else { continue }
                self.pending = false
                try? await analyzer.finalize(through: nil)
            }
        })
        return heard
    }

    func stop() async {
        tasks.forEach { $0.cancel() }
        tasks = []
        if tap != nil { engine.inputNode.removeTap(onBus: 0) }
        engine.stop()
        tap = nil; pending = false
        await analyzer?.cancelAndFinishNow()
        analyzer = nil
    }

    var isRunning: Bool { engine.isRunning }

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
