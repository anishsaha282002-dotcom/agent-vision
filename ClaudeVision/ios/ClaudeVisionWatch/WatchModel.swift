import Foundation
import WatchConnectivity
import WatchKit
import UserNotifications

/// The watch's side. It shows the permission requests (from the phone, or straight from the Mac when the watch can
/// reach it on Wi-Fi or cellular) and sends the answer by the fastest way it has.
@MainActor
final class WatchModel: NSObject, ObservableObject, WCSessionDelegate {
    /// One model for the whole process, so a background launch (a new approval arriving while the watch app is closed) uses the same one.
    static let shared = WatchModel()
    private var started = false
    enum Link { case direct, phone, none }

    @Published var approvals: [Approval] = []
    @Published var reply: String?
    @Published var busy = false
    @Published var agent = "Agent"
    @Published var link: Link = .none

    private var hosts: [String] = []
    private var port = 18790
    private var token = ""
    private var directHost: String?
    private var poll: Task<Void, Never>?
    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }

    func start() {
        guard !started else { return }
        started = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let d = UserDefaults.standard
        hosts = d.stringArray(forKey: "hosts") ?? []
        port = d.integer(forKey: "port") == 0 ? 18790 : d.integer(forKey: "port")
        agent = d.string(forKey: "agent") ?? "Agent"
        token = SharedKeychain.load(account: "token")
        session?.delegate = self
        session?.activate()
    }

    func becameActive() {
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshDirect()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func becameInactive() { poll?.cancel(); poll = nil }

    // MARK: Direct to the Mac

    private func request(_ host: String, _ path: String, method: String = "GET", body: [String: Any]? = nil, timeout: TimeInterval) async -> (Int, [String: Any])? {
        guard !token.isEmpty, var comps = URLComponents(string: "http://\(host)") else { return nil }
        comps.port = port; comps.path = "/" + path
        guard let url = comps.url else { return nil }
        var r = URLRequest(url: url); r.httpMethod = method; r.timeoutInterval = timeout
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        guard let (data, resp) = try? await URLSession.shared.data(for: r) else { return nil }
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
    }

    private func refreshDirect() async {
        for host in ([directHost].compactMap { $0 } + hosts.filter { $0 != directHost }) {
            if let (code, body) = await request(host, "approvals", timeout: 2.5), code == 200 {
                directHost = host; link = .direct
                setApprovals((body["approvals"] as? [[String: Any]] ?? []).compactMap(Approval.init(json:)))
                return
            }
        }
        directHost = nil
        link = session?.isReachable == true ? .phone : .none
    }

    private func setApprovals(_ list: [Approval]) {
        let before = Set(approvals.map(\.id))
        approvals = list.filter { !$0.isExpired }
        let new = approvals.filter { !before.contains($0.id) }
        if !new.isEmpty {
            if WKApplication.shared().applicationState == .active {
                WKInterfaceDevice.current().play(.notification)
            } else {
                // The watch app is not open (you are on the phone or doing something else): raise a notification so the wrist taps anyway.
                for a in new { notify(a) }
            }
        }
        // Answered elsewhere (phone, Mac) or expired: take the notification away.
        let live = Set(approvals.map { "approval.\($0.id)" })
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let stale = delivered.map(\.request.identifier).filter { $0.hasPrefix("approval.") && !live.contains($0) }
            if !stale.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: stale) }
        }
    }

    private func notify(_ a: Approval) {
        let content = UNMutableNotificationContent()
        content.title = a.title
        content.body = a.detail.isEmpty ? a.summary : String(a.detail.prefix(120))
        content.sound = .default
        content.threadIdentifier = "approvals"
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "approval.\(a.id)", content: content, trigger: nil))
    }

    // MARK: Actions

    func answer(_ a: Approval, _ decision: ApprovalDecision) async {
        approvals.removeAll { $0.id == a.id }
        WKInterfaceDevice.current().play(decision == .allow ? .success : .failure)
        if let host = directHost,
           let (code, _) = await request(host, "approval", method: "POST", body: ["id": a.id, "behavior": decision.rawValue, "by": "watch"], timeout: 6), code == 200 || code == 404 { return }
        session?.sendMessage([WatchKey.answer: a.id, WatchKey.behavior: decision.rawValue], replyHandler: nil) { [weak self] _ in
            // The phone wasn't awake: queue it, so it is delivered as soon as the phone can take it.
            self?.session?.transferUserInfo([WatchKey.answer: a.id, WatchKey.behavior: decision.rawValue])
        }
    }

    /// "ask" and "note" go to the Mac directly when it is reachable, otherwise through the phone.
    func send(_ command: String, text: String = "") async {
        busy = true; reply = nil
        defer { busy = false }
        if let host = directHost {
            if command == "ask", let (code, body) = await request(host, "ask", method: "POST", body: ["text": text, "task": "watch"], timeout: 62), code == 200 {
                reply = (body["reply"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "I had nothing to add."; return
            }
            if command == "note", let (code, _) = await request(host, "note", method: "POST", body: ["text": text], timeout: 15), code == 200 {
                reply = "Noted."; return
            }
        }
        guard let session, session.isReachable else {
            reply = command == "ask" || command == "note" ? "Can't reach your Mac or your phone." : "Your phone isn't reachable."
            return
        }
        let message: [String: Any] = [WatchKey.command: command, WatchKey.text: text]
        reply = await withCheckedContinuation { c in
            session.sendMessage(message, replyHandler: { c.resume(returning: $0[WatchKey.reply] as? String ?? "Done.") },
                                errorHandler: { _ in c.resume(returning: "The phone didn't answer.") })
        }
    }

    // MARK: WatchConnectivity

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let context = session.receivedApplicationContext
        Task { @MainActor in self.apply(context) }
    }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in if self.link != .direct { self.link = session.isReachable ? .phone : .none } }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.apply(applicationContext) }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task { @MainActor in self.apply(message) }
    }

    private func apply(_ c: [String: Any]) {
        if let h = c[WatchKey.hosts] as? [String] { hosts = h; UserDefaults.standard.set(h, forKey: "hosts") }
        if let p = c[WatchKey.port] as? Int { port = p; UserDefaults.standard.set(p, forKey: "port") }
        if let t = c[WatchKey.token] as? String, t != token { token = t; SharedKeychain.save(t, account: "token") }
        if let a = c[WatchKey.agent] as? String, !a.isEmpty { agent = a; UserDefaults.standard.set(a, forKey: "agent") }
        if let list = c[WatchKey.approvals] as? [[String: Any]], directHost == nil { setApprovals(list.compactMap(Approval.init(json:))) }
    }
}
