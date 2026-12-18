import Foundation

struct ClaudeConfig: Codable {
    var gatewayHost: String = ""  // your Mac's LAN IP, shown on the dashboard
    var gatewayPort: Int = 18790
    var videoFrameInterval: TimeInterval = 1.0
    var videoJPEGQuality: Double = 0.85
    var speechPauseThreshold: TimeInterval = 2.0
    var elevenLabsAPIKey: String = ""
    var elevenLabsVoiceId: String = "21m00Tcm4TlvDq8ikWAM" // Rachel (default)
    var channelToken: String = ""   // stored in the Keychain, never in UserDefaults (see save/load)
    /// Optional second address for the same Mac, used when the home host can't be
    /// reached, e.g. the Mac's Tailscale name (my-mac.tailnet.ts.net) for use away from home.
    var awayHost: String = ""
    /// Home Assistant address, e.g. http://homeassistant.local:8123 or your
    /// server's Tailscale name. Blank = off. The token is in the Keychain.
    var homeAssistantURL: String = ""
    /// Try Home Assistant's own command matching before Claude.
    var homeAssistantFirst: Bool = true
    /// Filming a demo: camera stays on and requests send after a shorter pause.
    var filmingMode: Bool = false
    /// Home Assistant speech engine to speak replies with (e.g. a Fish Audio
    /// voice, "tts.my_voice"). Used when `ttsProvider` is "homeassistant".
    var homeAssistantVoice: String = ""
    /// Who speaks replies: "iphone", "elevenlabs" or "homeassistant". The iPhone voice
    /// is the fallback for the other two. Blank = saved by a build without this setting.
    var ttsProvider: String = ""
    /// The ElevenLabs key and Home Assistant engine to speak with; blank unless selected.
    var activeElevenLabsKey: String { ttsProvider == "elevenlabs" ? elevenLabsAPIKey : "" }
    var activeHomeAssistantVoice: String { ttsProvider == "homeassistant" ? homeAssistantVoice : "" }

    /// Older builds had no provider setting: a Home Assistant voice won, then an
    /// ElevenLabs key, then the iPhone voice. Keep whichever was speaking.
    mutating func chooseTTSProviderIfUnset() {
        guard ttsProvider.isEmpty else { return }
        ttsProvider = !homeAssistantVoice.isEmpty ? "homeassistant"
            : !elevenLabsAPIKey.isEmpty ? "elevenlabs" : "iphone"
    }
    /// "always": every sentence is sent. "wake": only sentences starting with
    /// "Hey Claude" (or the wake word), right after a glasses button press, or as
    /// a quick follow-up to a reply.
    var listenMode: String = "always"
    var wakeWord: String = "Claude"
    /// Background voices: ignore distant speech, let the assistant stay silent when it isn't addressed.
    var listening = ListeningSettings()
    /// Quick notes and meeting notes.
    var notes = NotesSettings()
    /// Ambient mode: automatic looks through the glasses, switched by Settings, voice, or places.
    var ambient = AmbientSettings()
    /// What the assistant is called on screen. Empty: the wake word, capitalised.
    var agentName: String = ""
    /// Lets the assistant ask this phone for a notification, reminder, calendar event or note (off until you turn it on).
    var allowPhoneActions = false
    /// Titles of recent notes in Spotlight.
    var spotlightNotes = false
    var assistantName: String {
        let own = agentName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !own.isEmpty { return own }
        return wakeWord.isEmpty ? "Assistant" : wakeWord.capitalized
    }
    /// Apple (on-device) voices for spoken replies, by AVSpeechSynthesisVoice identifier.
    /// Defaults: Ava (Premium), backup Ava (Enhanced). Blank = automatic: the best installed English voice.
    /// The backup is used when the main voice is no longer installed.
    var appleVoiceId: String = "com.apple.voice.premium.en-US.Ava"
    var appleBackupVoiceId: String = "com.apple.voice.enhanced.en-US.Ava"
    /// Who answers: "claude", "codex" (ChatGPT) or "gemini", and how hard it thinks
    /// (a `BrainTier`). Both are chosen from the chat header.
    var brainProvider: String = "claude"
    var brainTier: String = BrainTier.balanced.rawValue
    /// Experiments (Settings → Beta). All off by default.
    var beta = BetaFeatures()

    /// Host with whitespace, any scheme, path, or ":port" stripped, so a pasted
    /// "http://192.168.1.20:18790/" can't crash URL building.
    var cleanHost: String { Self.clean(gatewayHost) }
    var cleanAwayHost: String { Self.clean(awayHost) }

    static func clean(_ raw: String) -> String {
        var h = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = h.range(of: "://") { h = String(h[r.upperBound...]) }
        if let slash = h.firstIndex(of: "/") { h = String(h[..<slash]) }
        if h.filter({ $0 == ":" }).count == 1, let colon = h.firstIndex(of: ":") { h = String(h[..<colon]) }
        return h
    }

    /// False when the host is blank or points at the phone itself (localhost),
    /// which can never reach the Mac.
    static func isUsable(_ cleaned: String) -> Bool {
        #if targetEnvironment(simulator)
        if cleaned == "127.0.0.1" { return true }   // the Mac itself, for tools/test-rig.ts
        #endif
        let loopback: Set<String> = ["", "localhost", "127.0.0.1", "::1", "0.0.0.0"]
        return !loopback.contains(cleaned.lowercased())
    }

    var hostIsUsable: Bool { Self.isUsable(cleanHost) }
    var awayHostIsUsable: Bool { Self.isUsable(cleanAwayHost) }
    /// At least one of the two hosts can be tried.
    var anyHostIsUsable: Bool { hostIsUsable || awayHostIsUsable }

    /// Same settings, pointed at a different host.
    func using(host: String) -> ClaudeConfig {
        var c = self
        c.gatewayHost = host
        return c
    }

    var hostProblem: String {
        cleanHost.isEmpty
            ? "Enter your Mac's IP address in Settings → Host (it's shown on the dashboard at http://localhost:18790 on your Mac)."
            : "\"\(cleanHost)\" is this iPhone, not your Mac. Enter your Mac's IP address in Settings → Host (shown on the dashboard)."
    }

    /// Normalized Home Assistant base URL (adds http:// and :8123 when missing).
    var homeAssistantBaseURL: URL? {
        var raw = homeAssistantURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if !raw.contains("://") { raw = "http://" + raw }
        while raw.hasSuffix("/") { raw.removeLast() }
        guard var comps = URLComponents(string: raw), let host = comps.host, !host.isEmpty else { return nil }
        if comps.port == nil && comps.scheme == "http" { comps.port = 8123 }
        comps.path = ""
        return comps.url
    }

    var trimmedToken: String { channelToken.trimmingCharacters(in: .whitespacesAndNewlines) }

    var safePort: Int { (1...65535).contains(gatewayPort) ? gatewayPort : 18790 }

    var baseURL: URL {
        URL(string: "http://\(cleanHost.isEmpty ? "127.0.0.1" : cleanHost):\(safePort)") ?? URL(string: "http://127.0.0.1:18790")!
    }

    var wsURL: URL {
        var comps = URLComponents()
        comps.scheme = "ws"
        comps.host = cleanHost.isEmpty ? "127.0.0.1" : cleanHost
        comps.port = safePort
        comps.path = "/ws"
        // The token goes in the Authorization header (ClaudeBridge), not the URL,
        // because iOS includes the URL in error messages and logs.
        return comps.url ?? URL(string: "ws://127.0.0.1:18790/ws")!
    }

    var chatURL: URL { baseURL.appendingPathComponent("chat") }
    var healthURL: URL { baseURL.appendingPathComponent("health") }
    var toolsURL: URL { baseURL.appendingPathComponent("tools") }

    // MARK: - Persistence

    private static let storageKey = "ClaudeConfig"

    /// Secrets are kept in the Keychain; the JSON in UserDefaults leaves them out.
    func save() {
        SecretStore.set(channelToken, for: SecretStore.channelTokenAccount)
        SecretStore.set(elevenLabsAPIKey, for: SecretStore.elevenLabsAccount)
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
        shareConnection()
    }

    /// The share sheet, widgets and controls run outside the app; they read this copy from the shared Keychain group.
    func shareConnection() {
        var hosts: [String] = []
        if hostIsUsable { hosts.append(cleanHost) }
        if awayHostIsUsable { hosts.append(cleanAwayHost) }
        guard !hosts.isEmpty, !trimmedToken.isEmpty else { return }
        let c = SharedConnection(hosts: hosts, port: safePort, token: trimmedToken, agent: assistantName)
        if SharedConnection.load() != c { c.save() }
    }

    static func load() -> ClaudeConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              var config = try? JSONDecoder().decode(ClaudeConfig.self, from: data) else {
            var fresh = ClaudeConfig()
            fresh.channelToken = SecretStore.get(SecretStore.channelTokenAccount)
            fresh.elevenLabsAPIKey = SecretStore.get(SecretStore.elevenLabsAccount)
            fresh.chooseTTSProviderIfUnset()
            return fresh
        }
        // Older builds saved these two values in plain UserDefaults JSON. If the Keychain
        // has a value it wins; otherwise move the old value into the Keychain, then
        // rewrite the stored JSON without it.
        var migrated = false
        let kcToken = SecretStore.get(SecretStore.channelTokenAccount)
        if !kcToken.isEmpty { config.channelToken = kcToken } else if !config.channelToken.isEmpty { migrated = true }
        let kcKey = SecretStore.get(SecretStore.elevenLabsAccount)
        if !kcKey.isEmpty { config.elevenLabsAPIKey = kcKey } else if !config.elevenLabsAPIKey.isEmpty { migrated = true }
        config.chooseTTSProviderIfUnset()
        if migrated { config.save() }
        return config
    }
}

/// Generic Keychain storage for the app's secrets (channel token, ElevenLabs key).
/// `ThisDeviceOnly` keeps them out of backups and device migration.
enum SecretStore {
    static let channelTokenAccount = "channel-token"
    static let elevenLabsAccount = "elevenlabs-key"
    private static let service = "visionclaude.secrets"

    static func get(_ account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func set(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { SecItemDelete(base as CFDictionary); return }
        let data = Data(trimmed.utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

// Explicit keys: decoding still reads the two secret keys (to migrate old saves), encoding omits them.
extension ClaudeConfig {
    enum CodingKeys: String, CodingKey {
        case gatewayHost, gatewayPort, videoFrameInterval, videoJPEGQuality, speechPauseThreshold
        case elevenLabsAPIKey, elevenLabsVoiceId, channelToken, awayHost
        case homeAssistantURL, homeAssistantFirst, filmingMode, homeAssistantVoice, listenMode, wakeWord
        case appleVoiceId, appleBackupVoiceId, beta, ttsProvider, brainProvider, brainTier, listening, agentName, notes, allowPhoneActions, spotlightNotes, ambient
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(gatewayHost, forKey: .gatewayHost)
        try c.encode(gatewayPort, forKey: .gatewayPort)
        try c.encode(videoFrameInterval, forKey: .videoFrameInterval)
        try c.encode(videoJPEGQuality, forKey: .videoJPEGQuality)
        try c.encode(speechPauseThreshold, forKey: .speechPauseThreshold)
        try c.encode(elevenLabsVoiceId, forKey: .elevenLabsVoiceId)
        try c.encode(awayHost, forKey: .awayHost)
        try c.encode(homeAssistantURL, forKey: .homeAssistantURL)
        try c.encode(homeAssistantFirst, forKey: .homeAssistantFirst)
        try c.encode(filmingMode, forKey: .filmingMode)
        try c.encode(homeAssistantVoice, forKey: .homeAssistantVoice)
        try c.encode(listenMode, forKey: .listenMode)
        try c.encode(wakeWord, forKey: .wakeWord)
        try c.encode(appleVoiceId, forKey: .appleVoiceId)
        try c.encode(appleBackupVoiceId, forKey: .appleBackupVoiceId)
        try c.encode(beta, forKey: .beta)
        try c.encode(listening, forKey: .listening)
        try c.encode(agentName, forKey: .agentName)
        try c.encode(allowPhoneActions, forKey: .allowPhoneActions)
        try c.encode(spotlightNotes, forKey: .spotlightNotes)
        try c.encode(notes, forKey: .notes)
        try c.encode(ambient, forKey: .ambient)
        try c.encode(ttsProvider, forKey: .ttsProvider)
        try c.encode(brainProvider, forKey: .brainProvider)
        try c.encode(brainTier, forKey: .brainTier)
    }
}

// Decoding in an extension keeps the memberwise/default initializers, and
// decodeIfPresent lets settings saved by an older build (without newer keys) still load.
extension ClaudeConfig {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gatewayHost = try c.decodeIfPresent(String.self, forKey: .gatewayHost) ?? gatewayHost
        gatewayPort = try c.decodeIfPresent(Int.self, forKey: .gatewayPort) ?? gatewayPort
        videoFrameInterval = try c.decodeIfPresent(TimeInterval.self, forKey: .videoFrameInterval) ?? videoFrameInterval
        videoJPEGQuality = try c.decodeIfPresent(Double.self, forKey: .videoJPEGQuality) ?? videoJPEGQuality
        speechPauseThreshold = try c.decodeIfPresent(TimeInterval.self, forKey: .speechPauseThreshold) ?? speechPauseThreshold
        // 1.5 s (the old default) cut people off mid-thought; move it to the new default.
        if speechPauseThreshold == 1.5 { speechPauseThreshold = 2.0 }
        elevenLabsAPIKey = try c.decodeIfPresent(String.self, forKey: .elevenLabsAPIKey) ?? elevenLabsAPIKey
        elevenLabsVoiceId = try c.decodeIfPresent(String.self, forKey: .elevenLabsVoiceId) ?? elevenLabsVoiceId
        channelToken = try c.decodeIfPresent(String.self, forKey: .channelToken) ?? channelToken
        awayHost = try c.decodeIfPresent(String.self, forKey: .awayHost) ?? awayHost
        homeAssistantURL = try c.decodeIfPresent(String.self, forKey: .homeAssistantURL) ?? homeAssistantURL
        homeAssistantFirst = try c.decodeIfPresent(Bool.self, forKey: .homeAssistantFirst) ?? homeAssistantFirst
        filmingMode = try c.decodeIfPresent(Bool.self, forKey: .filmingMode) ?? filmingMode
        homeAssistantVoice = try c.decodeIfPresent(String.self, forKey: .homeAssistantVoice) ?? homeAssistantVoice
        listenMode = try c.decodeIfPresent(String.self, forKey: .listenMode) ?? listenMode
        wakeWord = try c.decodeIfPresent(String.self, forKey: .wakeWord) ?? wakeWord
        appleVoiceId = try c.decodeIfPresent(String.self, forKey: .appleVoiceId) ?? appleVoiceId
        appleBackupVoiceId = try c.decodeIfPresent(String.self, forKey: .appleBackupVoiceId) ?? appleBackupVoiceId
        beta = try c.decodeIfPresent(BetaFeatures.self, forKey: .beta) ?? beta
        listening = try c.decodeIfPresent(ListeningSettings.self, forKey: .listening) ?? listening
        agentName = try c.decodeIfPresent(String.self, forKey: .agentName) ?? agentName
        notes = try c.decodeIfPresent(NotesSettings.self, forKey: .notes) ?? notes
        ambient = try c.decodeIfPresent(AmbientSettings.self, forKey: .ambient) ?? ambient
        allowPhoneActions = try c.decodeIfPresent(Bool.self, forKey: .allowPhoneActions) ?? false
        spotlightNotes = try c.decodeIfPresent(Bool.self, forKey: .spotlightNotes) ?? false
        ttsProvider = try c.decodeIfPresent(String.self, forKey: .ttsProvider) ?? ttsProvider
        brainProvider = try c.decodeIfPresent(String.self, forKey: .brainProvider) ?? brainProvider
        brainTier = try c.decodeIfPresent(String.self, forKey: .brainTier) ?? brainTier
    }
}
