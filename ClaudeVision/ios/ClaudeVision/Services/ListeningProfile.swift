import Foundation
import AVFoundation

/// What you set in Settings → "Background voices".
struct ListeningSettings: Codable, Equatable {
    /// Let the app tune the values below from how you use it. Off: your values are used as they are.
    var autoTune = true
    /// How hard to ignore voices quieter than yours (0 = off, 1 = strict). Used when auto-tune is off.
    var strictness: Double = 0.3
    /// Seconds after a reply during which you can answer without the wake word. Used when auto-tune is off.
    var followUpWindow: Double = 25
    /// Ask the assistant to stay silent when speech wasn't meant for it: "off", "auto" or "always".
    var modelCheck = "auto"

    enum CodingKeys: String, CodingKey { case autoTune, strictness, followUpWindow, modelCheck }
    init() {}
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoTune = try c.decodeIfPresent(Bool.self, forKey: .autoTune) ?? autoTune
        strictness = try c.decodeIfPresent(Double.self, forKey: .strictness) ?? strictness
        followUpWindow = try c.decodeIfPresent(Double.self, forKey: .followUpWindow) ?? followUpWindow
        modelCheck = try c.decodeIfPresent(String.self, forKey: .modelCheck) ?? modelCheck
    }
}

/// What the app has learned about you and your surroundings. Pure data and rules, so it can be tested.
struct ListeningProfile: Codable, Equatable {
    struct Level: Codable, Equatable { var mean: Float = 0; var count = 0 }

    /// How loud you normally are, per microphone ("phone", "glasses", "other"); learned only from
    /// speech that is certainly yours (it started with the wake word, or you pressed the button).
    var levels: [String: Level] = [:]
    var strictness = 0.3
    var followUpWindow = 25.0
    var falseTriggers = 0          // the assistant said "not for me"
    var misses = 0                 // we ignored speech you then repeated on purpose
    var answeredFollowUps = 0
    var lastFalseTrigger: Date?

    static let strictnessRange = 0.0...1.0
    static let windowRange = 8.0...40.0
    static let minSamples = 3

    // MARK: Level

    mutating func learnUser(level: Float, mic: String) {
        guard level > 0 else { return }
        var l = levels[mic] ?? Level()
        l.mean = l.count == 0 ? level : l.mean * 0.8 + level * 0.2
        l.count += 1
        levels[mic] = l
    }

    func userLevel(mic: String) -> Float? {
        guard let l = levels[mic], l.count >= Self.minSamples else { return nil }
        return l.mean
    }

    /// The loudness a voice must reach, relative to yours, to be treated as you. 0 when the gate is off.
    static func requiredRatio(strictness: Double) -> Float {
        strictness <= 0.01 ? 0 : Float(0.2 + 0.5 * min(strictness, 1))
    }

    /// True when the speech is clearly quieter than you normally are (someone further away, a TV).
    /// Never rejects before there is enough to compare with.
    func rejects(level: Float, mic: String, strictness: Double) -> Bool {
        let ratio = Self.requiredRatio(strictness: strictness)
        guard ratio > 0, let mine = userLevel(mic: mic), level > 0 else { return false }
        return level < mine * ratio
    }

    // MARK: Feedback

    /// The assistant judged the speech wasn't for it: be a little stricter, and close the follow-up window sooner.
    mutating func recordFalseTrigger(now: Date = Date()) {
        falseTriggers += 1
        lastFalseTrigger = now
        strictness = min(Self.strictnessRange.upperBound, strictness + 0.05)
        followUpWindow = max(Self.windowRange.lowerBound, followUpWindow * 0.85)
    }

    /// We ignored speech that you then repeated on purpose: be a little more forgiving.
    mutating func recordMiss() {
        misses += 1
        strictness = max(Self.strictnessRange.lowerBound, strictness - 0.08)
    }

    /// A follow-up without the wake word was answered normally: the window is doing its job.
    mutating func recordAnswered() {
        answeredFollowUps += 1
        followUpWindow = min(30, followUpWindow + 0.5)
    }

    /// True for ten minutes after the assistant last said "not for me": the room is probably busy.
    func recentlyBusy(now: Date = Date()) -> Bool {
        guard let t = lastFalseTrigger else { return false }
        return now.timeIntervalSince(t) < 600
    }
}

/// Holds the profile, saves it, and combines it with your settings.
@MainActor
final class ListeningStore: ObservableObject {
    static let shared = ListeningStore()
    private static let key = "ListeningProfile"
    @Published private(set) var profile: ListeningProfile

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let p = try? JSONDecoder().decode(ListeningProfile.self, from: data) { profile = p } else { profile = ListeningProfile() }
    }

    private func update(_ change: (inout ListeningProfile) -> Void) {
        change(&profile)
        if let data = try? JSONEncoder().encode(profile) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    func learnUser(level: Float, mic: String) { update { $0.learnUser(level: level, mic: mic) } }
    func falseTrigger() { update { $0.recordFalseTrigger() } }
    func miss() { update { $0.recordMiss() } }
    func answered() { update { $0.recordAnswered() } }
    func reset() { update { $0 = ListeningProfile() } }

    func strictness(_ s: ListeningSettings) -> Double { s.autoTune ? profile.strictness : s.strictness }
    func followUpWindow(_ s: ListeningSettings) -> Double { s.autoTune ? profile.followUpWindow : s.followUpWindow }
}

/// Which microphone is in use; your loudness differs a lot between them.
enum MicKind {
    static var current: String {
        let inputs = AVAudioSession.sharedInstance().currentRoute.inputs
        if inputs.contains(where: { $0.portType == .bluetoothHFP }) { return "glasses" }
        if inputs.contains(where: { $0.portType == .builtInMic }) { return "phone" }
        return "other"
    }
}

/// iOS "Voice Isolation" microphone mode: the system filters out everything but the speaker's voice.
enum MicMode {
    static var activeName: String {
        switch AVCaptureDevice.activeMicrophoneMode {
        case .voiceIsolation: return "Voice Isolation"
        case .wideSpectrum: return "Wide Spectrum"
        default: return "Standard"
        }
    }
    static var isVoiceIsolation: Bool { AVCaptureDevice.activeMicrophoneMode == .voiceIsolation }
    /// Opens the system's microphone-mode picker (the app can ask, only the user can choose).
    static func showPicker() { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }
}
