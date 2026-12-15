import Foundation
import EventKit
import UserNotifications
import UIKit

/// Watches your calendar (on the phone only) and, shortly before a meeting starts, offers to take notes,
/// or starts by itself for the kinds of meeting you chose. Never uses audio to decide.
@MainActor
final class MeetingScheduler: ObservableObject {
    static let shared = MeetingScheduler()

    struct Offer: Identifiable, Equatable {
        let id: String
        let title: String
        let start: Date
        let isVideo: Bool
    }

    /// Shown as a banner in the app while it is open.
    @Published var offer: Offer?
    /// Set by the view model: start notes (with the meeting's name).
    var onStart: ((String) -> Void)?
    /// Set by the view model: is it possible to start by itself right now (the mic is available)?
    var canAutoStart: () -> Bool = { false }
    /// A notification action that arrived before the view model existed.
    static var pendingStartTitle: String?

    private let store = EKEventStore()
    private var timer: Timer?
    private var settings = NotesSettings()
    private let handledKey = "NoteOffersHandled"
    private var handled: [String] {
        get { UserDefaults.standard.stringArray(forKey: handledKey) ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(200)), forKey: handledKey) }
    }

    private static let videoHosts = ["zoom.us", "teams.microsoft", "teams.live", "meet.google", "webex", "slack.com/huddle",
                                     "facetime.apple", "whereby", "gotomeeting", "bluejeans", "around.co"]

    var hasAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestAccess() async -> Bool {
        if hasAccess { return true }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// Call when settings change and when the app starts.
    func configure(_ settings: NotesSettings) {
        self.settings = settings
        timer?.invalidate(); timer = nil
        guard settings.offerBeforeMeetings || settings.autoStart != "off" else { return }
        registerCategory()
        timer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        check()
    }

    private func registerCategory() {
        let start = UNNotificationAction(identifier: "notes.start", title: "Start notes", options: [.foreground])
        let skip = UNNotificationAction(identifier: "notes.skip", title: "Not now", options: [])
        let category = UNNotificationCategory(identifier: "NOTES_OFFER", actions: [start, skip], intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    private func isSkipped(_ title: String) -> Bool {
        let t = title.lowercased()
        return settings.skipList.contains { t.contains($0) }
    }

    func check(now: Date = Date()) {
        guard hasAccess else { return }
        let events = store.events(matching: store.predicateForEvents(withStart: now.addingTimeInterval(-15 * 60),
                                                                     end: now.addingTimeInterval(3 * 60), calendars: nil))
        for event in events.sorted(by: { $0.startDate < $1.startDate }) {
            guard !event.isAllDay, event.status != .canceled,
                  event.startDate <= now.addingTimeInterval(3 * 60), event.startDate >= now.addingTimeInterval(-15 * 60) else { continue }
            let title = event.title ?? "Meeting"
            if isSkipped(title) { continue }
            let me = event.attendees?.first(where: { $0.isCurrentUser })
            if me?.participantStatus == .declined { continue }
            let text = [event.location, event.notes, event.url?.absoluteString].compactMap { $0 }.joined(separator: " ").lowercased()
            let isVideo = Self.videoHosts.contains { text.contains($0) }
            let others = (event.attendees ?? []).filter { !$0.isCurrentUser }.count
            guard isVideo || others >= 1 else { continue }
            let key = "\(event.eventIdentifier ?? title)@\(Int(event.startDate.timeIntervalSince1970))"
            if handled.contains(key) { continue }
            handled.append(key)

            let auto = ((settings.autoStart == "all") || (settings.autoStart == "video" && isVideo)) && settings.isWorkTime(now)
            if auto, canAutoStart() {
                print("[Notes] Starting notes by itself for \"\(title)\"")
                onStart?(title)
            } else if settings.offerBeforeMeetings || auto {
                present(Offer(id: key, title: title, start: event.startDate, isVideo: isVideo), auto: auto)
            }
            return   // one at a time
        }
    }

    /// Offers notes for something that isn't on the calendar (a call that just ended).
    func offerNow(title: String) {
        present(Offer(id: "now.\(Int(Date().timeIntervalSince1970))", title: title, start: Date(), isVideo: false), auto: false)
    }

    private func present(_ offer: Offer, auto: Bool) {
        if UIApplication.shared.applicationState == .active {
            self.offer = offer
            return
        }
        let content = UNMutableNotificationContent()
        content.title = auto ? "Open the app to start meeting notes" : "Take notes for \"\(offer.title)\"?"
        content.body = "Notes are written on your iPhone from what it hears, and the audio isn't kept."
        content.sound = .default
        content.categoryIdentifier = "NOTES_OFFER"
        content.userInfo = ["title": offer.title]
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "notes.offer.\(offer.id)", content: content,
                                                                      trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
    }

    func accept(_ offer: Offer) { self.offer = nil; onStart?(offer.title) }
    func dismiss() { offer = nil }
}

/// Handles the "Start notes" button on the notification.
final class NotesNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotesNotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if let id = response.notification.request.content.userInfo["approvalID"] as? String {
            await ApprovalCenter.shared.handleNotificationAction(response.actionIdentifier, id: id)
            return
        }
        guard response.actionIdentifier == "notes.start" else { return }
        let title = response.notification.request.content.userInfo["title"] as? String ?? "Meeting"
        await MainActor.run {
            if let start = MeetingScheduler.shared.onStart { start(title) } else { MeetingScheduler.pendingStartTitle = title }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // The approval card is already on screen while the app is open.
        if notification.request.content.userInfo["approvalID"] != nil { return [] }
        return [.banner, .sound]
    }
}
