import SwiftUI

@main
struct ClaudeVisionWatchApp: App {
    @StateObject private var model = WatchModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            WatchRoot(model: model)
                .onChange(of: phase) { _, new in
                    if new == .active { model.becameActive() } else { model.becameInactive() }
                }
                .onAppear { model.start() }
        }
    }
}
