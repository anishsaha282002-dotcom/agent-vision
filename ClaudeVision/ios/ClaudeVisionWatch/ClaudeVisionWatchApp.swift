import SwiftUI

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
        .backgroundTask(.watchConnectivity) { await MainActor.run { WatchModel.shared.start() } }
    }
}
