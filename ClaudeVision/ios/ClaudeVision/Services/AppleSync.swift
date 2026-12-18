import Foundation
import EventKit

/// Reminders and Calendar on this iPhone, through Apple's own EventKit. Everything stays on the phone and in
/// the user's iCloud, so Siri, the Reminders and Calendar apps and other Apple devices see it too.
@MainActor
final class AppleSync {
    static let shared = AppleSync()
    private let store = EKEventStore()
    private func listName(_ agent: String) -> String { "Vision Agent - \(agent.isEmpty ? "Claude" : agent)" }

    // MARK: Access

    func remindersAccess() async -> Bool {
        if EKEventStore.authorizationStatus(for: .reminder) == .fullAccess { return true }
        return (try? await store.requestFullAccessToReminders()) ?? false
    }

    func calendarAccess() async -> Bool {
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess { return true }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    // MARK: Reminders

    /// The "Vision Agent - Claude" list (named after the assistant), created in the default Reminders account on first use.
    private func agentList(_ agent: String) -> EKCalendar? {
        let name = listName(agent)
        if let existing = store.calendars(for: .reminder).first(where: { $0.title == name }) { return existing }
        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = name
        guard let source = store.defaultCalendarForNewReminders()?.source ?? store.sources.first(where: { $0.sourceType == .calDAV }) else { return nil }
        list.source = source
        do { try store.saveCalendar(list, commit: true); return list } catch { print("[Apple] Could not create the Reminders list: \(error.localizedDescription)"); return nil }
    }

    /// Action items from a meeting, in the assistant's list, each noting which meeting it came from.
    func addActionItems(_ items: [String], from meeting: String, agent: String) async -> Int {
        guard await remindersAccess(), let list = agentList(agent) else { return 0 }
        var added = 0
        for item in items.prefix(15) {
            let r = EKReminder(eventStore: store)
            r.title = String(item.prefix(200))
            r.notes = "From meeting notes: \(meeting)"
            r.calendar = list
            do { try store.save(r, commit: false); added += 1 } catch { print("[Apple] Reminder failed: \(error.localizedDescription)") }
        }
        try? store.commit()
        return added
    }

    /// "Remind me to ...": in your default Reminders list, so it shows up where you already look.
    func addReminder(title: String, due: Date?, hasTime: Bool) async -> Bool {
        guard await remindersAccess(), let list = store.defaultCalendarForNewReminders() ?? agentList("Claude") else { return false }
        let r = EKReminder(eventStore: store)
        r.title = title
        r.calendar = list
        if let due {
            let parts: Set<Calendar.Component> = hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
            r.dueDateComponents = Calendar.current.dateComponents(parts, from: due)
            if hasTime { r.addAlarm(EKAlarm(absoluteDate: due)) }
        }
        do { try store.save(r, commit: true); return true } catch { print("[Apple] Reminder failed: \(error.localizedDescription)"); return false }
    }

    /// "Remind me to ... when I get home": iOS watches the place itself, so it works with the app closed.
    func addPlaceReminder(title: String, placeName: String, latitude: Double, longitude: Double, radius: Double, arrive: Bool) async -> Bool {
        guard await remindersAccess(), let list = store.defaultCalendarForNewReminders() ?? agentList("Claude") else { return false }
        let r = EKReminder(eventStore: store)
        r.title = title
        r.calendar = list
        let place = EKStructuredLocation(title: placeName)
        place.geoLocation = CLLocation(latitude: latitude, longitude: longitude)
        place.radius = max(100, radius)
        let alarm = EKAlarm()
        alarm.structuredLocation = place
        alarm.proximity = arrive ? .enter : .leave
        r.addAlarm(alarm)
        do { try store.save(r, commit: true); return true } catch { print("[Apple] Place reminder failed: \(error.localizedDescription)"); return false }
    }

    // MARK: Calendar

    func addEvent(title: String, start: Date, minutes: Int, allDay: Bool) async -> Bool {
        guard await calendarAccess(), let calendar = store.defaultCalendarForNewEvents else { return false }
        let e = EKEvent(eventStore: store)
        e.title = title
        e.calendar = calendar
        e.isAllDay = allDay
        e.startDate = start
        e.endDate = allDay ? start : start.addingTimeInterval(Double(minutes) * 60)
        do { try store.save(e, span: .thisEvent, commit: true); return true } catch { print("[Apple] Event failed: \(error.localizedDescription)"); return false }
    }

    // MARK: Daily digest

    /// Today's agenda and reminders as the server's /daily expects. Titles of meetings you chose to keep private
    /// are replaced by "Private meeting".
    func digest(for day: Date, skipWords: [String]) async -> [String: Any]? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        guard let end = cal.date(byAdding: .day, value: 1, to: start) else { return nil }
        let iso = ISO8601DateFormatter()
        let agenda: [[String: String]] = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .filter { $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
            .map { e in
                let title = e.title ?? "Event"
                let hidden = skipWords.contains { title.lowercased().contains($0) }
                return ["title": hidden ? "Private meeting" : title,
                        "start": e.isAllDay ? "" : iso.string(from: e.startDate),
                        "end": e.isAllDay ? "" : iso.string(from: e.endDate),
                        "location": hidden ? "" : (e.location ?? "")]
            }
        var result: [String: Any] = ["day": Self.dayString(start), "agenda": agenda]
        if EKEventStore.authorizationStatus(for: .reminder) == .fullAccess {
            let due = await fetch(store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil))
            let done = await fetch(store.predicateForCompletedReminders(withCompletionDateStarting: start, ending: end, calendars: nil))
            result["due"] = due.compactMap { $0.title }.prefix(30).map { String($0) }
            result["done"] = done.compactMap { $0.title }.prefix(30).map { String($0) }
        }
        return result
    }

    private func fetch(_ predicate: NSPredicate) async -> [EKReminder] {
        await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { continuation.resume(returning: $0 ?? []) }
        }
    }

    static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
