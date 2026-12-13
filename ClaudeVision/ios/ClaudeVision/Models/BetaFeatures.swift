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

    // Gated accessors: what the rest of the app should read.
    var useOnDeviceSTT: Bool { enabled && onDeviceSTT }
    var useQuickSend: Bool { enabled && quickSend }
    var useQuickAnswers: Bool { enabled && quickAnswers }
    var useFastModel: Bool { enabled && fastModel }

    var anyOn: Bool { enabled && (onDeviceSTT || quickSend || quickAnswers || fastModel) }

    /// Seconds of silence that ends a request when the sentence already looks finished.
    static let quickSendPause: TimeInterval = 0.9

    mutating func allOff() { self = BetaFeatures() }
}

extension BetaFeatures {
    enum CodingKeys: String, CodingKey { case enabled, onDeviceSTT, quickSend, quickAnswers, fastModel }

    // decodeIfPresent so a saved config from before a flag existed still loads.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        onDeviceSTT = try c.decodeIfPresent(Bool.self, forKey: .onDeviceSTT) ?? false
        quickSend = try c.decodeIfPresent(Bool.self, forKey: .quickSend) ?? false
        quickAnswers = try c.decodeIfPresent(Bool.self, forKey: .quickAnswers) ?? false
        fastModel = try c.decodeIfPresent(Bool.self, forKey: .fastModel) ?? false
    }
}
