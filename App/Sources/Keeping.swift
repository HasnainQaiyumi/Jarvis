import Core
import Foundation
import UserNotifications

/// A copy of the memories in a folder the owner chose, refreshed daily. It survives deleting the app.
enum Backup {
    private static var defaults: UserDefaults { .standard }
    static let fileName = "Alden memories.jsonl"
    static var last: Date? { defaults.object(forKey: "backupDate") as? Date }
    static var folderName: String? { defaults.data(forKey: "backupFolder") == nil ? nil : folder()?.lastPathComponent ?? "a folder I can't find" }
    /// The last attempt failed, or it's been too long.
    static var isLate: Bool { folderName != nil && (defaults.bool(forKey: "backupFailed") || (last ?? .now) < .now - 3 * 86_400) }

    private static func folder() -> URL? {
        guard let mark = defaults.data(forKey: "backupFolder") else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: mark, bookmarkDataIsStale: &stale) else { return nil }
        if stale { try? remember(url) }
        return url
    }
    private static func remember(_ url: URL) throws {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        defaults.set(try url.bookmarkData(), forKey: "backupFolder")
    }

    /// A backup, unless it's far too big to be one.
    static func read(_ file: URL) throws -> Data {
        if let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 50_000_000 { throw CocoaError(.fileReadTooLarge) }
        return try Data(contentsOf: file)
    }

    /// Any backup already in the folder is handed back first, so a fresh install can't overwrite it.
    static func choose(_ url: URL) throws -> Data? {
        try remember(url)
        defaults.removeObject(forKey: "backupDate")
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        let file = url.appending(path: fileName)
        var found: Data?, problem: NSError?, failure: Error?
        NSFileCoordinator().coordinate(readingItemAt: file, error: &problem) { at in
            do { found = try read(at) } catch CocoaError.fileReadNoSuchFile { found = nil } catch { failure = error }
        }
        // There but unreadable, such as not yet downloaded from iCloud: better to stop than replace it.
        if let failure = failure ?? problem { forget(); throw failure }
        return found
    }
    static func forget() { defaults.removeObject(forKey: "backupFolder"); defaults.removeObject(forKey: "backupDate") }

    static func runIfDue(now: Bool = false) {
        guard now || (last ?? .distantPast) < .now - 20 * 3_600, let folder = folder(), FileManager.default.fileExists(atPath: Store.memoryFile.path) else { return }
        let from = Store.memoryFile
        Task.detached(priority: .utility) {
            let open = folder.startAccessingSecurityScopedResource()
            defer { if open { folder.stopAccessingSecurityScopedResource() } }
            var problem: NSError?, saved = false
            NSFileCoordinator().coordinate(writingItemAt: folder.appending(path: fileName), options: .forReplacing, error: &problem) { at in
                saved = (try? Data(contentsOf: from).write(to: at, options: .atomic)) != nil
            }
            UserDefaults.standard.set(!saved, forKey: "backupFailed")
            if saved { UserDefaults.standard.set(Date.now, forKey: "backupDate") }
            Store.log(saved ? "backed up" : "backup failed")
        }
    }
}

/// A sideloaded app stops opening when its signature runs out: 7 days with a free Apple ID.
enum Expiry {
    static let date: Date? = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }.flatMap(Signing.expiry)

    static func warn() {
        guard let date, date.addingTimeInterval(-86_400) > .now else { return }
        let content = UNMutableNotificationContent()
        content.title = "Refresh Alden by \(date.formatted(.dateTime.weekday(.wide).hour().minute()))"
        content.body = "After that it won't open until you refresh it in your sideloading app. Don't delete it: your memories stay safe."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "expiry", content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: date.addingTimeInterval(-86_400).timeIntervalSinceNow, repeats: false)))
    }
}
