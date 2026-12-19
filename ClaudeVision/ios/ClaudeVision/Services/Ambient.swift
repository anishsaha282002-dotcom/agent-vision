import CoreLocation
import UIKit

/// Ambient mode: while it is on, a picture from the glasses is sent to the assistant every so often, but only when the
/// scene changed. Ambient mode is on when you switched it on (Settings, your voice or the assistant, each approved the
/// way that source requires) or while you are inside a place marked "on", and never while you are inside a "block" place.
/// Place rules use iOS region monitoring, so they keep working when the app is closed (iOS wakes it up at the door).
@MainActor
final class AmbientEngine: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = AmbientEngine()

    /// The settings are owned by SessionViewModel (it saves them); the engine reads this copy and reports edits it makes.
    private(set) var settings = AmbientSettings()
    var onSettingsChanged: ((AmbientSettings) -> Void)?
    /// Says something short out loud / shows it (turned on, turned off, blocked).
    var announce: ((String) -> Void)?
    /// A picture of what the glasses see now, as JPEG. Nil: glasses not ready.
    var captureFrame: (() async -> Data?)?
    /// True when a glance would get in the way (the user is talking, the assistant is speaking, meeting notes are running).
    var isBusy: (() -> Bool)?
    /// Tells the server the state (so it accepts frames and can answer "is ambient on?").
    var pushState: (([String: Any]) -> Void)?
    /// Reads the home address from the Mac's Contacts card and adds it as an automatic place. Returns what to tell the user.
    var fetchHome: (() async -> String)?
    /// The short-term memories waiting for review, and a decision on one (promote or dismiss). For the Settings screen.
    var fetchStaged: (() async -> [ClaudeBridge.StagedItem]?)?
    var decideStaged: ((String, Bool) async -> String)?
    /// Sends one picture. Returns the server's answer: `sent`, and why not.
    var upload: ((Data) async -> (sent: Bool, reason: String))?

    @Published private(set) var isActive = false
    /// Ambient mode is on and the listening sense is switched on.
    @Published private(set) var isListening = false
    /// Told when listening starts or stops (so what was heard can be handled).
    var listeningChanged: ((Bool) -> Void)?
    /// You arrived at a place that has a briefing switched on.
    var onArrive: ((AmbientPlace) -> Void)?
    private var lastBriefed: [String: Date] = [:]
    @Published private(set) var reason = "off"
    @Published private(set) var lastGlance: Date?
    @Published private(set) var glancesThisHour = 0
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined

    private let manager = CLLocationManager()
    private var inside: Set<String> = []          // place ids the phone is currently inside
    private var loop: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var lastSignature: [UInt8]?
    private var sentTimes: [Date] = []
    private var mutedUntil = Date.distantPast
    private var locationWaiters: [CheckedContinuation<CLLocation?, Never>] = []
    private var authWaiters: [CheckedContinuation<Void, Never>] = []

    override init() {
        super.init()
        manager.delegate = self
        authorization = manager.authorizationStatus
    }

    // MARK: Settings

    /// Called whenever the settings change (from the Settings screen, or after an edit made here).
    func apply(_ new: AmbientSettings) {
        let placesChanged = new.places != settings.places
        settings = new
        if placesChanged { syncRegions() }
        // A time limit that ran out while the app was closed: the switch goes off now.
        if new.enabled, let until = new.manualUntil, until <= Date() { edit { $0.enabled = false; $0.manualUntil = nil }; return }
        scheduleExpiry()
        refresh()
    }

    /// A spoken command answers for itself; the automatic "Ambient mode on" line stays quiet for a moment.
    func muteAnnouncements(for seconds: Double = 2) { mutedUntil = Date().addingTimeInterval(seconds) }

    private func edit(_ change: (inout AmbientSettings) -> Void) {
        var s = settings
        change(&s)
        guard s != settings else { return }
        let placesChanged = s.places != settings.places
        settings = s
        if placesChanged { syncRegions() }
        onSettingsChanged?(s)
        scheduleExpiry()
        refresh()
    }

    // MARK: State

    private var manualActive: Bool {
        guard settings.enabled else { return false }
        if let until = settings.manualUntil, until <= Date() { return false }
        return true
    }
    private var blockingPlace: AmbientPlace? { settings.places.first { $0.isBlock && inside.contains($0.id) } }
    private var autoPlace: AmbientPlace? { settings.places.first { !$0.isBlock && inside.contains($0.id) } }

    /// Recomputes whether ambient mode is on, starts or stops the loop and tells the server.
    func refresh(announceChange: Bool = true) {
        let was = isActive
        let wasReason = reason
        if let block = blockingPlace {
            isActive = false
            reason = manualActive || autoPlace != nil ? "paused at \(block.name)" : "off"
        } else if manualActive {
            isActive = true
            reason = "turned on"
        } else if let place = autoPlace {
            isActive = true
            reason = "at \(place.name)"
        } else {
            isActive = false
            reason = "off"
        }
        if isActive != was || reason != wasReason {
            pushStateNow()
            if announceChange, settings.announce, Date() >= mutedUntil {
                if isActive && !was { announce?("Ambient mode on, \(reason == "turned on" ? "from now" : reason).") }
                else if !isActive && was { announce?("Ambient mode off.") }
                else if isActive { announce?("Ambient mode, \(reason).") }
                else if reason.hasPrefix("paused") { announce?("Ambient mode is paused. \(reason.capitalizedFirst).") }
            }
        }
        if isActive && settings.look { startLoop() } else { stopLoop() }
        let listening = isActive && settings.listen
        if listening != isListening { isListening = listening; listeningChanged?(listening) }
    }

    /// The name of the place you are in that is turning ambient mode on, if any.
    var currentPlaceName: String? { autoPlace?.name }

    /// "turn on ambient listening": switches the sense on, and ambient mode with it if it was off.
    func setListen(_ on: Bool) -> String {
        edit { $0.listen = on }
        if on { if !isActive && !settings.enabled { _ = turnOn() }; return "Ambient listening is on: I'll keep short notes on decisions, to-dos and facts from what you say, and check them with you before anything reaches your vault." }
        return endIfNoSense("Ambient listening is off.")
    }

    func setLook(_ on: Bool) -> String {
        edit { $0.look = on }
        if on { if !isActive && !settings.enabled { _ = turnOn() }; return "Ambient vision is on." }
        return endIfNoSense("Ambient vision is off.")
    }

    private func endIfNoSense(_ text: String) -> String {
        if !settings.look && !settings.listen && settings.enabled { _ = turnOff(); return text + " Nothing is left running, so ambient mode is off." }
        return text
    }

    func pushStateNow() {
        pushState?(["type": "ambient_state", "active": isActive, "reason": reason, "places": settings.places.count,
                    "maxPerHour": settings.maxPerHour, "intervalSeconds": settings.intervalSeconds])
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        guard settings.enabled, let until = settings.manualUntil else { return }
        expiry = Task { [weak self] in
            let wait = until.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let self else { return }
            self.edit { $0.enabled = false; $0.manualUntil = nil }
        }
    }

    // MARK: Turning it on and off

    @discardableResult
    func turnOn(minutes: Int? = nil) -> String {
        let limit = minutes ?? (settings.autoOffMinutes > 0 ? settings.autoOffMinutes : nil)
        edit { $0.enabled = true; $0.manualUntil = limit.map { Date().addingTimeInterval(Double($0) * 60) } }
        lastSignature = nil   // the first look after turning on is always sent
        if let block = blockingPlace { return "Ambient mode is on, but paused because you are at \(block.name)." }
        guard let limit else { return "Ambient mode is on until you turn it off." }
        return "Ambient mode is on for \(Self.duration(limit))."
    }

    @discardableResult
    func turnOff() -> String {
        edit { $0.enabled = false; $0.manualUntil = nil }
        if let place = autoPlace { return "Ambient mode is off, but it will stay on while you are at \(place.name) because of that rule." }
        return "Ambient mode is off."
    }

    func statusText() -> String {
        let base: String
        if isActive { base = "Ambient mode is on (\(reason)), \(senseText)." }
        else if reason.hasPrefix("paused") { base = "Ambient mode is paused: \(reason)." }
        else { base = "Ambient mode is off." }
        let auto = settings.places.filter { !$0.isBlock }.count, blocked = settings.places.count - auto
        var parts = [base]
        if auto + blocked > 0 { parts.append("\(auto) automatic place\(auto == 1 ? "" : "s"), \(blocked) blocked.") }
        if isActive, let last = lastGlance { parts.append("Last look \(Self.ago(last)).") }
        if authorization != .authorizedAlways, !settings.places.isEmpty { parts.append("Place rules need Location set to Always in iPhone Settings.") }
        return parts.joined(separator: " ")
    }

    private var senseText: String {
        switch (settings.look, settings.listen) {
        case (true, true): return "looking and listening"
        case (true, false): return "looking"
        case (false, true): return "listening"
        default: return "nothing selected"
        }
    }

    func listText() -> String {
        guard !settings.places.isEmpty else { return "There are no ambient mode rules. Say add my current location to auto ambient, or add my home to auto ambient." }
        let rules = settings.places.map { "\($0.name): \($0.isBlock ? "never" : "automatic"), \(Int($0.radius)) metres" }.joined(separator: "; ")
        return "\(settings.places.count) rule\(settings.places.count == 1 ? "" : "s"). \(rules). \(settings.enabled ? "The switch is on." : "The switch is off.")"
    }

    // MARK: Places

    enum PlaceResult { case added(AmbientPlace), exists(AmbientPlace), failed(String) }

    func addCurrentLocation(name: String?, radius: Double = 150, block: Bool, source: String) async -> PlaceResult {
        guard settings.places.count < AmbientSettings.maxPlaces else { return .failed("You already have \(AmbientSettings.maxPlaces) place rules, the most iOS allows. Remove one first.") }
        guard await ensureAuthorized() else { return .failed("Allow Location for Agent Vision in iPhone Settings, then try again.") }
        guard let here = await currentLocation() else { return .failed("I couldn't get your location. Location may be set to only While Using the app. Set it to Always for VisionClaude in Settings, then try again.") }
        let label = (name?.isEmpty == false ? name : await placeName(here)) ?? "Place \(settings.places.count + 1)"
        return add(AmbientPlace(name: label, latitude: here.coordinate.latitude, longitude: here.coordinate.longitude,
                                radius: max(50, min(1000, radius)), mode: block ? "block" : "on", source: source))
    }

    func addAddress(_ address: String, name: String?, radius: Double = 150, block: Bool, source: String) async -> PlaceResult {
        guard settings.places.count < AmbientSettings.maxPlaces else { return .failed("You already have \(AmbientSettings.maxPlaces) place rules, the most iOS allows. Remove one first.") }
        guard let coordinate = await geocode(address) else { return .failed("I couldn't find that address on the map.") }
        return add(AmbientPlace(name: name?.isEmpty == false ? name! : "Place \(settings.places.count + 1)", latitude: coordinate.latitude, longitude: coordinate.longitude,
                                radius: max(50, min(1000, radius)), mode: block ? "block" : "on", source: source))
    }

    /// Home address(es) from the Contacts card on the Mac. Skips ones that are already a rule.
    func importHome(_ addresses: [(name: String, address: String)]) async -> String {
        var added: [String] = [], skipped = 0, failed = 0
        for item in addresses.prefix(4) {
            guard let coordinate = await geocode(item.address) else { failed += 1; continue }
            if settings.places.contains(where: { !$0.isBlock && Self.distance($0.latitude, $0.longitude, coordinate.latitude, coordinate.longitude) < 120 }) { skipped += 1; continue }
            let name = uniqueName(item.name)
            switch add(AmbientPlace(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude, radius: 150, mode: "on", source: "contacts")) {
            case .added: added.append(name)
            case .exists: skipped += 1
            case .failed: failed += 1
            }
        }
        var parts: [String] = []
        if !added.isEmpty { parts.append("Added \(added.joined(separator: ", ")) as automatic ambient places") }
        if skipped > 0 { parts.append("\(skipped) already set up") }
        if failed > 0 { parts.append("\(failed) address\(failed == 1 ? "" : "es") not found on the map") }
        return parts.isEmpty ? "No home address was added." : parts.joined(separator: "; ") + "."
    }

    func remove(named name: String) -> String {
        let lower = name.lowercased()
        let matches = settings.places.filter { $0.name.lowercased() == lower } + settings.places.filter { $0.name.lowercased() != lower && $0.name.lowercased().contains(lower) }
        guard let place = matches.first else { return "There is no ambient place called \(name)." }
        edit { $0.places.removeAll { $0.id == place.id } }
        inside.remove(place.id)
        refresh()
        return "Removed \(place.name) from ambient mode."
    }

    /// A place by the name you said ("home", "the garage"): exact first, then part of a name.
    func place(named name: String) -> AmbientPlace? {
        let lower = name.lowercased().trimmingCharacters(in: .whitespaces)
        return settings.places.first { $0.name.lowercased() == lower } ?? settings.places.first { $0.name.lowercased().contains(lower) || lower.contains($0.name.lowercased()) }
    }

    func setBrief(named name: String, on: Bool) -> String {
        guard let place = place(named: name) else { return "I don't have a place called \(name). Say add my current location as \(name) first." }
        edit { s in if let i = s.places.firstIndex(where: { $0.id == place.id }) { s.places[i].brief = on } }
        return on ? "I'll brief you when you get to \(place.name)." : "No more briefings at \(place.name)."
    }

    func clearPlaces() -> String {
        let n = settings.places.count
        guard n > 0 else { return "There were no ambient rules." }
        edit { $0.places = [] }
        inside = []
        refresh()
        return "Removed all \(n) ambient rule\(n == 1 ? "" : "s")."
    }

    private func add(_ place: AmbientPlace) -> PlaceResult {
        if let near = settings.places.first(where: { $0.mode == place.mode && Self.distance($0.latitude, $0.longitude, place.latitude, place.longitude) < 40 }) { return .exists(near) }
        var p = place
        p.name = uniqueName(p.name)
        edit { $0.places.append(p) }
        requestAlwaysIfNeeded()
        manager.requestState(for: region(p))
        return .added(p)
    }

    private func uniqueName(_ name: String) -> String {
        var candidate = name, n = 2
        while settings.places.contains(where: { $0.name.lowercased() == candidate.lowercased() }) { candidate = "\(name) \(n)"; n += 1 }
        return candidate
    }

    // MARK: Regions

    private func region(_ p: AmbientPlace) -> CLCircularRegion {
        let r = CLCircularRegion(center: CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude),
                                 radius: min(p.radius, manager.maximumRegionMonitoringDistance), identifier: p.id)
        r.notifyOnEntry = true
        r.notifyOnExit = true
        return r
    }

    private func syncRegions() {
        let wanted = Set(settings.places.map(\.id))
        for r in manager.monitoredRegions where !wanted.contains(r.identifier) { manager.stopMonitoring(for: r) }
        inside = inside.intersection(wanted)
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return }
        for p in settings.places {
            let r = region(p)
            manager.startMonitoring(for: r)
            manager.requestState(for: r)
        }
        if !settings.places.isEmpty { requestAlwaysIfNeeded() }
    }

    private func requestAlwaysIfNeeded() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }

    // MARK: Location

    private func ensureAuthorized() async -> Bool {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                authWaiters.append(c)
                Task { [weak self] in try? await Task.sleep(for: .seconds(45)); self?.resumeAuthWaiters() }
            }
        }
        return [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus)
    }

    private func resumeAuthWaiters() { let w = authWaiters; authWaiters = []; w.forEach { $0.resume() } }

    private func currentLocation() async -> CLLocation? {
        if let recent = manager.location, recent.timestamp.timeIntervalSinceNow > -20, recent.horizontalAccuracy > 0, recent.horizontalAccuracy < 100 { return recent }
        return await withCheckedContinuation { (c: CheckedContinuation<CLLocation?, Never>) in
            locationWaiters.append(c)
            manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            manager.requestLocation()
            Task { [weak self] in try? await Task.sleep(for: .seconds(20)); self?.resumeLocationWaiters(nil) }
        }
    }

    private func resumeLocationWaiters(_ location: CLLocation?) { let w = locationWaiters; locationWaiters = []; w.forEach { $0.resume(returning: location) } }

    private func geocode(_ address: String) async -> CLLocationCoordinate2D? {
        await withCheckedContinuation { (c: CheckedContinuation<CLLocationCoordinate2D?, Never>) in
            CLGeocoder().geocodeAddressString(address) { places, _ in c.resume(returning: places?.first?.location?.coordinate) }
        }
    }

    private func placeName(_ location: CLLocation) async -> String? {
        await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            CLGeocoder().reverseGeocodeLocation(location) { places, _ in
                let p = places?.first
                c.resume(returning: p?.areasOfInterest?.first ?? p?.name)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in self.resumeLocationWaiters(locations.last) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.resumeLocationWaiters(nil) }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.authorization = manager.authorizationStatus
            self.resumeAuthWaiters()
            if manager.authorizationStatus == .authorizedWhenInUse, !self.settings.places.isEmpty { manager.requestAlwaysAuthorization() }
            if [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) { self.syncRegions() }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        Task { @MainActor in
            let fresh = self.inside.insert(region.identifier).inserted
            self.refresh()
            // A briefing at most once every four hours per place.
            if fresh, let place = self.settings.places.first(where: { $0.id == region.identifier }), place.brief, !place.isBlock,
               Date().timeIntervalSince(self.lastBriefed[place.id] ?? .distantPast) > 4 * 3600 {
                self.lastBriefed[place.id] = Date()
                self.onArrive?(place)
            }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        Task { @MainActor in self.inside.remove(region.identifier); self.refresh() }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
        Task { @MainActor in
            guard state != .unknown else { return }   // "still working it out" is not "left"
            if state == .inside { self.inside.insert(region.identifier) } else { self.inside.remove(region.identifier) }
            self.refresh(announceChange: true)
        }
    }

    // MARK: Looking

    private func startLoop() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            // First look soon after turning on, then every interval.
            try? await Task.sleep(for: .seconds(4))
            while !Task.isCancelled {
                guard let self, self.isActive else { return }
                await self.glance()
                try? await Task.sleep(for: .seconds(Double(self.settings.intervalSeconds)))
            }
        }
    }

    private func stopLoop() {
        loop?.cancel()
        loop = nil
        lastSignature = nil
    }

    /// One look: skipped when busy, when the picture is dark or covered, or when nothing changed.
    func glance() async {
        guard isActive, isBusy?() != true else { return }
        sentTimes = sentTimes.filter { $0.timeIntervalSinceNow > -3600 }
        glancesThisHour = sentTimes.count
        guard sentTimes.count < settings.maxPerHour else { return }
        guard let data = await captureFrame?(), let image = UIImage(data: data) else { return }
        guard isActive else { return }
        guard let signature = Self.signature(of: image) else { return }
        guard !Self.isDark(signature) else { return }
        if let last = lastSignature, Self.difference(last, signature) < settings.changeThreshold { return }
        guard let jpeg = Self.shrunk(image), let reply = await upload?(jpeg) else { return }
        if reply.sent {
            lastSignature = signature
            lastGlance = Date()
            sentTimes.append(Date())
            glancesThisHour = sentTimes.count
        } else if reply.reason == "off" {
            pushStateNow()    // the server missed that ambient mode is on
        } else if reply.reason == "hourly limit" {
            sentTimes = Array(repeating: Date(), count: settings.maxPerHour)
        }
    }

    // MARK: Picture helpers

    /// 24 x 24 grey thumbnail used to tell whether the scene changed. Never leaves the phone.
    static func signature(of image: UIImage) -> [UInt8]? {
        guard let cg = image.cgImage else { return nil }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return ok ? pixels : nil
    }

    /// Fraction (0...1) by which two signatures differ, after removing overall brightness drift.
    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        let meanA = Double(a.reduce(0) { $0 + Int($1) }) / Double(a.count)
        let meanB = Double(b.reduce(0) { $0 + Int($1) }) / Double(b.count)
        var total = 0.0
        for i in 0..<a.count { total += abs((Double(a[i]) - meanA) - (Double(b[i]) - meanB)) }
        return total / Double(a.count) / 255.0 * 4
    }

    /// A lens covered by a hand or a pocket: almost black.
    static func isDark(_ signature: [UInt8]) -> Bool {
        Double(signature.reduce(0) { $0 + Int($1) }) / Double(max(signature.count, 1)) < 14
    }

    static func shrunk(_ image: UIImage, longEdge: CGFloat = 1024) -> Data? {
        let scale = min(1, longEdge / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.6) { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    // MARK: Text helpers

    static func distance(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        CLLocation(latitude: lat1, longitude: lon1).distance(from: CLLocation(latitude: lat2, longitude: lon2))
    }

    static func duration(_ minutes: Int) -> String {
        if minutes % 60 == 0 { let h = minutes / 60; return "\(h) hour\(h == 1 ? "" : "s")" }
        if minutes > 60 { return "\(minutes / 60) hour\(minutes / 60 == 1 ? "" : "s") \(minutes % 60) minutes" }
        return "\(minutes) minutes"
    }

    static func ago(_ date: Date) -> String {
        let s = Int(-date.timeIntervalSinceNow)
        if s < 90 { return "a moment ago" }
        return s < 5400 ? "\(max(1, s / 60)) minutes ago" : "\(s / 3600) hours ago"
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
