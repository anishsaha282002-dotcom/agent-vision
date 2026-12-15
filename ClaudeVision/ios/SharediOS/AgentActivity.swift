import ActivityKit
import Foundation

/// The Live Activity for the Lock Screen and Dynamic Island: meeting notes running, the assistant thinking or
/// speaking, or a permission request waiting.
struct AgentActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var phase: String      // "meeting", "thinking", "speaking", "approval"
        var title: String
        var since: Date
    }
    var agent: String
}
