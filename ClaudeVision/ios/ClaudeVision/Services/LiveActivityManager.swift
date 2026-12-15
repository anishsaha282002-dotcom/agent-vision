import ActivityKit
import Foundation
import WidgetKit

/// Keeps the Live Activity (Lock Screen and Dynamic Island) in step with what the app is doing, and the Home Screen
/// widget's snapshot up to date.
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    private var activity: Activity<AgentActivityAttributes>?
    private var endTask: Task<Void, Never>?
    private var lastPhase = ""

    /// phase: "meeting", "approval", "thinking", "speaking", or nil for nothing to show.
    func update(phase: String?, title: String, agent: String, since: Date = Date()) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        guard let phase else {
            guard activity != nil else { return }
            endTask?.cancel()
            endTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled else { return }
                await self?.activity?.end(nil, dismissalPolicy: .immediate)
                self?.activity = nil; self?.lastPhase = ""
            }
            return
        }
        endTask?.cancel()
        let state = AgentActivityAttributes.ContentState(phase: phase, title: title, since: since)
        if let activity {
            guard phase != lastPhase || title != activity.content.state.title else { return }
            Task { await activity.update(.init(state: state, staleDate: nil)) }
        } else {
            activity = try? Activity.request(attributes: AgentActivityAttributes(agent: agent), content: .init(state: state, staleDate: nil))
        }
        lastPhase = phase
    }

    func saveSnapshot(agent: String, lastReply: String, pending: Int) {
        let snap = WidgetSnapshot(agent: agent, lastReply: String(lastReply.prefix(240)), at: Date(), pendingApprovals: pending)
        if WidgetSnapshot.load() != snap { snap.save(); WidgetCenter.shared.reloadAllTimelines() }
    }
}
