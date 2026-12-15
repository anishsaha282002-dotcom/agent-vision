import AppIntents
import Foundation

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
