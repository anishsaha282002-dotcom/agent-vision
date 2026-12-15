import AppIntents
import CoreSpotlight
import Foundation

// MARK: - Focus filter

/// Settings > Focus > (a Focus) > Add Filter > this app: in that Focus the app stays quiet. It doesn't start
/// listening by itself and doesn't read permission requests aloud (they still show on the phone and watch).
struct AgentFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Stay quiet"
    static var description: IntentDescription? = IntentDescription("Stops the app from listening on its own or speaking out loud while this Focus is on.")

    @Parameter(title: "Stay quiet", default: true)
    var quiet: Bool

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: quiet ? "Quiet" : "Normal") }

    func perform() async throws -> some IntentResult {
        UserDefaults.standard.set(quiet, forKey: FocusQuiet.key)
        return .result()
    }
}

enum FocusQuiet {
    static let key = "FocusQuiet"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
}

// MARK: - Find a note by voice

struct FindNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Find a note"
    static var description = IntentDescription("Looks through your notes folder on the Mac and reads out what it finds.")
    static var openAppWhenRun = false

    @Parameter(title: "About", requestValueDialog: "What should I look for?")
    var topic: String

    static var parameterSummary: some ParameterSummary { Summary("Find a note about \(\.$topic)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let found = (try? await IntentChannel.searchNotes(topic, limit: 3)) ?? []
        let text: String
        if found.isEmpty {
            text = "I didn't find a note about \(topic)."
        } else {
            let first = found[0]
            text = "Best match: \(first.title). \(first.snippet)" + (found.count > 1 ? " Also: " + found.dropFirst().map(\.title).joined(separator: ", ") + "." : "")
        }
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

extension IntentChannel {
    struct NoteHit { let path: String; let title: String; let snippet: String }

    static func searchNotes(_ query: String, limit: Int) async throws -> [NoteHit] {
        let config = try await reachable()
        var comps = URLComponents(url: config.baseURL.appendingPathComponent("notes/search"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: String(limit))]
        var request = URLRequest(url: comps.url!)
        request.timeoutInterval = 15
        if !config.trimmedToken.isEmpty { request.setValue("Bearer \(config.trimmedToken)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let list = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["notes"] as? [[String: Any]] else { return [] }
        return list.map { NoteHit(path: $0["path"] as? String ?? "", title: $0["title"] as? String ?? "", snippet: $0["snippet"] as? String ?? "") }
    }
}

// MARK: - Spotlight

/// Puts the titles of your recent notes in Spotlight (off by default; titles only, nothing from inside the notes).
/// Tapping one opens the app and asks the assistant about it.
@MainActor
enum NoteSpotlight {
    private static var lastIndexed = Date.distantPast
    static let domain = "com.visionclaude.notes"

    static func refresh(enabled: Bool) async {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        guard enabled else {
            try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain])
            lastIndexed = .distantPast
            return
        }
        guard Date().timeIntervalSince(lastIndexed) > 15 * 60 else { return }
        guard let hits = try? await IntentChannel.searchNotes("", limit: 50) else { return }
        lastIndexed = Date()
        let items = hits.map { hit -> CSSearchableItem in
            let a = CSSearchableItemAttributeSet(contentType: .text)
            a.title = hit.title
            a.contentDescription = "Note"
            let item = CSSearchableItem(uniqueIdentifier: hit.title, domainIdentifier: domain, attributeSet: a)
            item.expirationDate = Date().addingTimeInterval(14 * 86_400)
            return item
        }
        try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain])
        try? await CSSearchableIndex.default().indexSearchableItems(items)
    }
}
