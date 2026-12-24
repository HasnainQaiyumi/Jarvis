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

struct HomeView: View {
    @Environment(Assistant.self) private var assistant
    @State private var screen: Screen?
    enum Screen: String, Identifiable { case memory, settings; var id: String { rawValue } }

    var body: some View {
        VStack(spacing: 28) {
            HStack {
                Button("Memory", systemImage: "book.closed") { open(.memory) }
                Spacer()
                Button("Settings", systemImage: "slider.horizontal.3") { open(.settings) }
            }
            .labelStyle(.iconOnly).font(.title3).foregroundStyle(.white.opacity(0.75))
            Spacer()
            VoiceLine().frame(height: 150)
            Text(status).font(.headline).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
            VStack(spacing: 12) {
                if !assistant.lastHeard.isEmpty { Text(assistant.lastHeard).font(.body).foregroundStyle(.white.opacity(0.6)) }
                if !assistant.lastReply.isEmpty { Text(assistant.lastReply).font(.system(.title3, design: .serif)).foregroundStyle(.white) }
                if let source = assistant.lastSource {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Your words, \(source.date.formatted(.dateTime.weekday().day().month().hour().minute()))")
                                .font(.caption).foregroundStyle(Color.amber)
                            Text(source.text).font(.callout).foregroundStyle(.white.opacity(0.85)).textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading).padding(14)
                    }
                    .frame(maxHeight: 170).background(Color.panel, in: .rect(cornerRadius: 14))
                }
            }
            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            Spacer()
            Button {
                Task {
                    if assistant.state == .speaking { assistant.hush() } else if assistant.isOn { await assistant.stop() } else { await assistant.start() }
                }
            } label: {
                Text(buttonTitle).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 16)
                    .background(assistant.isOn ? Color.panel : Color.amber, in: .rect(cornerRadius: 16))
                    .foregroundStyle(assistant.isOn ? Color.white : Color.ink)
            }
        }
        .padding(24)
        .sheet(item: $screen) { s in
            NavigationStack { if s == .memory { MemoryView() } else { SettingsView() } }.preferredColorScheme(.dark)
        }
    }

    private func open(_ s: Screen) { Task { if await unlock() { screen = s } } }

    private func unlock() async -> Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "scene") != nil { return true }
        #endif
        do { return try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open your private notes") } catch LAError.passcodeNotSet {
            return true  // A phone with no passcode has nothing to check against.
        } catch { return false }
    }

    private var buttonTitle: String {
        if assistant.state == .speaking { return "Stop talking" }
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

/// A single line that moves with the voice.
struct VoiceLine: View {
    @Environment(Assistant.self) private var assistant
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var height = 0.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: calm || assistant.state == .off)) { time in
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
    private let lines = [
        "The kettle always boils faster when nobody is watching it.",
        "I would like my coffee strong and my mornings quiet.",
        "Seven green bicycles leaned against the harbour wall.",
        "Please keep my plans, my numbers and my secrets to yourself.",
        "The train to the coast leaves at a quarter past nine.",
        "Rain is only a problem if you forgot your umbrella.",
        "Three hundred and forty two steps lead up to the lighthouse.",
        "From now on, this is the only voice you answer to.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Teach \(Core.Character.name) your voice").font(.system(.largeTitle, design: .serif))
            Text("Read each sentence aloud in your normal voice, somewhere quiet. The first time may fetch Apple's speech files, so use Wi-Fi.")
                .foregroundStyle(.white.opacity(0.7))
            Spacer()
            if assistant.isEnrolling {
                switch assistant.state {
                case .preparing(let what): ProgressView(what + "…")
                case .problem(let what): Text(what).foregroundStyle(Color.amber)
                default:
                    Text(lines[min(assistant.enrolCount, lines.count - 1)]).font(.system(.title, design: .serif))
                    ProgressView(value: Double(assistant.enrolCount), total: Double(Assistant.enrolTarget))
                    Text(assistant.enrolProblem ?? "\(assistant.enrolCount) of \(Assistant.enrolTarget)").foregroundStyle(.white.opacity(0.7))
                }
            }
            Spacer()
            Button { Task { if assistant.isEnrolling { await assistant.stop() } else { await assistant.beginEnrolment() } } } label: {
                Text(assistant.isEnrolling ? "Cancel" : "Begin").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 16)
                    .background(assistant.isEnrolling ? Color.panel : Color.amber, in: .rect(cornerRadius: 16))
                    .foregroundStyle(assistant.isEnrolling ? Color.white : Color.ink)
            }
        }
        .foregroundStyle(.white).padding(24)
    }
}

struct MemoryView: View {
    @Environment(Assistant.self) private var assistant
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var confirming = false

    var body: some View {
        let notes = assistant.notes(matching: search), people = assistant.people(), dictated = assistant.dictated()
        List {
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
            Section(search.isEmpty ? "Recent" : "Matches") {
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
        }
        .searchable(text: $search)
        .navigationTitle("Memory")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            ToolbarItem(placement: .destructiveAction) { Button("Erase all", role: .destructive) { confirming = true } }
        }
        .confirmationDialog("Erase every memory? This can't be undone.", isPresented: $confirming, titleVisibility: .visible) {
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

    var body: some View {
        @Bindable var a = assistant
        Form {
            Section("Voice") {
                Picker("Voice", selection: $a.voiceChoice) { ForEach(VoiceChoice.allCases) { Text($0.rawValue.capitalized).tag($0) } }
                Button("Hear it") { Task { await assistant.speak("Good evening. Everything is in order, which I find mildly suspicious.") } }
                    .disabled(!assistant.isOn)
                Button("Teach my voice again") { dismiss(); Task { await assistant.beginEnrolment() } }
                Picker("Voice check", selection: $a.strictness) { Text("Relaxed").tag(-1); Text("Normal").tag(0); Text("Strict").tag(1) }
                LabeledContent("Other voices ignored", value: "\(assistant.ignoredVoices)")
            }
            Section {
                ShareLink("Back up memories", item: Store.memoryFile).disabled(!FileManager.default.fileExists(atPath: Store.memoryFile.path))
                Button("Restore a backup") { choosing = true }
                if let restored { Text(restored).foregroundStyle(.secondary) }
            } header: { Text("Backup") } footer: { Text("Deleting the app deletes its memories, so save a copy now and then. Anyone with the backup file can read it.") }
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
                if let problem = Brain.problem { Text(problem).foregroundStyle(Color.amber) } else { Text("Offline thinking is ready") }
                if FileManager.default.fileExists(atPath: Store.logFile.path) { ShareLink("Share health log", item: Store.logFile) }
            } header: { Text("Health") } footer: { Text("The log holds times, battery and errors. It never contains speech.") }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
            do {
                let n = try assistant.restore(from: result.get())
                restored = n == 0 ? "Everything in that backup is already here." : "Restored \(n) memories."
            } catch { restored = "That file isn't an Alden backup." }
        }
        .navigationTitle("Settings")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}
