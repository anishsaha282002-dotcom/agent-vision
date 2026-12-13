import Foundation

/// Experimental features. Everything is OFF by default, and nothing here changes the
/// base behaviour unless the master switch AND the feature's own switch are on.
/// Stored inside ClaudeConfig (key "beta").
struct BetaFeatures: Codable, Equatable {
    /// Master switch. Off = every experiment below is ignored.
    var enabled = false
    /// Apple's new on-device SpeechAnalyzer (iOS 26+) instead of the classic recognizer.
    var onDeviceSTT = false
    /// Send sooner after a finished sentence (short pause) instead of waiting the full pause threshold.
    var quickSend = false
    /// Answer greetings, thanks, time/date and simple facts on the phone (Apple's on-device model);
    /// everything else still goes to Claude.
    var quickAnswers = false
    /// Run the glasses session on Claude Haiku (faster, lighter) instead of its default model.
    var fastModel = false
    /// Wait longer when a sentence is clearly unfinished ("and…", "so…", "the…") so you aren't cut off.
    var smartPause = false
    /// If Claude is slow, say a short "One sec." so it never feels dead.
    var acknowledge = false
    /// Ask Claude to answer in two steps: a quick spoken acknowledgement first, then the full answer.
    var fastFirstReply = false
    /// Interrupt Ava by talking over her (echo cancellation + voice detection).
    var bargeIn = false
    /// Silent keep-alive audio so iOS doesn't suspend the app; adds lock-screen / AirPods controls.
    var stayAlive = false
    /// A notification if the connection to your Mac drops while the app isn't open.
    var disconnectAlerts = false
    /// Ask Claude for short spoken answers (one or two sentences) so replies start and finish sooner.
    var briefAnswers = false

    // Gated accessors: what the rest of the app should read.
    var useOnDeviceSTT: Bool { enabled && onDeviceSTT }
    var useQuickSend: Bool { enabled && quickSend }
    var useQuickAnswers: Bool { enabled && quickAnswers }
    var useFastModel: Bool { enabled && fastModel }
    var useSmartPause: Bool { enabled && smartPause }
    var useAcknowledge: Bool { enabled && acknowledge }
    var useFastFirstReply: Bool { enabled && fastFirstReply }
    var useBargeIn: Bool { enabled && bargeIn }
    var useStayAlive: Bool { enabled && stayAlive }
    var useDisconnectAlerts: Bool { enabled && disconnectAlerts }
    var useBriefAnswers: Bool { enabled && briefAnswers }

    var anyOn: Bool {
        enabled && (onDeviceSTT || quickSend || quickAnswers || fastModel || smartPause
                    || acknowledge || fastFirstReply || bargeIn || stayAlive || disconnectAlerts || briefAnswers)
    }

    /// Seconds of silence that ends a request when the sentence already looks finished.
    static let quickSendPause: TimeInterval = 0.9

    mutating func allOff() { self = BetaFeatures() }
}

extension BetaFeatures {
    enum CodingKeys: String, CodingKey { case enabled, onDeviceSTT, quickSend, quickAnswers, fastModel
        case smartPause, acknowledge, fastFirstReply, bargeIn, stayAlive, disconnectAlerts, briefAnswers
    }

    // decodeIfPresent so a saved config from before a flag existed still loads.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        onDeviceSTT = try c.decodeIfPresent(Bool.self, forKey: .onDeviceSTT) ?? false
        quickSend = try c.decodeIfPresent(Bool.self, forKey: .quickSend) ?? false
        quickAnswers = try c.decodeIfPresent(Bool.self, forKey: .quickAnswers) ?? false
        fastModel = try c.decodeIfPresent(Bool.self, forKey: .fastModel) ?? false
        smartPause = try c.decodeIfPresent(Bool.self, forKey: .smartPause) ?? false
        acknowledge = try c.decodeIfPresent(Bool.self, forKey: .acknowledge) ?? false
        fastFirstReply = try c.decodeIfPresent(Bool.self, forKey: .fastFirstReply) ?? false
        bargeIn = try c.decodeIfPresent(Bool.self, forKey: .bargeIn) ?? false
        stayAlive = try c.decodeIfPresent(Bool.self, forKey: .stayAlive) ?? false
        disconnectAlerts = try c.decodeIfPresent(Bool.self, forKey: .disconnectAlerts) ?? false
        briefAnswers = try c.decodeIfPresent(Bool.self, forKey: .briefAnswers) ?? false
    }
}
