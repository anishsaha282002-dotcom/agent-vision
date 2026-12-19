import SwiftUI
import WatchConnectivity

@main
struct ClaudeVisionWatchApp: App {
    @StateObject private var model = WatchModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            WatchRoot(model: model)
                .onChange(of: phase) { _, new in
                    if new == .active { model.becameActive() } else { model.becameInactive() }
                }
                .onAppear { model.start() }
        }
        // A new approval wakes the watch app in the background: start the link so it can raise its notification.
        .backgroundTask(.watchConnectivity) {
            await MainActor.run { WatchModel.shared.start() }
            // Stay alive until the queued update has been delivered and the notification is raised (up to ~10 s).
            for _ in 0..<20 {
                if await MainActor.run(body: { !WCSession.default.hasContentPending }) { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}
