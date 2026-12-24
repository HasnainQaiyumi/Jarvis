import Core
import Foundation
import Security

/// Files and keys. Everything stays in the app's private folder, locked by iOS until the phone's
/// first unlock after a restart, and left out of iCloud backups.
enum Store {
    static let folder: URL = {
        var url = URL.applicationSupportDirectory.appending(path: "Alden", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()
    static let memoryFile = folder.appending(path: "memory.jsonl")
    static let voiceFile = folder.appending(path: "voiceprint.json")
    static let logFile = folder.appending(path: "health.log")

    static func loadGate() -> VoiceGate? {
        (try? Data(contentsOf: voiceFile)).flatMap { try? JSONDecoder().decode(VoiceGate.self, from: $0) }
    }
    static func save(_ gate: VoiceGate) throws {
        try JSONEncoder().encode(gate).write(to: voiceFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Plain health notes (start, stop, battery) for the locked-phone test. Never contains speech.
    static func log(_ line: String) {
        let data = Data("\(Date.now.formatted(.iso8601)) \(line)\n".utf8)
        if let size = try? FileManager.default.attributesOfItem(atPath: logFile.path)[.size] as? Int, size > 1_000_000,
            let old = try? Data(contentsOf: logFile)
        { try? old.suffix(500_000).write(to: logFile, options: .atomic) }
        if let h = try? FileHandle(forWritingTo: logFile) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: logFile)
        }
    }
}

enum Keychain {
    private static var base: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.personal.alden",
            kSecAttrAccount as String: "claude",
        ]
    }
    static var claudeKey: String? {
        var query = base, out: CFTypeRef?
        query[kSecReturnData as String] = true
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    @discardableResult static func set(_ key: String) -> Bool {
        SecItemDelete(base as CFDictionary)
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return true }
        var item = base
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
