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
    var open: (URL, String) async -> Void = { await Reach.go($0, $1) }

    /// What to say, and what to do once it's been said.
    func plan(_ request: ContactRequest, people: [Person]) async -> (reply: String, action: (() async -> Void)?) {
        let (wanted, message): (String, String?) = switch request { case .call(let who): (who, nil); case .message(let who, let text): (who, text) }
        let found: Contact
        if let number = ContactRequest.number(wanted) { found = Contact(name: wanted, number: number) } else {
            guard let all = await contacts() else { return ("I need to see your contacts for that. Turn it on in the iPhone's Settings, under Apps, Alden.", nil) }
            var names = ContactRequest.pick(wanted, from: all.map(\.name))
            // "My sister" may be saved as Sara.
            if names.isEmpty, let person = people.first(where: { $0.relation?.lowercased() == wanted.lowercased() }) { names = ContactRequest.pick(person.name, from: all.map(\.name)) }
            guard let name = names.first, let one = all.first(where: { $0.name == name }) else { return ("I can't find \(wanted) in your contacts.", nil) }
            guard names.count == 1 else { return ("I have \(names.prefix(4).formatted(.list(type: .or))). Say it again with the full name.", nil) }
            found = one
        }
        let number = found.number.filter { $0.isNumber || $0 == "+" }
        var link = "tel:\(number)"
        if let message {
            let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            link = "sms:\(number)" + (message.isEmpty ? "" : "&body=\(message.addingPercentEncoding(withAllowedCharacters: safe) ?? "")")
        }
        guard let url = URL(string: link) else { return ("That number doesn't look right.", nil) }
        let label = message == nil ? "Call \(found.name)" : "Message \(found.name)"
        let front = UIApplication.shared.applicationState == .active, open = open
        let reply = message == nil ? (front ? "Calling \(found.name)." : "Tap the notification to call \(found.name).")
            : (front ? "Here's the message to \(found.name). Press send if it's right." : "Tap the notification to send it to \(found.name).")
        return (reply, { await open(url, label) })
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
        content.title = label; content.body = "Tap to continue."; content.userInfo = ["link": url.absoluteString]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "reach", content: content, trigger: nil))
    }
}

/// Shows notifications while the app is open, and carries out a tapped one.
final class Taps: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Taps()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound, .list] }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        guard let link = r.notification.request.content.userInfo["link"] as? String, let url = URL(string: link), ["tel", "sms"].contains(url.scheme) else { return }
        _ = await MainActor.run { Task { await UIApplication.shared.open(url) } }
    }
}
