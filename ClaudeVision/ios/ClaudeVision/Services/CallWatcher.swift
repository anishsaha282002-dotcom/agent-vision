import Foundation
import CallKit

/// Notices when a phone, FaceTime or other CallKit call ends. It learns only that a call happened, how long it
/// lasted and whether it was incoming. It can't hear the call (iOS never lets an app do that), see who it was
/// with, or read the number.
@MainActor
final class CallWatcher: NSObject, CXCallObserverDelegate {
    static let shared = CallWatcher()

    struct Ended { let incoming: Bool; let seconds: Int }
    var onEnded: ((Ended) -> Void)?

    private let observer = CXCallObserver()
    private var connected: [UUID: (since: Date, incoming: Bool)] = [:]
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        observer.setDelegate(self, queue: .main)
    }

    nonisolated func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        let id = call.uuid, hasConnected = call.hasConnected, hasEnded = call.hasEnded, outgoing = call.isOutgoing
        Task { @MainActor in self.handle(id: id, hasConnected: hasConnected, hasEnded: hasEnded, outgoing: outgoing) }
    }

    func handle(id: UUID, hasConnected: Bool, hasEnded: Bool, outgoing: Bool, now: Date = Date()) {
        if hasEnded {
            guard let call = connected.removeValue(forKey: id) else { return }   // never connected: missed or declined
            onEnded?(Ended(incoming: call.incoming, seconds: Int(now.timeIntervalSince(call.since))))
        } else if hasConnected, connected[id] == nil {
            connected[id] = (now, !outgoing)
        }
    }
}
