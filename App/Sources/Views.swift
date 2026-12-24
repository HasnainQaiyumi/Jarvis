import Core
import LocalAuthentication
import SwiftUI

extension Color {
    static let ink = Color(red: 0.055, green: 0.06, blue: 0.075)
    static let panel = Color(red: 0.10, green: 0.11, blue: 0.13)
    static let amber = Color(red: 0.96, green: 0.70, blue: 0.36)
}

struct RootView: View {
    @Environment(Assistant.self) private var assistant
    @Environment(\.scenePhase) private var phase
    var body: some View {
        ZStack {
            Color.ink.ignoresSafeArea()
            if assistant.gate == nil || assistant.isEnrolling { EnrolView() } else { HomeView() }
        }
        .tint(.amber)
        .onChange(of: phase, initial: true) { if phase == .active { Task { await assistant.cameToFront() } } }
        #if DEBUG
        .onAppear { if let scene = UserDefaults.standard.string(forKey: "scene") { assistant.show(scene) } }
        #endif
    }
}

/// Face ID, or the passcode.
@MainActor func unlock(_ reason: String) async -> Bool {
    #if DEBUG
    if UserDefaults.standard.string(forKey: "scene") != nil { return true }
    #endif
    do { return try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) } catch LAError.passcodeNotSet {
        return true  // A phone with no passcode has nothing to check against.
    } catch { return false }
}

struct HomeView: View {
    @Environment(Assistant.self) private var assistant
    @Environment(\.scenePhase) private var phase
    @State private var screen: Screen?
    enum Screen: String, Identifiable { case memory, settings; var id: String { rawValue } }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button("Memory", systemImage: "book.closed") { open(.memory) }.frame(width: 48, height: 48)
                Spacer()
                Button("Settings", systemImage: "slider.horizontal.3") { open(.settings) }.frame(width: 48, height: 48)
            }
            .labelStyle(.iconOnly).font(.title2).foregroundStyle(.white.opacity(0.8)).padding(.horizontal, -12)
            GeometryReader { space in
                ScrollView {
                    VStack(spacing: 22) {
                        VoiceLine().frame(height: 140)
                        Text(status).font(.headline).foregroundStyle(.white.opacity(0.8))
                        if quiet { suggestions }
                        // Not in the app switcher, where anyone could read it.
                        if phase == .active {
                            if !assistant.lastHeard.isEmpty { Text(assistant.lastHeard).foregroundStyle(.white.opacity(0.65)) }
                            if !assistant.lastReply.isEmpty { Text(assistant.lastReply).font(.system(.title2, design: .serif)).foregroundStyle(.white) }
                            if let source = assistant.lastSource { SourceCard(source: source) }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: space.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            if assistant.isOn, assistant.state == .listening {
                BigButton(title: assistant.noteLength == nil ? "Take a note" : "End note", filled: assistant.noteLength != nil) { await assistant.pressNote() }
            }
            if case .problem = assistant.state {
                BigButton(title: "Open iPhone Settings", filled: false) { if let url = URL(string: UIApplication.openSettingsURLString) { await UIApplication.shared.open(url) } }
            }
            BigButton(title: buttonTitle, filled: !assistant.isOn || problem) {
                if assistant.state == .speaking { assistant.hush() } else if assistant.isOn, !problem { await assistant.stop() } else { await assistant.start() }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 12)
        .sheet(item: $screen) { s in
            NavigationStack { if s == .memory { MemoryView() } else { SettingsView() } }.preferredColorScheme(.dark)
                // Hidden in the app switcher, and closed on leaving, so Face ID is asked for each time.
                .overlay { if phase != .active { Color.ink.ignoresSafeArea() } }
        }
        .onChange(of: phase) { if phase == .background { screen = nil } }
    }

    private var quiet: Bool { assistant.state == .listening && assistant.noteLength == nil && assistant.lastReply.isEmpty && assistant.hint == nil }
    private var problem: Bool { if case .problem = assistant.state { true } else { false } }
    private var suggestions: some View {
        VStack(spacing: 8) {
            ForEach(["“Alden, remember my car is on level three”", "“Alden, remind me to call Sara at 5”", "“Alden, what did I say yesterday?”"], id: \.self) { Text($0) }
        }
        .font(.system(.body, design: .serif)).foregroundStyle(.white.opacity(0.6))
    }

    private func open(_ s: Screen) { Task { if await unlock("Open your private notes") { screen = s } } }

    private var buttonTitle: String {
        if assistant.state == .speaking { return "Stop talking" }
        if problem { return "Try again" }
        return assistant.isOn ? "Stop listening" : "Start listening"
    }
    private var status: String {
        if let n = assistant.noteLength, assistant.state == .listening {
            return assistant.hint ?? "Taking a note: \(n) \(n == 1 ? "sentence" : "sentences") saved. Say “end note” to finish."
        }
        return general
    }
    private var general: String {
        switch assistant.state {
        case .off: "Not listening"
        case .preparing(let what): what + "…"
        case .listening: assistant.hint ?? "Listening. Say “\(Core.Character.name)” and ask."
        case .thinking: "Thinking…"
        case .speaking: "Speaking"
        case .problem(let what): what
        }
    }
}

struct BigButton: View {
    let title: String
    let filled: Bool
    let action: () async -> Void
    var body: some View {
        Button { Task { await action() } } label: {
            Text(title).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 16)
                .background(filled ? Color.amber : Color.panel, in: .rect(cornerRadius: 16))
                .foregroundStyle(filled ? Color.ink : Color.white)
        }
    }
}

/// The owner's own words behind an answer.
struct SourceCard: View {
    let source: Recollection
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Your words, \(source.date.formatted(.dateTime.weekday().day().month().hour().minute()))").font(.footnote).foregroundStyle(Color.amber)
            Text(source.text).font(.callout).foregroundStyle(.white.opacity(0.9)).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading).padding(14)
        .background(Color.panel, in: .rect(cornerRadius: 14))
    }
}

/// A single line that moves with the voice.
struct VoiceLine: View {
    @Environment(Assistant.self) private var assistant
    @Environment(\.accessibilityReduceMotion) private var calm
    private var resting: Bool { switch assistant.state { case .off, .problem: true; default: false } }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: calm || resting)) { time in
            Canvas { ctx, size in
                let t = calm ? 0 : time.date.timeIntervalSinceReferenceDate
                let energy: Double = switch assistant.state {
                case .listening: min(1, 0.06 + Double(assistant.loudness) * 7)
                case .speaking: 0.45 + 0.25 * sin(t * 5.3) * sin(t * 2.1)
                case .thinking, .preparing: 0.16
                default: 0.02
                }
                for layer in 0..<3 {
                    var path = Path()
                    for x in stride(from: 0.0, through: size.width, by: 3) {
                        let p = x / size.width, edge = pow(sin(p * .pi), 2)
                        let y = sin(p * (9 + Double(layer) * 4) + t * (2.2 + Double(layer) * 0.7)) * edge * energy * size.height * 0.45
                        let point = CGPoint(x: x, y: size.height / 2 + y)
                        if x == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    ctx.stroke(path, with: .color(.amber.opacity([1, 0.4, 0.18][layer])), lineWidth: [2.5, 1.5, 1][layer])
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct EnrolView: View {
    @Environment(Assistant.self) private var assistant
    var body: some View {
        VStack(spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Teach \(Core.Character.name) your voice").font(.system(.largeTitle, design: .serif))
                    Text("Read each sentence aloud in your normal voice, somewhere quiet. The first time may fetch Apple's speech files, so use Wi-Fi.")
                        .foregroundStyle(.white.opacity(0.75))
                    if assistant.isEnrolling {
                        switch assistant.state {
                        case .preparing(let what): ProgressView(what + "…").padding(.top, 60)
                        case .problem(let what): Text(what).foregroundStyle(Color.amber).padding(.top, 60)
                        default:
                            Text(Assistant.enrolLines[min(assistant.enrolCount, Assistant.enrolLines.count - 1)]).font(.system(.title, design: .serif)).padding(.top, 60)
                            ProgressView(value: Double(assistant.enrolCount), total: Double(Assistant.enrolTarget)).accessibilityLabel("Sentences read")
                            Text(assistant.enrolProblem ?? "\(assistant.enrolCount) of \(Assistant.enrolTarget)").foregroundStyle(.white.opacity(0.75))
                        }
                    } else {
                        VoiceLine().frame(height: 140).padding(.top, 60)
                    }
                }
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            if !assistant.isEnrolling {
                Button("I have a backup to restore") { choosing = true }.font(.callout).frame(minHeight: 44)
                if let restored { Text(restored).font(.callout) }
            }
            BigButton(title: assistant.isEnrolling ? "Cancel" : "Begin", filled: !assistant.isEnrolling) {
                if assistant.isEnrolling { await assistant.stop() } else {
                    // With memories here already, not just anyone may become the owner.
                    if FileManager.default.fileExists(atPath: Store.memoryFile.path), await !unlock("Teach Alden a voice") { return }
                    await assistant.beginEnrolment()
                }
            }
        }
        .foregroundStyle(.white).padding(24)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
            do { restored = "Restored \(try assistant.restore(from: result.get())) memories." } catch { restored = "That file isn't an Alden backup." }
        }
    }
    @State private var choosing = false
    @State private var restored: String?
}

struct MemoryView: View {
    @Environment(Assistant.self) private var assistant
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var confirming = false

    var body: some View {
        let coming = assistant.comingReminders(), notes = assistant.notes(matching: search), people = assistant.people(), dictated = assistant.dictated()
        List {
            if search.isEmpty, !coming.isEmpty {
                Section("Coming up") {
                    ForEach(coming) { r in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.text.isEmpty ? r.kind.rawValue.capitalized : r.text.prefix(1).uppercased() + r.text.dropFirst())
                            Text(Clock.say(r.next(after: .now) ?? r.date) + (r.repeats.map { ", " + $0.name } ?? "")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { rows in rows.map { coming[$0].id }.forEach(assistant.cancelReminder) }
                }
            }
            if search.isEmpty, !dictated.isEmpty {
                Section("Notes") {
                    ForEach(dictated) { n in
                        NavigationLink { NoteView(note: n) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(n.text).lineLimit(2)
                                Text(n.date, format: .dateTime.weekday().day().month().hour().minute()).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { rows in assistant.forget(Set(rows.flatMap { dictated[$0].ids })) }
                }
            }
            if search.isEmpty, !people.isEmpty {
                Section("People") {
                    ForEach(people) { p in LabeledContent(p.name, value: p.relation ?? "") }
                }
            }
            Section(search.isEmpty ? "Things you've said" : "Matches") {
                if notes.isEmpty { Text(search.isEmpty ? "Nothing yet. Say “\(Core.Character.name), remember that…”" : "No matches").foregroundStyle(.secondary) }
                ForEach(notes) { n in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(n.text)
                        if let r = n.reply { Text(r).font(.callout).foregroundStyle(.secondary) }
                        Text(n.date, format: .dateTime.day().month().hour().minute()).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { rows in assistant.forget(Set(rows.map { notes[$0].id })) }
            }
            if search.isEmpty { Section { Button("Erase every memory", role: .destructive) { confirming = true } } }
        }
        .searchable(text: $search)
        .navigationTitle("Memory")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .confirmationDialog(Backup.folderName == nil ? "Erase every memory? Reminders stay. This can't be undone." : "Erase every memory, and the daily backup? Reminders stay. This can't be undone.", isPresented: $confirming, titleVisibility: .visible) {
            Button("Erase everything", role: .destructive) { assistant.forgetEverything() }
        }
        .onAppear { assistant.openMemory() }
    }
}

struct NoteView: View {
    let note: Recollection
    var body: some View {
        ScrollView {
            Text(note.text).font(.system(.body, design: .serif)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
        .navigationTitle(note.date.formatted(.dateTime.day().month().hour().minute()))
        .toolbar { ShareLink(item: note.text) }
    }
}

struct SettingsView: View {
    @Environment(Assistant.self) private var assistant
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var hasKey = Keychain.claudeKey != nil
    @State private var choosing = false
    @State private var restored: String?
    @State private var folder = Backup.folderName
    @State private var picking = Picking.file
    private enum Picking { case file, folder }

    var body: some View {
        @Bindable var a = assistant
        Form {
            Section {
                Picker("Voice", selection: $a.voiceChoice) { ForEach(VoiceChoice.allCases) { Text($0.rawValue.capitalized).tag($0) } }
                Button("Hear it") { Task { await assistant.speak("Good evening. Everything is in order, which I find mildly suspicious.") } }
                    .disabled(!assistant.isOn)
                Button("Teach my voice again") { dismiss(); Task { await assistant.beginEnrolment() } }
                Picker("Voice check", selection: $a.strictness) { Text("Relaxed").tag(-1); Text("Normal").tag(0); Text("Strict").tag(1) }
                LabeledContent("Other voices ignored", value: "\(assistant.ignoredVoices)")
                Toggle("Let me interrupt", isOn: $a.talkOver)
            } header: { Text("Voice") } footer: { Text("Say “\(Core.Character.name), stop” or ask something else while it's talking. Turn this off if it ever interrupts itself.") }
            Section {
                Text("Hold the Action button, once you've set it to Wake Alden in the iPhone's Settings.")
                Text("Say “Hey Siri, wake Alden”, “Hey Siri, take a note with Alden” or “Hey Siri, ask Alden”.")
                Text("In Shortcuts, add an automation that runs Wake Alden, such as when you start charging or leave home.")
            } header: { Text("Ways to wake me") } footer: { Text("iOS stops every app after a restart, or when you swipe it away. These bring it back.") }
            Section {
                Text("1. In Shortcuts, tap + and search for ChatGPT.\n2. Choose its voice action.\n3. Name the shortcut “\(Reach.shortcut)”.")
                Button("Try it") { Task { if let action = await assistant.reach.handOver().action { await action() } } }
            } header: { Text("ChatGPT's voice") } footer: { Text("Then say “\(Core.Character.name), talk to ChatGPT”. That conversation belongs to ChatGPT: it can't see your memories, and I can't hear while it has the microphone.") }
            Section {
                if let name = folder {
                    LabeledContent("Saved daily in", value: name)
                    LabeledContent("Last saved", value: Backup.last?.formatted(.relative(presentation: .named)) ?? "Not yet")
                    if Backup.isLate { Text("The last backup didn't work. Choose the folder again.").foregroundStyle(Color.amber) }
                    Button("Stop daily backups", role: .destructive) { Backup.forget(); folder = nil }
                } else {
                    Button("Back up daily to a folder") { picking = .folder; choosing = true }
                }
                ShareLink("Back up memories", item: Store.memoryFile).disabled(!FileManager.default.fileExists(atPath: Store.memoryFile.path))
                Button("Restore a backup") { picking = .file; choosing = true }
                if let restored { Text(restored).foregroundStyle(.secondary) }
            } header: { Text("Backup") } footer: { Text("Deleting the app deletes its memories, but not a backup in a folder you chose. Reminders aren't included. Anyone with the backup file can read it.") }
            Section {
                Toggle("Learn from what I say", isOn: $a.learns)
            } footer: { Text("Saves your own sentences as text. Other people's words and all sound are thrown away.") }
            Section {
                Toggle("Allow online questions", isOn: $a.allowOnline)
                if hasKey {
                    Button("Remove Claude key", role: .destructive) { Keychain.set(""); hasKey = false }
                } else {
                    SecureField("Claude API key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Save key") { hasKey = Keychain.set(key) && !key.isEmpty; key = "" }.disabled(key.isEmpty)
                }
            } header: { Text("Internet") } footer: { Text("Only the question is sent to Claude, never your memories. Claude charges your API account for each question.") }
            Section {
                if let date = Expiry.date { LabeledContent("Refresh by", value: date.formatted(.dateTime.weekday().day().month().hour().minute())) }
                if let problem = Brain.problem { Text(problem).foregroundStyle(Color.amber) } else { Text("Offline thinking is ready") }
                if FileManager.default.fileExists(atPath: Store.logFile.path) { ShareLink("Share health log", item: Store.logFile) }
            } header: { Text("Health") } footer: { Text("The log holds times, battery, errors and voice check scores. It never contains your words.") }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: picking == .folder ? [.folder] : [.data]) { result in
            if picking == .folder {
                Task {
                    do {
                        let url = try result.get(), n = try await assistant.backUp(to: url)
                        folder = url.lastPathComponent
                        restored = n == 0 ? "Daily backups are on." : "Daily backups are on. I also brought back \(n) memories saved there."
                    } catch { restored = "I couldn't use that folder. Try another, such as one in iCloud Drive." }
                }
                return
            }
            do {
                let n = try assistant.restore(from: result.get())
                restored = n == 0 ? "Everything in that backup is already here." : "Restored \(n) memories."
            } catch { restored = "That file isn't an Alden backup." }
        }
        .navigationTitle("Settings")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}
