import Foundation
import UserNotifications

/// Things the assistant asks this phone to do (through the server's phone_action tool): a notification, a reminder,
/// a calendar event or a note. Off until the user turns it on in Settings, and each result goes back to the assistant.
@MainActor
enum PhoneActions {
    static func perform(_ action: [String: Any], config: ClaudeConfig) async -> (ok: Bool, message: String) {
        guard config.allowPhoneActions else { return (false, "The user has not turned on phone actions in this app's settings.") }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ key: String) -> Date? { (action[key] as? String).flatMap { iso.date(from: $0) } }

        switch action["kind"] as? String {
        case "notify":
            let content = UNMutableNotificationContent()
            content.title = action["title"] as? String ?? config.assistantName
            content.body = action["body"] as? String ?? ""
            content.sound = .default
            content.threadIdentifier = "assistant"
            do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "assistant.\(UUID().uuidString)", content: content, trigger: nil)); return (true, "notification sent") }
            catch { return (false, "notifications are not allowed for this app") }
        case "reminder":
            let title = action["title"] as? String ?? ""
            let due = date("due")
            let saved = await AppleSync.shared.addReminder(title: title, due: due, hasTime: due != nil)
            return saved ? (true, "reminder added") : (false, "could not add the reminder (Reminders access may be off)")
        case "event":
            guard let start = date("start") else { return (false, "bad start time") }
            let saved = await AppleSync.shared.addEvent(title: action["title"] as? String ?? "", start: start, minutes: action["minutes"] as? Int ?? 60, allDay: false)
            return saved ? (true, "event added to the calendar") : (false, "could not add the event (Calendar access may be off)")
        case "note":
            let saved = await IntentChannel.note(action["text"] as? String ?? "")
            return (true, saved ? "note saved" : "note queued until the Mac is reachable")
        default:
            return (false, "unknown action")
        }
    }
}
