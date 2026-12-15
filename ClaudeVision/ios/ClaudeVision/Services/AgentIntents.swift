import AppIntents
import Foundation

/// Siri and Shortcuts entry points. They run without opening the app (except the ones that must listen), so
/// "Hey Siri, ask <app> ..." works when the app is not running. Siri speaks the answer.
///
/// The phrase has to contain the app's name. `INAlternativeAppNames` in Info.plist (set `VC_SIRI_ALIAS` in
/// Local.xcconfig, for example to your assistant's name) lets Siri also recognise that name.

/// Talks to the channel server on the Mac from inside an intent (no view model, no WebSocket).
enum IntentChannel {
    struct Failure: LocalizedError { let errorDescription: String? }

    private static func healthy(_ config: ClaudeConfig, timeout: TimeInterval) async -> Bool {
        var request = URLRequest(url: config.healthURL)
        request.timeoutInterval = timeout
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Home when it answers quickly, otherwise the away (Tailscale) host, the same rule as the app.
    static func reachable() async throws -> ClaudeConfig {
        let config = ClaudeConfig.load()
        guard config.anyHostIsUsable else {
            throw Failure(errorDescription: "Open the app once and set your Mac's address first.")
        }
        guard config.awayHostIsUsable else { return config }
        guard config.hostIsUsable else { return config.using(host: config.cleanAwayHost) }
        let away = config.using(host: config.cleanAwayHost)
        return await withTaskGroup(of: (Bool, Bool).self) { group -> ClaudeConfig in
            group.addTask { (false, await healthy(config, timeout: 1.5)) }
            group.addTask { (true, await healthy(away, timeout: 8)) }
            var awayOK = false
            for await (isAway, ok) in group {
                if isAway { awayOK = ok } else if ok { group.cancelAll(); return config }
            }
            return awayOK ? away : config
        }
    }

    private static func post(_ path: String, _ body: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        let config = try await reachable()
        var request = URLRequest(url: config.baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            throw Failure(errorDescription: "I can't reach your Mac right now.")
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200, 204: return json
        case 401: throw Failure(errorDescription: "The token is wrong. Open the app and enter it again.")
        case 429: throw Failure(errorDescription: "I'm still answering something else. Try again in a moment.")
        case 504: throw Failure(errorDescription: "That took too long. Try again.")
        default: throw Failure(errorDescription: (json["error"] as? String) ?? "Something went wrong.")
        }
    }

    /// The assistant's short spoken-style answer.
    static func ask(_ text: String, task: String) async throws -> String {
        let reply = (try await post("ask", ["text": text, "task": task], timeout: 62))["reply"] as? String ?? ""
        return reply.isEmpty ? "I had nothing to add." : reply
    }

    /// Saves a quick note; if the Mac can't be reached it waits on the phone and is sent later.
    static func note(_ text: String) async -> Bool {
        do { _ = try await post("note", ["text": text], timeout: 15); return true }
        catch {
            await MainActor.run { NotesSync.shared.enqueue(path: "note", json: ["text": text]) }
            return false
        }
    }
}

/// What an intent that must open the app asks it to do once it is up and connected.
enum IntentLaunch {
    static let key = "PendingIntentAction"
    static func request(_ action: String) { UserDefaults.standard.set(action, forKey: key) }
    static func take() -> String? {
        let action = UserDefaults.standard.string(forKey: key)
        if action != nil { UserDefaults.standard.removeObject(forKey: key) }
        return action
    }
}

struct AskAgentIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask your agent"
    static var description = IntentDescription("Ask your assistant anything and hear the answer. Works without opening the app.")
    static var openAppWhenRun = false

    @Parameter(title: "Question", requestValueDialog: "What would you like to ask?")
    var question: String

    static var parameterSummary: some ParameterSummary { Summary("Ask \(\.$question)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let reply: String
        do { reply = try await IntentChannel.ask(question, task: "ask") } catch { reply = error.localizedDescription }
        return .result(value: reply, dialog: IntentDialog(stringLiteral: reply))
    }
}

struct AddNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Take a note"
    static var description = IntentDescription("Saves a quick note to your notes folder on the Mac. Works without opening the app.")
    static var openAppWhenRun = false

    @Parameter(title: "Note", requestValueDialog: "What should I note?")
    var text: String

    static var parameterSummary: some ParameterSummary { Summary("Note \(\.$text)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let saved = await IntentChannel.note(text)
        return .result(dialog: IntentDialog(stringLiteral: saved ? "Noted." : "Noted. I'll save it when your Mac is reachable."))
    }
}

struct OpenAgentIntent: AppIntent {
    static var title: LocalizedStringResource = "Open and listen"
    static var description = IntentDescription("Opens the app, connects to your Mac and starts listening.")
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        IntentLaunch.request("listen")
        return .result()
    }
}

struct StartMeetingNotesIntent: AppIntent {
    static var title: LocalizedStringResource = "Start meeting notes"
    static var description = IntentDescription("Opens the app and starts taking meeting notes on this iPhone. The audio isn't kept.")
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        IntentLaunch.request("meeting")
        return .result()
    }
}

struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskAgentIntent(),
                    phrases: ["Ask \(.applicationName)", "Talk to \(.applicationName)", "Hey \(.applicationName)"],
                    shortTitle: "Ask", systemImageName: "sparkles")
        AppShortcut(intent: OpenAgentIntent(),
                    phrases: ["Start listening with \(.applicationName)", "Wake \(.applicationName)", "Connect to \(.applicationName)"],
                    shortTitle: "Open and listen", systemImageName: "mic.fill")
        AppShortcut(intent: AddNoteIntent(),
                    phrases: ["Take a note with \(.applicationName)", "Note this with \(.applicationName)"],
                    shortTitle: "Take a note", systemImageName: "note.text")
        AppShortcut(intent: StartMeetingNotesIntent(),
                    phrases: ["Start meeting notes with \(.applicationName)"],
                    shortTitle: "Meeting notes", systemImageName: "person.2.wave.2")
    }
}
