@preconcurrency import AVFoundation
import FluidAudio

/// The assistant's own voices, blended for this app and shipped with it.
enum VoiceChoice: String, CaseIterable, Identifiable {
    case warm, velvet, crisp
    var id: String { rawValue }
    var file: String { "alden_\(rawValue)" }
    var pace: Float { switch self { case .warm: 0.93; case .velvet: 0.92; case .crisp: 0.97 } }
}

/// Speaks on the phone. Until the voice model has downloaded once, falls back to an iOS British voice.
@MainActor
final class Voice {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 4)
    private let room = AVAudioUnitReverb()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var kokoro: KokoroAneManager?
    private let backup = AVSpeechSynthesizer()
    private(set) var isReady = false
    private var stopped = false

    init() {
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

    func prepare() async throws {
        guard kokoro == nil else { return }
        let folder = try await KokoroAneResourceDownloader.ensureModels()
        for voice in VoiceChoice.allCases {
            let target = folder.appending(path: "\(voice.file).bin")
            guard let source = Bundle.main.url(forResource: voice.file, withExtension: "bin") else { continue }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: source, to: target)
        }
        let manager = KokoroAneManager(defaultVoice: VoiceChoice.warm.file)
        try await manager.initialize()
        kokoro = manager
        isReady = true
    }

    func say(_ text: String, as voice: VoiceChoice) async {
        stopped = false
        if let kokoro, let result = try? await kokoro.synthesizeDetailed(text: text, voice: voice.file, speed: voice.pace) {
            guard !stopped else { return }
            await play(result.samples)
        } else {
            await sayWithBackup(text)
        }
    }

    func stop() {
        stopped = true
        player.stop()
        backup.stopSpeaking(at: .immediate)
    }

    private func play(_ samples: [Float]) async {
        guard !samples.isEmpty,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
            let channel = buffer.floatChannelData?[0]
        else { return }
        buffer.frameLength = buffer.frameCapacity
        for (i, s) in samples.enumerated() { channel[i] = max(-1, min(1, s)) }
        do { if !engine.isRunning { try engine.start() } } catch {
            Store.log("voice engine: \(error.localizedDescription)")
            return
        }
        player.play()
        player.scheduleBuffer(buffer, completionHandler: nil)
        // Timed rather than waiting on a callback, which iOS can drop if the audio route changes.
        let end = ContinuousClock.now + .seconds(Double(samples.count) / 24_000 + 0.25)
        while ContinuousClock.now < end, !stopped { try? await Task.sleep(for: .milliseconds(50)) }
        player.stop()
        engine.pause()
    }

    private func sayWithBackup(_ text: String) async {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-GB" }.max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: "en-GB")
        backup.usesApplicationAudioSession = true
        backup.speak(u)
        try? await Task.sleep(for: .milliseconds(300))
        while backup.isSpeaking, !stopped { try? await Task.sleep(for: .milliseconds(100)) }
    }
}
