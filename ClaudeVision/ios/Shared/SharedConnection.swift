import Foundation

/// How to reach the Mac, kept in the shared Keychain group so the share sheet, widgets and controls can use it.
struct SharedConnection: Codable, Equatable {
    var hosts: [String]
    var port: Int
    var token: String
    var agent: String

    static func load() -> SharedConnection? {
        let raw = SharedKeychain.load(account: "connection")
        guard !raw.isEmpty, let c = try? JSONDecoder().decode(SharedConnection.self, from: Data(raw.utf8)), !c.token.isEmpty, !c.hosts.isEmpty else { return nil }
        return c
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self), let text = String(data: data, encoding: .utf8) else { return }
        SharedKeychain.save(text, account: "connection")
    }
}

/// What a widget shows: kept tiny and in the same shared Keychain group.
struct WidgetSnapshot: Codable, Equatable {
    var agent: String
    var lastReply: String
    var at: Date
    var pendingApprovals: Int

    static func load() -> WidgetSnapshot? {
        let raw = SharedKeychain.load(account: "widget")
        return raw.isEmpty ? nil : try? JSONDecoder().decode(WidgetSnapshot.self, from: Data(raw.utf8))
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self), let text = String(data: data, encoding: .utf8) else { return }
        SharedKeychain.save(text, account: "widget")
    }
}

/// A small client for the channel server, for places that have no view model: the share sheet and the extensions.
struct ChannelClient {
    let connection: SharedConnection
    struct Failure: LocalizedError { let errorDescription: String? }

    private func url(_ host: String, _ path: String) -> URL? {
        var c = URLComponents(); c.scheme = "http"; c.host = host; c.port = connection.port; c.path = "/" + path
        return c.url
    }

    /// The first host that answers its health check (home first, then the Tailscale name).
    func reachableHost() async -> String? {
        for (i, host) in connection.hosts.enumerated() {
            guard let u = url(host, "health") else { continue }
            var r = URLRequest(url: u); r.timeoutInterval = i == 0 && connection.hosts.count > 1 ? 1.5 : 8
            if let (_, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 { return host }
        }
        return nil
    }

    private func authorize(_ r: inout URLRequest) { r.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization") }

    func postJSON(_ path: String, _ body: [String: Any], timeout: TimeInterval = 20) async throws {
        guard let host = await reachableHost(), let u = url(host, path) else { throw Failure(errorDescription: "Can't reach your Mac.") }
        var r = URLRequest(url: u); r.httpMethod = "POST"; r.timeoutInterval = timeout
        r.setValue("application/json", forHTTPHeaderField: "Content-Type"); authorize(&r)
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let (_, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else { throw Failure(errorDescription: code == 401 ? "The token is wrong. Open the app and check it." : "The Mac said no (\(code)).") }
    }

    /// Sends text and files like the app's + button does.
    func upload(text: String, files: [(name: String, data: Data, mime: String)], timeout: TimeInterval = 90) async throws {
        guard let host = await reachableHost(), let u = url(host, "upload") else { throw Failure(errorDescription: "Can't reach your Mac.") }
        let boundary = "vc-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) { body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!) }
        field("text", text); field("source", "iphone")
        for f in files {
            let safe = f.name.replacingOccurrences(of: "\"", with: "_")
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safe)\"\r\nContent-Type: \(f.mime)\r\n\r\n".data(using: .utf8)!)
            body.append(f.data); body.append("\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        var r = URLRequest(url: u); r.httpMethod = "POST"; r.timeoutInterval = timeout; r.httpBody = body
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type"); authorize(&r)
        let (_, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else { throw Failure(errorDescription: code == 413 ? "That file is too big." : "The Mac said no (\(code)).") }
    }
}
