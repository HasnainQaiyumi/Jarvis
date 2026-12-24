import AppIntents
import SwiftUI
import UserNotifications

@main
struct AldenApp: App {
    @State private var assistant = Assistant.shared
    init() { UNUserNotificationCenter.current().delegate = Taps.shared }
    var body: some Scene {
        WindowGroup { RootView().environment(assistant).preferredColorScheme(.dark) }
    }
}

/// For the Action Button, and for "Hey Siri, wake Alden". iOS only lets listening begin with the
/// app in front, so this opens it first.
struct WakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Wake Alden"
    static let description = IntentDescription("Opens Alden and starts listening.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        await Assistant.shared.start()
        return .result()
    }
}

struct NoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Take a note with Alden"
    static let description = IntentDescription("Opens Alden and starts a note.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        await Assistant.shared.start()
        if Assistant.shared.isOn, Assistant.shared.noteLength == nil { await Assistant.shared.pressNote() }
        return .result()
    }
}

struct AldenShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: WakeIntent(), phrases: ["Wake \(.applicationName)", "Start \(.applicationName)"],
                    shortTitle: "Wake Alden", systemImageName: "waveform")
        AppShortcut(intent: NoteIntent(), phrases: ["Take a note with \(.applicationName)", "Take a note in \(.applicationName)"],
                    shortTitle: "Take a note", systemImageName: "square.and.pencil")
    }
}
