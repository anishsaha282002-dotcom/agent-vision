import Foundation
import AVFoundation
import Network

/// Bridges the iOS app to either:
/// - Channel mode (WebSocket → Claude Code session, uses ALL your MCP tools + skills)
/// - Gateway mode (REST → standalone gateway server, uses Claude API)
///
/// Channel mode is the default and preferred mode.
class ClaudeBridge: NSObject, ObservableObject, URLSessionWebSocketDelegate {
    @Published var isConnected: Bool = false
    @Published var mode: ConnectionMode = .channel

    enum ConnectionMode: String {
        case channel  // WebSocket → Claude Code session
        case gateway  // REST → gateway server (fallback)
    }

    // Callbacks
    var onReply: ((String, String?) -> Void)?    // (text, audioURL?)
    var onNotice: ((String) -> Void)?            // a short spoken status that is not the answer ("waiting for your okay")
    var onStatus: ((String) -> Void)?
    var onThinking: ((String) -> Void)?
    var onStep: ((String, String, String?) -> Void)?   // kind, title, detail
    var onAction: ((String, [String: Any]) -> Void)?   // id, action
    var onHome: ((String, String) -> Void)?   // id, sentence for Home Assistant
    var onAmbient: ((String, [String: Any]) -> Void)?   // id, request (ambient mode control from the assistant)
    var onCamera: ((String, [String: Any]) -> Void)?   // id, request (photo or video asked for by the assistant)
    var onApproval: ((Approval) -> Void)?
    var onApprovalDone: ((String, String, String) -> Void)?   // id, behavior, by
    var onDisconnect: (() -> Void)?

    private var webSocket: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    /// Settings as saved (home host + optional away host).
    private var baseConfig: ClaudeConfig
    /// Settings pointed at whichever host is in use right now.
    private var config: ClaudeConfig
    /// "home" or "away", for the UI.
    @Published var activeRoute: String = "home"
    private var conversationId: String?
    private var reconnectAttempts = 0
    private let fastReconnectAttempts = 8
    private let slowReconnectDelay: TimeInterval = 30
    private var isManualDisconnect = false
    private var reconnectPending = false
    private let pathMonitor = NWPathMonitor()
    private var lastPathKind: String?
    private var pingTimer: Timer?

    init(config: ClaudeConfig) {
        self.baseConfig = config
        self.config = config
        super.init()
        startPathMonitor()
    }

    deinit { pathMonitor.cancel() }

    /// Leaving home (Wi-Fi → cellular) or coming back makes the old address
    /// wrong, so reconnect and let selectHost() pick home or away again.
    private func startPathMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let kind: String
            if path.status != .satisfied { kind = "none" }
            else if path.usesInterfaceType(.wifi) { kind = "wifi" }
            else if path.usesInterfaceType(.cellular) { kind = "cellular" }
            else { kind = "other" }
            DispatchQueue.main.async {
                guard let self else { return }
                let previous = self.lastPathKind
                self.lastPathKind = kind
                guard let previous, previous != kind, kind != "none",
                      !self.isManualDisconnect, self.webSocket != nil else { return }
                print("[Bridge] Network changed \(previous) → \(kind); reconnecting")
                self.reconnectAttempts = 0
                self.isConnected = false
                self.openWebSocket()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "visionclaude.path"))
    }

    func updateConfig(_ config: ClaudeConfig) {
        self.baseConfig = config
        self.config = config
    }

    // MARK: - Home / away host selection

    /// Quick reachability probe of the channel server's /health endpoint.
    private static func probe(_ config: ClaudeConfig, timeout: TimeInterval = 2.5) async -> Bool {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        cfg.waitsForConnectivity = false
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(from: config.healthURL)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code != 200 { print("[Bridge] Probe \(config.cleanHost): HTTP \(code)") }
            return code == 200
        } catch {
            let ns = error as NSError
            print("[Bridge] Probe \(config.cleanHost) failed: \(ns.domain) \(ns.code) \(ns.localizedDescription)")
            return false
        }
    }

    /// The route that last answered, used when neither answers right now (a dormant VPN, a weak signal).
    private var lastGoodRoute = "home"

    /// Picks the host to use: home when it answers, otherwise the away host (e.g. the Mac's
    /// Tailscale name). Both are probed at the same time. Home is on the same Wi-Fi, so it answers
    /// at once or not at all; away may need a few seconds to wake a sleeping VPN tunnel, so it gets longer.
    private func selectHost() async -> ClaudeConfig {
        let base = baseConfig
        guard base.awayHostIsUsable else { return base }
        guard base.hostIsUsable else {
            await MainActor.run { self.activeRoute = "away" }
            return base.using(host: base.cleanAwayHost)
        }
        let away = base.using(host: base.cleanAwayHost)
        let answered: String? = await withTaskGroup(of: (Bool, Bool).self) { group in
            group.addTask { (false, await Self.probe(base, timeout: 1.5)) }
            group.addTask { (true, await Self.probe(away, timeout: 8)) }
            var awayOK = false
            for await (isAway, ok) in group {
                if isAway { awayOK = ok } else if ok { group.cancelAll(); return "home" }
            }
            return awayOK ? "away" : nil
        }
        let route = answered ?? lastGoodRoute
        if answered != nil { lastGoodRoute = route }
        print("[Bridge] Host probe: \(answered ?? "neither answered") → \(route)")
        await MainActor.run { self.activeRoute = route }
        return route == "away" ? away : base
    }

    // MARK: - Channel Mode (WebSocket)

    func connectWebSocket() {
        isManualDisconnect = false
        reconnectAttempts = 0
        openWebSocket()
    }

    /// Chooses home/away, then opens the socket. Used for first connect and reconnects.
    private func openWebSocket() {
        guard baseConfig.anyHostIsUsable else {
            print("[Bridge] Not connecting: host not set to the Mac")
            onStatus?("host_not_set")
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let chosen = await self.selectHost()
            guard !self.isManualDisconnect else { return }
            self.config = chosen
            self.openWebSocket(to: chosen)
        }
    }

    private func openWebSocket(to config: ClaudeConfig) {
        webSocket?.cancel(with: .goingAway, reason: nil)
        urlSession?.invalidateAndCancel()
        guard config.hostIsUsable else {
            print("[Bridge] Not connecting: host not set to the Mac")
            onStatus?("host_not_set")
            return
        }
        let wsURL = config.wsURL
        print("[Bridge] Connecting WebSocket to ws://\(config.cleanHost):\(config.safePort)/ws")  // token not logged

        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        self.urlSession = session
        var request = URLRequest(url: wsURL)
        if !config.trimmedToken.isEmpty {
            request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization")
        }
        let task = session.webSocketTask(with: request)
        self.webSocket = task
        task.resume()
        receiveMessage(on: task)
    }

    /// The app came to the front: if we're offline, try right now instead of waiting. If we think
    /// we're online, check it: after the phone slept the socket is often dead without anyone telling us.
    func reconnectIfNeeded() {
        guard !isManualDisconnect, webSocket != nil else { return }
        if isConnected { verifyConnection(timeout: 4); return }
        print("[Bridge] Not connected; reconnecting now")
        reconnectAttempts = 0
        openWebSocket()
    }

    /// Pings the Mac. No answer in `timeout` seconds means the connection is dead (iOS only reports
    /// that after minutes), so drop it and connect again.
    func verifyConnection(timeout: TimeInterval = 8) {
        guard !isManualDisconnect, isConnected, let task = webSocket else { return }
        final class Flag { var answered = false }
        let flag = Flag()
        task.sendPing { [weak self] error in
            DispatchQueue.main.async {
                flag.answered = true
                guard let self, task === self.webSocket else { return }
                if let error {
                    print("[Bridge] Ping failed: \(error.localizedDescription); reconnecting")
                    self.dropAndReconnect()
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, !flag.answered, task === self.webSocket, self.isConnected else { return }
            print("[Bridge] No answer to a ping in \(Int(timeout)) s; the connection is dead, reconnecting")
            self.dropAndReconnect()
        }
    }

    /// True once connected. When it isn't, reconnects and waits up to `timeout` seconds, so a message
    /// typed after a long idle goes out instead of vanishing into a dead socket.
    func ensureConnected(timeout: TimeInterval = 10) async -> Bool {
        if isConnected { return true }
        await MainActor.run { self.reconnectIfNeeded() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isConnected { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return isConnected
    }

    private func dropAndReconnect() {
        isConnected = false
        reconnectAttempts = 0
        openWebSocket()   // replaces the old socket and picks home/away again
    }

    func disconnect() {
        isManualDisconnect = true
        pingTimer?.invalidate()
        pingTimer = nil
        webSocket?.cancel(with: .goingAway, reason: nil)
        webSocket = nil
        isConnected = false
        onDisconnect?()
    }

    private func receiveMessage(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    self.handleWebSocketMessage(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        self.handleWebSocketMessage(text)
                    }
                @unknown default:
                    break
                }
                self.receiveMessage(on: task) // Keep listening
            case .failure(let error):
                print("[Bridge] WebSocket receive error: \(error)")
                DispatchQueue.main.async {
                    guard task === self.webSocket else { return }  // an old socket we replaced
                    self.isConnected = false
                    self.attemptReconnect()
                }
            }
        }
    }

    private func handleWebSocketMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch type {
            case "status":
                let status = json["status"] as? String ?? ""
                print("[Bridge] Status: \(status)")
                if status == "connected" {
                    self.isConnected = true
                    self.reconnectAttempts = 0
                    self.startPingTimer()
                    self.sendHello()
                }
                self.onStatus?(status)

            case "reply":
                let replyText = json["text"] as? String ?? ""
                if json["status"] as? Bool == true { self.onNotice?(replyText); break }
                let audioUrl = json["audio_url"] as? String
                let fullAudioUrl: String?
                if let audioPath = audioUrl {
                    // The server signs this URL (short-lived), so the channel token is not sent in the query string.
                    let comps = URLComponents(string: "http://\(self.config.cleanHost):\(self.config.safePort)\(audioPath)")
                    fullAudioUrl = comps?.url?.absoluteString
                } else {
                    fullAudioUrl = nil
                }
                print("[Bridge] Reply: \(replyText.prefix(80))...")
                self.onReply?(replyText, fullAudioUrl)

            case "thinking":
                let thinkText = json["text"] as? String ?? ""
                self.onThinking?(thinkText)

            case "step":
                self.onStep?(json["kind"] as? String ?? "tool", json["title"] as? String ?? "Working", json["detail"] as? String)

            case "action":
                if let id = json["id"] as? String, let action = json["action"] as? [String: Any] { self.onAction?(id, action) }
            case "home":
                if let id = json["id"] as? String, let say = json["say"] as? String { self.onHome?(id, say) }
            case "ambient":
                if let id = json["id"] as? String, let request = json["request"] as? [String: Any] { self.onAmbient?(id, request) }
            case "camera":
                if let id = json["id"] as? String, let request = json["request"] as? [String: Any] { self.onCamera?(id, request) }

            case "approval":
                if let a = (json["approval"] as? [String: Any]).flatMap(Approval.init(json:)) { self.onApproval?(a) }

            case "approval_done":
                self.onApprovalDone?(json["id"] as? String ?? "", json["behavior"] as? String ?? "", json["by"] as? String ?? "")

            default:
                break
            }
        }
    }

    /// Tells the Mac what this build of the app can do, so Ava never asks for something it cannot answer
    /// and the Mac can tell when the installed app is out of date.
    func sendHello() {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        sendJSON(["type": "hello", "version": version,
                  "features": ["camera", "ambient", "staging", "timer", "navigate", "queued-replies"]])
    }

    /// A small JSON message to the server over the open socket.
    func sendJSON(_ object: [String: Any]) {
        guard mode == .channel, isConnected, let webSocket,
              let data = try? JSONSerialization.data(withJSONObject: object), let text = String(data: data, encoding: .utf8) else { return }
        webSocket.send(.string(text)) { _ in }
    }

    /// Answers a permission request over the open socket. False when the socket is down (the caller falls back to HTTP).
    func sendApproval(id: String, behavior: String, by: String) -> Bool {
        guard mode == .channel, isConnected, let webSocket,
              let data = try? JSONSerialization.data(withJSONObject: ["type": "approval", "id": id, "behavior": behavior, "by": by]),
              let text = String(data: data, encoding: .utf8) else { return false }
        webSocket.send(.string(text)) { _ in }
        return true
    }

    // MARK: - Send Messages

    /// Send text + optional image via WebSocket (channel mode)
    func sendMessage(text: String, image: Data? = nil, source: String = "iphone") {
        guard mode == .channel else {
            // Fallback to REST
            Task { try? await chatREST(text: text, images: image.map { [$0] } ?? []) }
            return
        }

        var payload: [String: Any] = [
            "id": "ios-\(Date().timeIntervalSince1970)",
            "text": text,
            "source": source,
        ]

        if let imageData = image {
            payload["image"] = imageData.base64EncodedString()
        }

        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload),
              let jsonString = String(data: jsonData, encoding: .utf8) else { return }

        webSocket?.send(.string(jsonString)) { error in
            if let error {
                print("[Bridge] WebSocket send error: \(error)")
                DispatchQueue.main.async { self.dropAndReconnect() }
            }
        }

        print("[Bridge] Sent: \"\(text.prefix(60))\" source=\(source) image=\(image != nil)")
    }

    /// Upload image via HTTP multipart (for large images, avoids base64 bloat over WS)
    /// Tell the server about a request the phone answered itself (Home Assistant fast path),
    /// so it lands in the shared activity log. Best effort; failures are ignored.
    /// Reads the providers the Mac offers, or (with a choice) switches to it.
    /// nil when the Mac runs an older server or can't be reached.
    func brain(provider: String? = nil, tier: String? = nil) async -> BrainState? {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("brain"))
        request.timeoutInterval = 8
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        if let provider, let tier {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["provider": provider, "tier": tier])
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(BrainState.self, from: data)
    }

    func logLocalExchange(heard: String, said: String, via: String = "home assistant") {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("log"))
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        if !config.trimmedToken.isEmpty {
            request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["heard": heard, "said": said, "via": via])
        URLSession.shared.dataTask(with: request).resume()
    }

    /// Sends a photo or video the assistant asked for back to the server, which saves it and tells the assistant where.
    func uploadCapture(id: String, file: Data, ext: String) async throws {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("camera-result"))
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        let boundary = "VisionClaude-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let mime = ["jpg": "image/jpeg", "heic": "image/heic", "mp4": "video/mp4", "mov": "video/quicktime", "mjpeg": "video/x-mjpeg"][ext] ?? "application/octet-stream"
        var body = Data()
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"id\"\r\n\r\n\(id)\r\n".data(using: .utf8)!)
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"capture.\(ext)\"\r\nContent-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
        body.append(file)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        let (_, response) = try await URLSession.shared.upload(for: request, from: body)
        guard let http = response as? HTTPURLResponse, http.statusCode == 204 else {
            throw ClaudeBridgeError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0, message: "Upload failed")
        }
    }

    struct StagedItem: Identifiable, Equatable {
        let id: String, text: String, kind: String, source: String, place: String?, confidence: Double, sensitive: Bool, expires: Date
    }

    /// The short-term memories waiting for your review on the Mac.
    func fetchStaged() async -> [StagedItem]? {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("staging/pending"))
        request.timeoutInterval = 10
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = json["items"] as? [[String: Any]] else { return nil }
        return list.compactMap { d in
            guard let id = d["id"] as? String, let text = d["text"] as? String else { return nil }
            return StagedItem(id: id, text: text, kind: d["kind"] as? String ?? "observation", source: d["source"] as? String ?? "audio", place: d["place"] as? String,
                              confidence: d["confidence"] as? Double ?? 0.5, sensitive: (d["sensitivity"] as? String) != "low",
                              expires: Date(timeIntervalSince1970: (d["expires"] as? Double ?? 0) / 1000))
        }
    }

    /// Promote (into the real vault, or a reminder for a to-do) or dismiss one waiting memory.
    func decideStaged(id: String, promote: Bool) async -> (ok: Bool, message: String) {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("staging/decide"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["id": id, "action": promote ? "promote" : "dismiss"])
        guard let (data, _) = try? await URLSession.shared.data(for: request), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (false, "I couldn't reach your Mac.") }
        return (json["ok"] as? Bool ?? false, json["message"] as? String ?? json["error"] as? String ?? "")
    }

    struct HomeFetchError: Error { let message: String }

    /// The home address(es) on the Contacts card of the Mac this phone talks to.
    func fetchHomeAddresses() async -> Result<[(name: String, address: String)], HomeFetchError> {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("ambient-home"))
        request.httpMethod = "POST"
        request.timeoutInterval = 70   // the Mac may be waiting for you to click Allow on its Contacts prompt
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request), let http = response as? HTTPURLResponse,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(HomeFetchError(message: "I couldn't reach your Mac to read your Contacts card."))
        }
        guard http.statusCode == 200 else { return .failure(HomeFetchError(message: json["error"] as? String ?? "Your Mac couldn't read the Contacts card.")) }
        let items = (json["addresses"] as? [[String: Any]] ?? []).compactMap { d -> (name: String, address: String)? in
            guard let a = d["address"] as? String else { return nil }
            return (d["name"] as? String ?? "Home", a)
        }
        return items.isEmpty ? .failure(HomeFetchError(message: "There is no home address on your Contacts card.")) : .success(items)
    }

    /// One automatic glance from the glasses (ambient mode). The server says whether it passed the picture on.
    func uploadAmbientFrame(_ jpeg: Data) async -> (sent: Bool, reason: String) {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("ambient-frame"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        let boundary = "VisionClaude-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"glance.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpeg)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        guard let (data, response) = try? await URLSession.shared.upload(for: request, from: body),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (false, "unreachable") }
        return (json["sent"] as? Bool ?? false, json["reason"] as? String ?? "")
    }

    func uploadImage(text: String, image: Data, source: String = "iphone") async throws {
        let url = config.baseURL.appendingPathComponent("upload")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if !config.trimmedToken.isEmpty {
            request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization")
        }

        let boundary = "VisionClaude-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        let fields: [(String, String)] = [
            ("id", "ios-\(Date().timeIntervalSince1970)"),
            ("text", text),
            ("source", source),
        ]
        for (key, value) in fields {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(key)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"image\"; filename=\"frame.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(image)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        request.httpBody = body

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 204 else {
            throw ClaudeBridgeError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0, message: "Upload failed")
        }
        print("[Bridge] Uploaded \(source) image (\(image.count / 1024)KB)")
    }

    /// POSTs JSON to the channel server (notes). Throws unless it answers 200.
    func postJSON(_ path: String, _ body: Data) async throws {
        var request = URLRequest(url: config.baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let why = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw ClaudeBridgeError.serverError(statusCode: status, message: why ?? "Could not save the note")
        }
    }

    struct HistoryTurn: Decodable { let ts: Double; let role: String; let brain: String; let text: String }
    struct HistoryPage: Decodable { let turns: [HistoryTurn]; let more: Bool }

    /// Older messages from the shared conversation journal on the Mac, oldest first. nil when it can't be read.
    func history(before: Date, limit: Int = 20) async -> HistoryPage? {
        var comps = URLComponents(url: config.baseURL.appendingPathComponent("history"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "before", value: String(Int(before.timeIntervalSince1970 * 1000))),
                             URLQueryItem(name: "limit", value: String(limit))]
        guard let url = comps?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(HistoryPage.self, from: data)
    }

    /// A JSON call to the channel server that returns the status code and the decoded body (memory bank calls).
    func call(_ method: String, _ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 20) async -> (Int, [String: Any]) {
        var request = URLRequest(url: config.baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = timeout
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return (0, ["error": "Can't reach your Mac."]) }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
    }

    /// The folder notes are saved to on the Mac, or nil if it can't be read.
    func notesFolder() async -> String? {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("notes"))
        request.timeoutInterval = 8
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["dir"] as? String
    }

    /// Chooses the folder on the Mac. Returns an error message, or nil when it was accepted.
    func setNotesFolder(_ dir: String) async -> String? {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("notes/config"))
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["dir": dir])
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return "Can't reach your Mac." }
        if (response as? HTTPURLResponse)?.statusCode == 200 { return nil }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String ?? "The Mac refused that folder."
    }

    /// Sends a message with any number of pictures and files (multipart, one part per file).
    func uploadFiles(text: String, files: [ChatAttachment], source: String = "iphone") async throws {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("upload"))
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        let boundary = "VisionClaude-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func add(_ string: String) { body.append(string.data(using: .utf8)!) }
        for (key, value) in [("id", "ios-\(Date().timeIntervalSince1970)"), ("text", text), ("source", source)] {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
        }
        for file in files {
            let safe = file.name.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safe)\"\r\nContent-Type: \(file.mime)\r\n\r\n")
            body.append(file.data)
            add("\r\n")
        }
        add("--\(boundary)--\r\n")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 204 else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let why = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw ClaudeBridgeError.serverError(statusCode: status, message: why ?? "Upload failed")
        }
        print("[Bridge] Uploaded \(files.count) file(s), \(body.count / 1024)KB")
    }

    // MARK: - Gateway Mode (REST fallback)

    func chatREST(text: String, images: [Data] = []) async throws -> ChatResponse {
        let base64Images = images.map { $0.base64EncodedString() }
        let request = ChatRequest(text: text, images: base64Images, conversation_id: conversationId)

        var urlRequest = URLRequest(url: config.chatURL)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.timeoutInterval = 60
        urlRequest.httpBody = try JSONEncoder().encode(request)

        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let body = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ClaudeBridgeError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0, message: body)
        }

        let chatResponse = try JSONDecoder().decode(ChatResponse.self, from: data)
        conversationId = chatResponse.conversation_id
        return chatResponse
    }

    func checkHealth() async throws -> HealthResponse {
        let url = await selectHost().healthURL
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONDecoder().decode(HealthResponse.self, from: data)
    }

    // MARK: - Reconnection

    private func attemptReconnect() {
        guard !reconnectPending else { return }  // receive failure and close both report the same drop
        guard !isManualDisconnect else { return }
        // Never give up: a sleeping Mac or a dead spot must not leave the app offline for good.
        reconnectAttempts += 1
        let delay = reconnectAttempts <= fastReconnectAttempts
            ? min(Double(reconnectAttempts) * 2.0, 10.0) : slowReconnectDelay
        if reconnectAttempts <= fastReconnectAttempts || reconnectAttempts % 10 == 0 {
            print("[Bridge] Reconnecting in \(delay)s (attempt \(reconnectAttempts))")
        }
        reconnectPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.reconnectPending = false
            guard !self.isManualDisconnect else { return }
            self.openWebSocket()  // re-picks home/away, so moving between networks recovers
        }
    }

    private func startPingTimer() {
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: true) { [weak self] _ in
            self?.verifyConnection(timeout: 10)
        }
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol proto: String?) {
        print("[Bridge] WebSocket opened")
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        print("[Bridge] WebSocket closed: \(closeCode)")
        DispatchQueue.main.async { [weak self] in
            guard let self, webSocketTask === self.webSocket else { return }
            self.isConnected = false
            self.attemptReconnect()
        }
    }

    func resetConversation() {
        conversationId = nil
    }
}

enum ClaudeBridgeError: LocalizedError {
    case invalidResponse
    case serverError(statusCode: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Invalid response from server"
        case .serverError(let code, let message):
            return "Server error (\(code)): \(message)"
        }
    }
}
