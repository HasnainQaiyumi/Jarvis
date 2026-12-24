@testable import Alden
import Core
import XCTest

/// Runs inside the real app, so a crash at launch or a missing model fails here.
final class AppTests: XCTestCase {
    func testEveryVoiceSpeaksAndTheVoiceCheckTellsThemApart() async throws {
        let synth = Synth(), reader = VoiceprintReader()
        let ready = await synth.prepare(), checks = await reader.prepare()
        XCTAssertTrue(ready); XCTAssertTrue(checks)
        var prints: [VoiceChoice: [Float]] = [:]
        for voice in VoiceChoice.allCases {
            let sound = await synth.speak(Spoken.text("Good evening, Zubair. The payment is £1,610.46, due at 2:35 p.m."), as: voice)
            XCTAssertGreaterThan(sound.count, 24_000 * 4, "\(voice)")
            XCTAssertGreaterThan(sound.map(abs).max() ?? 0, 0.1, "\(voice)")
            // 24 kHz to 16 kHz, roughly: enough for a comparison.
            let slow = (0..<(sound.count * 2 / 3)).map { sound[$0 * 3 / 2] }
            let p = await reader.read(slow)
            prints[voice] = try XCTUnwrap(p)
        }
        let gate = try VoiceGate(samples: Array(repeating: try XCTUnwrap(prints[.warm]), count: 4))
        XCTAssertTrue(gate.isOwner(prints[.warm]!))
        XCTAssertGreaterThan(gate.score(prints[.warm]!), gate.score(prints[.velvet]!) + 0.05)
    }
    @MainActor func testStartsSilentAndPrivate() {
        XCTAssertFalse(Assistant.shared.isOn)
        XCTAssertEqual(try Store.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }
    func testKeyIsStoredAndRemoved() throws {
        guard Keychain.set("test-value") else { throw XCTSkip("no keychain in an unsigned test build") }
        XCTAssertEqual(Keychain.claudeKey, "test-value")
        Keychain.set(""); XCTAssertNil(Keychain.claudeKey)
    }
}
