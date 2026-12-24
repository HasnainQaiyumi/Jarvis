@preconcurrency import AVFoundation
import Core
import SherpaOnnx

/// The assistant's own voices, blended for this app and shipped with it.
enum VoiceChoice: String, CaseIterable, Identifiable {
    case warm, velvet, crisp
    var id: String { rawValue }
    /// Position in Models/voices.bin.
    var number: Int { switch self { case .warm: 0; case .velvet: 1; case .crisp: 2 } }
    var pace: Float { switch self { case .warm: 0.93; case .velvet: 0.92; case .crisp: 0.97 } }
}

/// The bundled speech models. Everything is inside the app, so nothing is downloaded.
enum Models {
    static func path(_ name: String) -> String { Bundle.main.bundleURL.appending(path: "Models/\(name)").path }
}

/// Turns text into sound with the bundled voice model. Runs on the processor only, because iOS
/// doesn't let apps use the graphics chip in the background.
actor Synth {
    private var tts: SherpaOnnxOfflineTtsWrapper?

    func prepare() -> Bool {
        if tts == nil {
            autoreleasepool {
                let kokoro = sherpaOnnxOfflineTtsKokoroModelConfig(
                    model: Models.path("voice.onnx"), voices: Models.path("voices.bin"), tokens: Models.path("tokens.txt"),
                    dataDir: Models.path("espeak-ng-data"), lang: "en-gb-x-rp")
                var config = sherpaOnnxOfflineTtsConfig(model: sherpaOnnxOfflineTtsModelConfig(kokoro: kokoro, numThreads: 4))
                let made = SherpaOnnxOfflineTtsWrapper(config: &config)
                if made.tts != nil { tts = made }
            }
        }
        return tts != nil
    }

    func speak(_ text: String, as voice: VoiceChoice) -> [Float] { speak(text, number: voice.number, pace: voice.pace) }

    func speak(_ text: String, number: Int, pace: Float) -> [Float] {
        guard let tts, !text.isEmpty else { return [] }
        return autoreleasepool {
            let audio = tts.generate(text: text, sid: number, speed: pace)
            return audio.audio == nil ? [] : audio.samples
        }
    }
}

/// Speaks aloud. If the voice model can't load, falls back to an iOS British voice.
@MainActor
final class Voice {
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private let synth = Synth()
    private let backup = AVSpeechSynthesizer()
    private(set) var isReady = false
    private var stopped = false
    /// Tests prepare the speech but don't play it.
    var silent = false

    init() { rebuild() }

    /// iOS occasionally resets all audio, after which the old engine never works again.
    func rebuild() {
        engine = AVAudioEngine(); player = AVAudioPlayerNode()
        let eq = AVAudioUnitEQ(numberOfBands: 4), room = AVAudioUnitReverb()
        let bands: [(AVAudioUnitEQFilterType, Float, Float)] = [(.highPass, 65, 0), (.parametric, 140, 3), (.parametric, 380, -2), (.parametric, 3_400, 2.2)]
        for (band, (type, hz, gain)) in zip(eq.bands, bands) {
            band.filterType = type; band.frequency = hz; band.gain = gain; band.bandwidth = 1; band.bypass = false
        }
        room.loadFactoryPreset(.smallRoom)
        room.wetDryMix = 7
        for node in [player, eq, room] { engine.attach(node) }
        engine.connect(player, to: eq, format: format)
        engine.connect(eq, to: room, format: format)
        engine.connect(room, to: engine.mainMixerNode, format: format)
    }

    func prepare() async -> Bool {
        isReady = await synth.prepare()
        return isReady
    }

    /// Speaks the first sentence as soon as it's ready, preparing each next one while the last plays.
    func say(_ text: String, as voice: VoiceChoice) async {
        stopped = false
        let spoken = Spoken.text(text), synth = synth
        guard isReady else { return await sayWithBackup(spoken) }
        let sentences = Spoken.sentences(spoken)
        // Kept running between sentences, so the room's echo isn't chopped off each time.
        defer { player.stop(); engine.pause() }
        guard var next = sentences.first.map({ s in Task { await synth.speak(s, as: voice) } }) else { return }
        for i in sentences.indices {
            let samples = await next.value
            guard !stopped else { return }
            if i + 1 < sentences.count { let s = sentences[i + 1]; next = Task { await synth.speak(s, as: voice) } }
            if samples.isEmpty { await sayWithBackup(sentences[i]) } else { await play(samples) }
            guard !stopped else { return }
        }
        if !silent { try? await Task.sleep(for: .milliseconds(200)) }
    }

    func stop() {
        stopped = true
        player.stop()
        backup.stopSpeaking(at: .immediate)
    }

    private func play(_ samples: [Float]) async {
        guard !samples.isEmpty, !silent,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
            let channel = buffer.floatChannelData?[0]
        else { return }
        buffer.frameLength = buffer.frameCapacity
        // Bring every sentence to the same loudness, not the same loudest moment, leaving room for the tone controls.
        let voiced = samples.filter { abs($0) > 0.01 }, peak = samples.reduce(0) { max($0, abs($1)) }
        let rms = (voiced.reduce(0) { $0 + $1 * $1 } / Float(max(1, voiced.count))).squareRoot()
        let gain = min(0.12 / max(0.01, rms), 0.65 / max(0.05, peak))
        for (i, s) in samples.enumerated() { channel[i] = s * gain }
        if !engine.isRunning {
            do { try engine.start() } catch {
                Store.log("voice engine: \(error.localizedDescription)")
                rebuild()
                do { try engine.start() } catch { return }
            }
        }
        player.play()
        player.scheduleBuffer(buffer, completionHandler: nil)
        // Timed rather than waiting on a callback, which iOS can drop if the audio route changes.
        let end = ContinuousClock.now + .seconds(Double(samples.count) / 24_000 + 0.12)
        while ContinuousClock.now < end, !stopped { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func sayWithBackup(_ text: String) async {
        guard !silent else { return }
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-GB" }.max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: "en-GB")
        #if os(iOS)
        backup.usesApplicationAudioSession = true
        #endif
        backup.speak(u)
        try? await Task.sleep(for: .milliseconds(300))
        while backup.isSpeaking, !stopped { try? await Task.sleep(for: .milliseconds(100)) }
    }
}
