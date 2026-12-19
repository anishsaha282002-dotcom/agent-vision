import SwiftUI
import MWDATCore
import UserNotifications
import CoreSpotlight

/// False when the Meta SDK couldn't be configured (e.g. the iOS Simulator). The glasses code then
/// stays idle instead of crashing, so the rest of the app can still be run and tested.
enum DATSDK { static var ready = false }

@main
struct ClaudeVisionApp: App {
    init() {
        UNUserNotificationCenter.current().delegate = NotesNotificationDelegate.shared
        ApprovalCenter.registerCategories()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .timeSensitive]) { _, _ in }
        Task { @MainActor in WatchLink.shared.start() }
        // iOS can relaunch the app in the background for a geofence event; the engine must exist then, before any screen is built.
        Task { @MainActor in AmbientEngine.shared.apply(ClaudeConfig.load().ambient) }
        print("[App] ==== launch iOS \(UIDevice.current.systemVersion) \(UIDevice.current.model) ====")
        do {
            try Wearables.configure()
            DATSDK.ready = true
            print("[App] DAT SDK configured")
        } catch {
            print("[App] DAT SDK configuration failed: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                // Text follows the user's size setting; the largest accessibility sizes are capped so the controls still fit.
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    if let title = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String { IntentLaunch.request("note:\(title)") }
                }
                .onOpenURL { url in
                    // visionclaude://listen (the Home Screen widget) and visionclaude://meeting
                    if url.scheme == "visionclaude" {
                        if let action = url.host, ["listen", "meeting"].contains(action) { IntentLaunch.request(action) }
                        return
                    }
                    // Handle Meta AI callback after registration/permission
                    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                          components.queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true
                    else {
                        return // Not a DAT SDK callback
                    }

                    print("[App] Received DAT SDK callback (\(url.host ?? "action"))")
                    Task {
                        do {
                            _ = try await Wearables.shared.handleUrl(url)
                            print("[App] DAT SDK URL handled successfully")
                        } catch {
                            print("[App] DAT SDK URL error: \(error)")
                        }
                    }
                }
        }
    }
}
