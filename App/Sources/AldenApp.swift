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
        // Until the microphone is on, the first words would be lost.
        let limit = Date.now.addingTimeInterval(8)
        while !Assistant.shared.ears.isRunning, Assistant.shared.isOn, Date.now < limit { try? await Task.sleep(for: .milliseconds(100)) }
        guard Assistant.shared.ears.isRunning else { return .result() }
        if Assistant.shared.isOn, Assistant.shared.noteLength == nil { await Assistant.shared.pressNote() }
        return .result()
    }
}

/// "Hey Siri, ask Alden", or a step in any shortcut. Works without opening the app. Siri doesn't check whose
/// voice it is, so the phone must be unlocked.
struct AskIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Alden"
    static let description = IntentDescription("Gives Alden a request, such as a reminder, a sum or a question about your notes.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Request", requestValueDialog: "What would you like?") var request: String

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let reply = await Assistant.shared.typed(request)
        return .result(value: reply, dialog: "\(reply)")
    }
}

struct AldenShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: WakeIntent(), phrases: ["Wake \(.applicationName)", "Start \(.applicationName)"],
                    shortTitle: "Wake Alden", systemImageName: "waveform")
        AppShortcut(intent: NoteIntent(), phrases: ["Take a note with \(.applicationName)", "Take a note in \(.applicationName)"],
                    shortTitle: "Take a note", systemImageName: "square.and.pencil")
        AppShortcut(intent: AskIntent(), phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) something"],
                    shortTitle: "Ask Alden", systemImageName: "questionmark.bubble")
    }
}
