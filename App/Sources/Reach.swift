import Contacts
import Core
import UIKit
import UserNotifications

/// Calls and messages. iOS asks before a call goes out, and Messages waits for the owner to press Send.
@MainActor
struct Reach {
    struct Contact: Sendable { let name: String; let number: String }

    /// Everyone in Contacts with a number, or nil if not allowed to look. Replaced in tests.
    var contacts: () async -> [Contact]? = { await Reach.read() }
    var asksFirst: () -> Bool = { CNContactStore.authorizationStatus(for: .contacts) == .notDetermined }
    var limited: () -> Bool = { CNContactStore.authorizationStatus(for: .contacts) == .limited }
    var open: (URL, String) async -> Void = { await Reach.go($0, $1) }

    /// What to say, and what to do once it's been said.
    func plan(_ request: ContactRequest, people: [Person]) async -> (reply: String, action: (() async -> Void)?) {
        let (wanted, message): (String, String?) = switch request { case .call(let who): (who, nil); case .message(let who, let text): (who, text) }
        let found: Contact
        if let number = ContactRequest.number(wanted) { found = Contact(name: wanted, number: number) } else {
            // With the screen off nobody could answer iOS's question, and this would wait for ever.
            if asksFirst(), UIApplication.shared.applicationState != .active { return ("I need to ask to see your contacts first. Open me and say that again.", nil) }
            guard let all = await contacts() else { return ("I need to see your contacts for that. Turn it on in the iPhone's Settings, under Apps, Alden.", nil) }
            var names = ContactRequest.pick(wanted, from: all.map(\.name))
            // "My sister" may be saved as Sara.
            if names.isEmpty, let person = people.first(where: { $0.relation?.lowercased() == wanted.lowercased() }) { names = ContactRequest.pick(person.name, from: all.map(\.name)) }
            // The same person may be saved twice, or have a nickname too.
            var numbers = Set<String>()
            let matches = all.filter { names.contains($0.name) }.filter { numbers.insert(Self.dialled($0.number)).inserted }
            guard let one = matches.first else {
                return (limited() ? "I can't find \(wanted). I can only see some of your contacts; you can allow them all in the iPhone's Settings." : "I can't find \(wanted) in your contacts.", nil)
            }
            guard matches.count == 1 else {
                let different = Set(matches.map(\.name)).sorted()
                guard different.count > 1 else { return ("There are \(matches.count) contacts called \(one.name), so I can't tell which you mean.", nil) }
                return ("I have \(different.prefix(4).formatted(.list(type: .or))). Say it again with the full name.", nil)
            }
            found = one
        }
        let number = Self.dialled(found.number)
        guard !number.isEmpty else { return ("That number doesn't look right.", nil) }
        var link = "tel:\(number)"
        if let message {
            let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            link = "sms:\(number)" + (message.isEmpty ? "" : "&body=\(message.addingPercentEncoding(withAllowedCharacters: safe) ?? "")")
        }
        guard let url = URL(string: link) else { return ("That number doesn't look right.", nil) }
        let label = message == nil ? "Call \(found.name)" : "Message \(found.name)"
        let front = UIApplication.shared.applicationState == .active, open = open
        if !front, await UNUserNotificationCenter.current().notificationSettings().authorizationStatus != .authorized { return ("With the screen off I need notifications for that. Open me and ask again.", nil) }
        let reply = message == nil ? (front ? "Calling \(found.name)." : "Tap the notification to call \(found.name).")
            : (front ? "Here's the message to \(found.name). Press send if it's right." : "Tap the notification to send it to \(found.name).")
        return (reply, { await open(url, label) })
    }

    /// ChatGPT's own voice can only run inside ChatGPT, so this opens it there, through a shortcut the owner makes once.
    static let shortcut = "Talk to ChatGPT"
    func handOver() async -> (reply: String, action: (() async -> Void)?) {
        guard let name = Self.shortcut.addingPercentEncoding(withAllowedCharacters: .alphanumerics), let url = URL(string: "shortcuts://run-shortcut?name=\(name)") else { return ("I can't open that.", nil) }
        let front = UIApplication.shared.applicationState == .active, open = open
        if !front, await UNUserNotificationCenter.current().notificationSettings().authorizationStatus != .authorized { return ("With the screen off I need notifications for that. Open me and ask again.", nil) }
        return (front ? "Handing you over." : "Tap the notification and I'll hand you over.", { await open(url, "Talk to ChatGPT") })
    }

    /// Plain digits. An extension is left off, or it would run into the number itself.
    static func dialled(_ s: String) -> String {
        s.prefix { !$0.isLetter && !",;#*".contains($0) }.compactMap { $0 == "+" ? "+" : $0.wholeNumberValue.map(String.init) }.joined()
    }

    private static func read() async -> [Contact]? {
        let store = CNContactStore()
        guard (try? await store.requestAccess(for: .contacts)) == true else { return nil }
        return await Task.detached {
            let keys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactNicknameKey as CNKeyDescriptor]
            var out: [Contact] = []
            try? CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
                let mobile = c.phoneNumbers.first { [CNLabelPhoneNumberiPhone, CNLabelPhoneNumberMobile, CNLabelPhoneNumberMain].contains($0.label ?? "") } ?? c.phoneNumbers.first
                guard let number = mobile?.value.stringValue else { return }
                if let name = CNContactFormatter.string(from: c, style: .fullName) { out.append(Contact(name: name, number: number)) }
                if !c.nickname.isEmpty { out.append(Contact(name: c.nickname, number: number)) }
            }
            return out
        }.value
    }

    /// iOS won't let an app open a call from the background, so there it becomes a notification to tap.
    private static func go(_ url: URL, _ label: String) async {
        if UIApplication.shared.applicationState == .active { await UIApplication.shared.open(url); return }
        let content = UNMutableNotificationContent()
        content.title = label; content.body = "Tap to continue."; content.sound = .default; content.userInfo = ["link": url.absoluteString]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "reach", content: content, trigger: nil))
    }
}

/// Shows notifications while the app is open, and carries out a tapped one.
final class Taps: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = Taps()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound, .list] }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        guard let link = r.notification.request.content.userInfo["link"] as? String, let url = URL(string: link), ["tel", "sms", "shortcuts"].contains(url.scheme) else { return }
        _ = await MainActor.run { Task { await UIApplication.shared.open(url) } }
    }
}
