import Foundation
import UserNotifications
import WatchConnectivity
import UIKit

/// Permission prompts from the Claude session. They arrive over the WebSocket, show as a card in the app, buzz the
/// watch (a notification with Approve and Deny, and the watch app) and can be answered by voice on the glasses.
/// Whichever answer arrives first wins: the Mac applies it and drops the rest, including the dialog in the terminal.
@MainActor
final class ApprovalCenter: ObservableObject {
    static let shared = ApprovalCenter()

    @Published private(set) var pending: [Approval] = []
    /// Set by the view model: sends over the open WebSocket (nil when it is down).
    var sendOverSocket: ((String, ApprovalDecision, String) -> Bool)?
    /// Called whenever the list changes (the view model updates the Live Activity).
    var onChange: (() -> Void)?
    /// Called when a new request arrives (the view model speaks it on the glasses).
    var onNew: ((Approval) -> Void)?
    /// The last result, shown briefly ("Allowed", "Already answered").
    @Published var lastResult: String?

    static let allowAction = "approval.allow", denyAction = "approval.deny"
    static let category = "APPROVAL", riskyCategory = "APPROVAL_RISKY"

    private init() {}

    static func registerCategories() {
        let allow = UNNotificationAction(identifier: allowAction, title: "Approve", options: [])
        let allowAuth = UNNotificationAction(identifier: allowAction, title: "Approve", options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: denyAction, title: "Deny", options: [.destructive])
        let normal = UNNotificationCategory(identifier: category, actions: [allow, deny], intentIdentifiers: [], options: [])
        let risky = UNNotificationCategory(identifier: riskyCategory, actions: [allowAuth, deny], intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().getNotificationCategories { existing in
            UNUserNotificationCenter.current().setNotificationCategories(existing.filter { $0.identifier != category && $0.identifier != riskyCategory }.union([normal, risky]))
        }
    }

    // MARK: Incoming

    func received(_ approval: Approval) {
        guard !pending.contains(where: { $0.id == approval.id }), !approval.isExpired else { return }
        pending.append(approval)
        notify(approval)
        WatchLink.shared.push()
        onChange?()
        onNew?(approval)
    }

    func done(id: String, behavior: String, by: String) {
        guard pending.contains(where: { $0.id == id }) else { return }
        pending.removeAll { $0.id == id }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["approval.\(id)"])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["approval.\(id)"])
        if by != "phone" && by != "app" { lastResult = behavior == "expired" ? "Request expired" : "Answered on \(by)" }
        WatchLink.shared.push()
        onChange?()
    }

    /// Replaces the list with what the Mac says is pending (after a reconnect).
    func sync(_ list: [Approval]) {
        for gone in pending where !list.contains(where: { $0.id == gone.id }) { done(id: gone.id, behavior: "expired", by: "sync") }
        for a in list { received(a) }
    }

    // MARK: Answering

    /// `by`: who answered ("app", "voice", "watch", "notification").
    func answer(_ id: String, _ decision: ApprovalDecision, by: String = "app") async {
        guard pending.contains(where: { $0.id == id }) else { return }
        pending.removeAll { $0.id == id }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["approval.\(id)"])
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        WatchLink.shared.push()
        onChange?()
        if sendOverSocket?(id, decision, by) == true { lastResult = decision == .allow ? "Allowed" : "Denied"; return }
        do {
            _ = try await IntentChannel.post("approval", ["id": id, "behavior": decision.rawValue, "by": by], timeout: 12)
            lastResult = decision == .allow ? "Allowed" : "Denied"
        } catch {
            lastResult = "Already answered, or the Mac can't be reached"
        }
    }

    // MARK: Notification

    private func notify(_ a: Approval) {
        let content = UNMutableNotificationContent()
        content.title = a.title
        content.body = a.detail.isEmpty ? a.summary : String(a.detail.prefix(160))
        content.subtitle = "Claude is asking"
        content.sound = .default
        content.categoryIdentifier = a.risk == .high ? Self.riskyCategory : Self.category
        content.threadIdentifier = "approvals"
        content.userInfo = ["approvalID": a.id]
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "approval.\(a.id)", content: content, trigger: nil))
    }

    func handleNotificationAction(_ identifier: String, id: String) async {
        switch identifier {
        case Self.allowAction: await answer(id, .allow, by: "notification")
        case Self.denyAction: await answer(id, .deny, by: "notification")
        default: break
        }
    }

    func clearResult() { lastResult = nil }
}

// MARK: - Watch

/// The phone's side of the watch link: it gives the watch the pending approvals and the Mac's address, and carries
/// the watch's answers and quick actions (ask, note, listen) when the watch can't reach the Mac itself.
@MainActor
final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()
    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }
    /// Starts a meeting-notes or listening action the watch asked for (set by the view model).
    var onCommand: ((String) -> Void)?

    func start() {
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    var isPaired: Bool { session?.isPaired == true && session?.isWatchAppInstalled == true }

    /// Sends the pending approvals and connection details. The context is the latest state, so the watch always
    /// shows what is true now. A live message goes along when the watch is awake, so it buzzes at once.
    func push() {
        guard let session, session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let config = ClaudeConfig.load()
        var hosts: [String] = []
        if config.hostIsUsable { hosts.append(config.cleanHost) }
        if config.awayHostIsUsable { hosts.append(config.cleanAwayHost) }
        let list = ApprovalCenter.shared.pending.map { $0.json }
        let context: [String: Any] = [WatchKey.approvals: list, WatchKey.hosts: hosts, WatchKey.port: config.safePort,
                                      WatchKey.token: config.trimmedToken, WatchKey.agent: config.assistantName]
        try? session.updateApplicationContext(context)
        if session.isReachable { session.sendMessage([WatchKey.approvals: list], replyHandler: nil, errorHandler: nil) }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            print("[Watch] activated: paired \(session.isPaired), app installed \(session.isWatchAppInstalled), reachable \(session.isReachable)")
            self.push()
        }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) { Task { @MainActor in self.push() } }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            print("[Watch] state changed: paired \(session.isPaired), app installed \(session.isWatchAppInstalled), reachable \(session.isReachable)")
            self.push()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        Task { @MainActor in replyHandler(await self.handle(message)) }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task { @MainActor in _ = await self.handle(message) }
    }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        Task { @MainActor in _ = await self.handle(userInfo) }
    }

    private func handle(_ message: [String: Any]) async -> [String: Any] {
        if let id = message[WatchKey.answer] as? String, let b = (message[WatchKey.behavior] as? String).flatMap(ApprovalDecision.init(rawValue:)) {
            await ApprovalCenter.shared.answer(id, b, by: "watch")
            return ["ok": true]
        }
        guard let command = message[WatchKey.command] as? String else { return [:] }
        let text = (message[WatchKey.text] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch command {
        case "ask" where !text.isEmpty:
            let reply = (try? await IntentChannel.ask(text, task: "watch")) ?? "I can't reach your Mac right now."
            return [WatchKey.reply: reply]
        case "note" where !text.isEmpty:
            let saved = await IntentChannel.note(text)
            return [WatchKey.reply: saved ? "Noted." : "Noted. I'll save it when your Mac is reachable."]
        case "listen", "meeting":
            onCommand?(command)
            return [WatchKey.reply: command == "meeting" ? "Starting meeting notes on your phone." : "Listening on your phone."]
        default: return [:]
        }
    }
}
