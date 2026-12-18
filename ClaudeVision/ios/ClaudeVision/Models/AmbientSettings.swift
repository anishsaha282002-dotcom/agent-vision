import Foundation

/// A place that changes ambient mode by itself.
struct AmbientPlace: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var latitude: Double
    var longitude: Double
    /// Metres.
    var radius: Double = 150
    /// "on": ambient mode starts by itself while you are here. "block": it never runs here, even if switched on.
    var mode = "on"
    /// Where the rule came from: "voice", "settings", "contacts" or "assistant".
    var source = "voice"

    /// On arrival, say a short briefing: what is next on the calendar, what is due, what is waiting in the inbox.
    var brief = false

    var isBlock: Bool { mode == "block" }

    enum CodingKeys: String, CodingKey { case id, name, latitude, longitude, radius, mode, source, brief }
    init(name: String, latitude: Double, longitude: Double, radius: Double = 150, mode: String = "on", source: String = "voice") {
        self.name = name; self.latitude = latitude; self.longitude = longitude; self.radius = radius; self.mode = mode; self.source = source
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decode(String.self, forKey: .name)
        latitude = try c.decode(Double.self, forKey: .latitude)
        longitude = try c.decode(Double.self, forKey: .longitude)
        radius = try c.decodeIfPresent(Double.self, forKey: .radius) ?? 150
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "on"
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "voice"
        brief = try c.decodeIfPresent(Bool.self, forKey: .brief) ?? false
    }
}

/// Settings → Ambient mode.
struct AmbientSettings: Codable, Equatable {
    /// The switch. Spoken commands and the assistant flip this same switch.
    var enabled = false
    /// When the switch was turned on for a limited time ("for two hours"), the moment it turns itself off again.
    var manualUntil: Date?
    /// Seconds between looks. Only a changed scene is actually sent.
    var intervalSeconds = 30
    /// "low", "normal" or "high": how much the scene must change before a picture is sent.
    var sensitivity = "normal"
    /// Hard limit on pictures sent to the assistant per hour.
    var maxPerHour = 12
    /// Minutes the switch stays on before turning itself off. 0: stays on until you turn it off.
    var autoOffMinutes = 240
    /// Say a short line when ambient mode turns on or off.
    var announce = true
    /// Places that turn it on by themselves (or keep it off).
    var places: [AmbientPlace] = []
    /// What ambient mode does while it is on. Looking = pictures from the glasses; listening = short-term memories from what you say.
    var look = true
    var listen = false
    /// Minutes between memory extractions while listening.
    var listenEveryMinutes = 10
    /// A daily reminder to review what ambient mode picked up.
    var reviewReminder = true
    var reviewHour = 18

    static let maxPlaces = 15

    enum CodingKeys: String, CodingKey {
        case enabled, manualUntil, intervalSeconds, sensitivity, maxPerHour, autoOffMinutes, announce, places
        case look, listen, listenEveryMinutes, reviewReminder, reviewHour
    }
    init() {}
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        manualUntil = try c.decodeIfPresent(Date.self, forKey: .manualUntil)
        intervalSeconds = min(600, max(10, try c.decodeIfPresent(Int.self, forKey: .intervalSeconds) ?? intervalSeconds))
        sensitivity = try c.decodeIfPresent(String.self, forKey: .sensitivity) ?? sensitivity
        maxPerHour = min(60, max(1, try c.decodeIfPresent(Int.self, forKey: .maxPerHour) ?? maxPerHour))
        autoOffMinutes = max(0, try c.decodeIfPresent(Int.self, forKey: .autoOffMinutes) ?? autoOffMinutes)
        announce = try c.decodeIfPresent(Bool.self, forKey: .announce) ?? announce
        look = try c.decodeIfPresent(Bool.self, forKey: .look) ?? look
        listen = try c.decodeIfPresent(Bool.self, forKey: .listen) ?? listen
        listenEveryMinutes = min(60, max(2, try c.decodeIfPresent(Int.self, forKey: .listenEveryMinutes) ?? listenEveryMinutes))
        reviewReminder = try c.decodeIfPresent(Bool.self, forKey: .reviewReminder) ?? reviewReminder
        reviewHour = min(23, max(0, try c.decodeIfPresent(Int.self, forKey: .reviewHour) ?? reviewHour))
        places = Array((try c.decodeIfPresent([AmbientPlace].self, forKey: .places) ?? []).prefix(Self.maxPlaces))
    }

    /// Fraction of the picture (0...1) that has to change before a new one is sent.
    var changeThreshold: Double {
        switch sensitivity {
        case "low": return 0.12
        case "high": return 0.035
        default: return 0.07
        }
    }
}
