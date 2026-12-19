import Foundation
import Combine
import UIKit
import MWDATCore
import MWDATCamera
import MWDATInputs

@MainActor
class RayBanManager: NSObject, ObservableObject, FrameSource {

    // MARK: - FrameSource Protocol

    @Published var latestFrame: Data?
    @Published var latestImage: UIImage?
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var connectionStatus: FrameSourceStatus = .disconnected
    @Published var frameCount: Int = 0

    let sourceType: FrameSourceType = .rayBan

    // MARK: - State

    @Published var glassesName: String = "Not Connected"
    @Published var hasActiveDevice: Bool = false
    @Published var registrationState: String = "unregistered"
    @Published var isRegistered: Bool = false
    /// Glasses battery percent and charging, live from the SDK (nil until known).
    @Published var batteryLevel: Int?
    @Published var isCharging: Bool = false
    private var batteryToken: (any AnyListenerToken)?
    /// One line with everything the SDK reports about the glasses (model, link, worn, hinge, battery).
    @Published var deviceSummary: String = "No glasses detected"
    /// The last glasses problem in plain words (nil when fine). The same text goes to the log.
    @Published var lastIssue: String?
    private var snapshot = ""
    private var stateKey = ""
    private var retryTask: Task<Void, Never>?
    private var devicesTask: Task<Void, Never>?
    /// Unregistration was requested (Meta AI shows "Disconnect this app?"); register again once it completes.
    private var reRegisterAfterUnregister = false

    // DAT SDK 1.x: DeviceSession -> Camera -> Stream
    private var deviceSession: DeviceSession?
    private var camera: Camera?
    private var inputs: Inputs?
    private var inputsTask: Task<Void, Never>?
    /// Called on the main actor when a glasses button or touchpad press should
    /// start listening (capture button press, touchpad tap, action button).
    var onTalkPressed: ((String) -> Void)?
    /// Called when the capture button is double-pressed: look (camera) and listen.
    var onLookPressed: ((String) -> Void)?
    /// The camera only runs on demand (double press, or a request that needs to see).
    @Published private(set) var cameraOn = false
    private var framesSinceStart = 0
    private var cameraRetries = 0
    private var cameraStarting = false
    private var cameraAfterRestart = false
    private var lastCameraSessionRestart = Date.distantPast
    private var cameraStartBegan = Date.distantPast
    private var cameraIdleTimer: Timer?
    private static let cameraIdleSeconds: TimeInterval = 25
    private var deviceSelector: AutoDeviceSelector?
    private let sessionTokens = ListenerTokenBag()
    private let streamTokens = ListenerTokenBag()
    private var deviceMonitorTask: Task<Void, Never>?
    private var registrationTask: Task<Void, Never>?
    /// start() was asked for before registration finished; resume once registered.
    private var startAfterRegistration = false

    private var frameInterval: TimeInterval = 1.0
    private var jpegQuality: CGFloat = 0.5
    private var lastCaptureTime: Date = .distantPast

    // MARK: - Configuration

    func configure(frameInterval: TimeInterval = 1.0, jpegQuality: CGFloat = 0.5) {
        self.frameInterval = frameInterval
        self.jpegQuality = jpegQuality
    }

    // MARK: - Registration (MUST complete before streaming)

    func startMonitoringRegistration() {
        guard DATSDK.ready else { print("[RayBan] Meta SDK not configured; glasses disabled"); return }
        let wearables = Wearables.shared
        registrationTask = Task { @MainActor in
            for await state in wearables.registrationStateStream() {
                switch state {
                case .registered:
                    self.registrationState = "registered"
                    self.isRegistered = true
                    print("[RayBan] Registration complete")
                    if self.startAfterRegistration {
                        self.startAfterRegistration = false
                        try? self.start()
                    }
                case .registering:
                    self.registrationState = "registering"
                    print("[RayBan] Registration in progress...")
                case .available, .unavailable:
                    self.registrationState = "unregistered"
                    self.isRegistered = false
                    print("[RayBan] Not registered")
                    if self.reRegisterAfterUnregister {
                        self.reRegisterAfterUnregister = false
                        print("[RayBan] Unregistered; registering again")
                        self.startAfterRegistration = true
                        Task { await self.register() }
                    }
                @unknown default:
                    break
                }
            }
        }

        // Check current state
        let currentState = wearables.registrationState
        switch currentState {
        case .registered:
            isRegistered = true
            registrationState = "registered"
        case .registering:
            registrationState = "registering"
        case .available, .unavailable:
            registrationState = "unregistered"
        @unknown default:
            break
        }
    }

    /// force: open Meta AI again even when already registered (wakes the glasses link and re-approves).
    func register(force: Bool = false) async {
        guard DATSDK.ready else { print("[RayBan] Meta SDK not configured; glasses disabled"); return }
        guard !isRegistered || force else {
            print("[RayBan] Already registered")
            return
        }
        if force {
            print("[RayBan] Forced registration (registered=\(isRegistered), state=\(Wearables.shared.registrationState))")
            // Drop the current glasses session, then restart it as soon as registration completes.
            stop()
            startAfterRegistration = true
            if isRegistered {
                // The app can believe it is registered while Meta AI has no working link for it.
                // Meta AI shows "Disconnect this app?"; once that is confirmed the registration state
                // changes and the monitor below registers again (Meta AI then asks for approval).
                reRegisterAfterUnregister = true
                do {
                    try await Wearables.shared.startUnregistration()
                    print("[RayBan] Unregistration started in Meta AI; waiting for it to be confirmed there")
                    return
                } catch {
                    print("[RayBan] Unregistration failed: \(error); registering directly")
                    reRegisterAfterUnregister = false
                }
            }
        }

        do {
            print("[RayBan] Starting registration with Meta AI...")
            connectionStatus = .connecting
            try await Wearables.shared.startRegistration()
        } catch {
            print("[RayBan] Registration error: \(error)")
            connectionStatus = .error("Registration failed: \(error.localizedDescription)")
        }
    }

    // MARK: - FrameSource Implementation

    func start() throws {
        guard DATSDK.ready else { print("[RayBan] Meta SDK not configured; glasses disabled"); return }
        guard !isRunning, deviceSelector == nil else { return }

        let wearables = Wearables.shared
        if wearables.registrationState == .registered {
            isRegistered = true
            registrationState = "registered"
        }
        guard isRegistered else {
            print("[RayBan] Not registered (state: \(wearables.registrationState)) — starting registration first")
            connectionStatus = .error("Approve VisionClaude in the Meta AI app (Settings → Connect Glasses via Meta AI).")
            startAfterRegistration = true
            Task { await register() }
            return
        }

        connectionStatus = .connecting
        let selector = AutoDeviceSelector(wearables: wearables)
        deviceSelector = selector

        // Create the session only once the selector has an active device;
        // creating it earlier fails with noEligibleDevice.
        deviceMonitorTask = Task { @MainActor in
            for await device in selector.activeDeviceStream() {
                self.hasActiveDevice = device != nil
                self.glassesName = device != nil ? "Glasses" : "No Device"
                print("[RayBan] Active device: \(device != nil)")
                if device == nil {
                    self.snapshot = ""
                    self.deviceSummary = "No glasses detected"
                    self.lastIssue = "No glasses detected. Switch them on, wear them with the arms open, and check Meta AI shows them connected."
                }
                if let id = device { self.logDevice(id); self.watchBattery(id) }
                if device != nil && self.deviceSession == nil {
                    await self.waitForAudioToSettle()
                    if self.deviceSession == nil, self.deviceSelector === selector {
                        self.startSession(with: selector)
                    }
                }
            }
            print("[RayBan] Active-device stream ended")
        }

        // What the SDK knows about, right now and whenever it changes.
        logKnownDevices(wearables.devices, reason: "start")
        devicesTask?.cancel()
        devicesTask = Task { @MainActor in
            for await ids in wearables.devicesStream() {
                self.logKnownDevices(ids, reason: "device list changed")
            }
        }
        Task { @MainActor in
            for p in [Permission.camera, Permission.microphone] {
                do {
                    let status = try await wearables.checkPermissionStatus(p)
                    print("[RayBan] Permission \(p): \(status)")
                } catch {
                    print("[RayBan] Permission \(p) check failed: \(error)")
                }
            }
        }

        // Watchdog: while there is no active device, log what the SDK sees every 10 s for a minute,
        // and say it out loud in the UI after 20 s.
        Task { @MainActor in
            for i in 1...6 {
                try? await Task.sleep(for: .seconds(10))
                guard self.deviceSelector === selector, !self.hasActiveDevice else { return }
                self.logKnownDevices(Wearables.shared.devices, reason: "no active device after \(i * 10)s")
                if i == 2 {
                    let msg = "No glasses detected after 20 s. Switch them on, wear them with the arms open, and check Meta AI shows them connected."
                    print("[RayBan] \(msg) registration=\(Wearables.shared.registrationState)")
                    self.lastIssue = msg
                    self.connectionStatus = .error(msg)
                }
            }
        }
    }

    /// Log every device the SDK knows about with its full state, even when none is "active".
    private func logKnownDevices(_ ids: [DeviceIdentifier], reason: String) {
        print("[RayBan] Known devices (\(reason)): \(ids.count)")
        for id in ids {
            guard let d = Wearables.shared.deviceForIdentifier(id) else {
                print("[RayBan]   \(id): no metadata")
                continue
            }
            let line = describe(name: d.nameOrId(), type: d.deviceType(), link: d.linkState, compat: d.compatibility(),
                                battery: d.batteryLevel, charging: d.chargingState, don: d.donState,
                                hinge: d.hingeState, thermal: d.thermalLevel)
            print("[RayBan]   \(line)")
            if !hasActiveDevice { deviceSummary = "Seen but not active: \(line)" }
        }
    }

    private var sessionAttempts = 0

    /// True when the app was built with VC_WIFI_STREAMING = YES (Config/Local.xcconfig). Xcode writes the
    /// value into Info.plist (VCWiFiStreaming) along with the `_bonjour._tcp` service Meta's SDK needs.
    static let usesWiFiStreaming: Bool =
        (Bundle.main.object(forInfoDictionaryKey: "VCWiFiStreaming") as? String)?.uppercased() == "YES"

    /// Meta: "the HFP route must be settled before the stream starts."
    /// Wait until the glasses mic is the input and the route has been quiet for 2s (max ~8s).
    private func waitForAudioToSettle() async {
        let audio = AudioSessionManager.shared
        for _ in 0..<16 {
            if audio.hasGlassesMic && Date().timeIntervalSince(audio.lastRouteChange) >= 2.0 { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        print("[RayBan] Audio settled (glasses mic: \(audio.hasGlassesMic)) — starting session")
    }

    private func describe(name: String, type: DeviceType, link: LinkState, compat: Compatibility, battery: Int?,
                           charging: ChargingState, don: DonState, hinge: HingeState, thermal: ThermalLevel) -> String {
        "\(name) type=\(type.rawValue) link=\(link) compat=\(compat) battery=\(battery.map { "\($0)%" } ?? "?") charging=\(charging) worn=\(don) hinge=\(hinge) thermal=\(thermal)"
    }

    private func watchBattery(_ id: DeviceIdentifier) {
        guard let d = Wearables.shared.deviceForIdentifier(id) else { return }
        batteryLevel = d.batteryLevel
        isCharging = d.chargingState == .charging
        print("[RayBan] Battery: \(d.batteryLevel.map { "\($0)%" } ?? "unknown")\(isCharging ? " (charging)" : "")")
        let name = d.nameOrId()
        let type = d.deviceType()
        snapshot = describe(name: name, type: type, link: d.linkState, compat: d.compatibility(), battery: d.batteryLevel,
                            charging: d.chargingState, don: d.donState, hinge: d.hingeState, thermal: d.thermalLevel)
        stateKey = "\(d.linkState)-\(d.donState)-\(d.hingeState)"
        deviceSummary = snapshot
        print("[RayBan] Snapshot: \(snapshot)")
        batteryToken = d.addDeviceStateListener { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.batteryLevel = state.batteryLevel
                self.isCharging = state.chargingState == .charging
                let line = self.describe(name: name, type: type, link: state.linkState, compat: state.compatibility,
                                         battery: state.batteryLevel, charging: state.chargingState, don: state.donState,
                                         hinge: state.hingeState, thermal: state.thermalLevel)
                guard line != self.snapshot else { return }
                print("[RayBan] Glasses changed: \(line)")
                self.snapshot = line
                self.deviceSummary = line
                let key = "\(state.linkState)-\(state.donState)-\(state.hingeState)"
                if key != self.stateKey {
                    self.stateKey = key
                    // Worn, hinge or link changed: a fresh chance to start the session.
                    self.nudgeSession(reason: "glasses state changed (\(key))")
                }
            }
        }
    }

    /// Something changed on the glasses: reset the retry counter and try to start the session now.
    private func nudgeSession(reason: String) {
        guard let sel = deviceSelector, deviceSession == nil, hasActiveDevice else { return }
        print("[RayBan] Retrying the session now: \(reason)")
        retryTask?.cancel()
        retryTask = nil
        sessionAttempts = 0
        startSession(with: sel)
    }

    /// Hints taken from the latest glasses snapshot, to explain a failed session start.
    private func stateHint() -> String {
        var hints: [String] = []
        if snapshot.contains("worn=doffed") { hints.append("The glasses report they are not being worn.") }
        if snapshot.contains("hinge=closed") { hints.append("The glasses report the arms are folded.") }
        if snapshot.contains("charging=charging") { hints.append("The glasses report they are charging.") }
        if snapshot.contains("link=disconnected") { hints.append("The glasses report no Bluetooth link.") }
        if snapshot.contains("compat=deviceUpdateRequired") { hints.append("The glasses need a firmware update in Meta AI.") }
        if snapshot.contains("compat=sdkUpdateRequired") { hints.append("This app's Meta SDK is too old for these glasses.") }
        if hints.isEmpty { hints.append(snapshot.isEmpty ? "No glasses snapshot yet." : "The glasses state looks normal; see the log.") }
        return hints.joined(separator: " ")
    }

    private func plainMessage(for error: DeviceSessionError) -> String {
        switch error {
        case .noEligibleDevice:
            return "No eligible glasses. Switch them on, wear them with the arms open, and check Meta AI shows them connected."
        case .thermalCritical, .thermalEmergency:
            return "The glasses are too hot. Let them cool down."
        case .batteryCritical, .peakPowerShutdown:
            return "The glasses battery is too low."
        case .insufficientSDKVersion:
            return "This app's Meta SDK is too old for the glasses. Update the app."
        case .notRegistered:
            return "Not registered with Meta AI. Tap Connect Glasses via Meta AI."
        case .dwaUnavailable, .dwaOutOfStuRange:
            return "Meta's glasses service is unavailable (\(error)). Check Meta AI and the glasses firmware."
        case .unexpectedError(let detail):
            return "The glasses session failed to start (\(detail)). \(stateHint())"
        default:
            return "Glasses session problem: \(error). \(stateHint())"
        }
    }

    /// Settings button: drop everything and start the glasses connection again from scratch.
    func restart() {
        print("[RayBan] Manual restart requested")
        stop()
        lastIssue = nil
        do { try start() } catch {
            print("[RayBan] Restart failed: \(error)")
            connectionStatus = .error(error.localizedDescription)
        }
    }

    private func logDevice(_ id: DeviceIdentifier) {
        guard let d = Wearables.shared.deviceForIdentifier(id) else {
            print("[RayBan] Device \(id): no metadata"); return
        }
        let compat = d.compatibility()
        glassesName = "\(d.nameOrId()) (\(d.deviceType().rawValue))"
        print("[RayBan] Device '\(d.nameOrId())' type=\(d.deviceType()) link=\(d.linkState) compatibility=\(compat) supportsDisplay=\(d.supportsDisplay()) deviceUUID=\(d.deviceUUID)")
        switch compat {
        case .deviceUpdateRequired:
            connectionStatus = .error("Glasses firmware update required — update them in the Meta AI app.")
        case .sdkUpdateRequired:
            connectionStatus = .error("Meta SDK update required for these glasses.")
        default: break
        }
    }

    private func startSession(with selector: AutoDeviceSelector) {
        sessionAttempts += 1
        let wearables = Wearables.shared
        do {
            print("[RayBan] Creating session (attempt \(sessionAttempts)): \(snapshot.isEmpty ? "no snapshot" : snapshot)")
            let session = try wearables.createSession(deviceSelector: selector)
            deviceSession = session
            session.statePublisher.listen { [weak self] (state: DeviceSessionState) in
                Task { @MainActor [weak self] in self?.handleSessionState(state) }
            }.store(in: sessionTokens)
            session.errorPublisher.listen { [weak self] (error: DeviceSessionError) in
                Task { @MainActor [weak self] in
                    print("[RayBan] Session error: \(error) | \(self?.snapshot ?? "")")
                    if error == .datAppOnTheGlassesUpdateRequired {
                        self?.lastIssue = "Your glasses need a Meta software update. Opening Meta AI…"
                        self?.connectionStatus = .error("Your glasses need a Meta software update. Opening Meta AI…")
                        try? await Wearables.shared.openDATGlassesAppUpdate()
                    } else if let self {
                        let msg = self.plainMessage(for: error)
                        self.lastIssue = msg
                        self.connectionStatus = .error(msg)
                    }
                }
            }.store(in: sessionTokens)
            print("[RayBan] Starting device session...")
            try session.start()
        } catch {
            print("[RayBan] Could not start session: \(error) | \(snapshot)")
            lastIssue = "Could not start the glasses session: \(error.localizedDescription). \(stateHint())"
            connectionStatus = .error(lastIssue ?? error.localizedDescription)
            deviceSession = nil
            sessionTokens.clear()
        }
    }

    private func handleSessionState(_ state: DeviceSessionState) {
        print("[RayBan] Session state: \(state)")
        switch state {
        case .started:
            // Glasses are ready: buttons and mic on, camera off until it's needed.
            sessionAttempts = 0
            connectionStatus = .connected
            if let session = deviceSession { startInputs(session) }
            if cameraAfterRestart || keepCameraOn {
                cameraAfterRestart = false
                Task { await self.startCamera() }
            }
        case .stopped:
            streamTokens.clear()
            camera = nil
            cameraOn = false
            cameraIdleTimer?.invalidate()
            inputsTask?.cancel()
            inputsTask = nil
            inputs = nil
            deviceSession = nil
            sessionTokens.clear()
            isRunning = false
            if let sel = deviceSelector {
                // Back off 3, 6, 12, 24, 48 s, then every 60 s for as long as the glasses are wanted.
                let delays: [Double] = [3, 6, 12, 24, 48]
                let delay = sessionAttempts < delays.count ? delays[sessionAttempts] : 60
                if sessionAttempts < 4 {
                    connectionStatus = .connecting
                } else {
                    connectionStatus = .error(lastIssue ?? "The glasses session keeps stopping. See Settings → Glasses for details.")
                }
                print("[RayBan] Session stopped; retry \(sessionAttempts + 1) in \(Int(delay))s | \(snapshot)")
                retryTask?.cancel()
                retryTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(delay))
                    if Task.isCancelled { return }
                    await self.waitForAudioToSettle()
                    if Task.isCancelled { return }
                    if self.deviceSession == nil, self.deviceSelector === sel { self.startSession(with: sel) }
                }
            }
        default:
            break
        }
    }

    /// Turn the camera on (if needed) and return a fresh frame, or nil if none arrives in time.
    /// `allowStale: false` returns nil when no new picture arrives, instead of the last one the camera saw (for requests that promise a fresh photo).
    func captureFrame(timeout: TimeInterval = 6, allowStale: Bool = true) async -> Data? {
        // Never await the start itself: its permission check can hang while the phone is locked.
        if camera == nil && cameraStarting && Date().timeIntervalSince(cameraStartBegan) > 10 {
            print("[RayBan] Last camera start hung for over 10 s; trying again")
            cameraStarting = false
        }
        if camera == nil && !cameraStarting { Task { await self.startCamera() } }
        let deadline = Date().addingTimeInterval(timeout)
        // Skip the first few frames while exposure settles.
        let settle = Self.usesWiFiStreaming ? 12 : 8
        while Date() < deadline {
            if camera != nil, framesSinceStart >= settle, let image = latestImage,
               let jpeg = image.jpegData(compressionQuality: jpegQuality) {
                print("[RayBan] Captured frame after \(framesSinceStart) frames, \(Int(image.size.width * image.scale))x\(Int(image.size.height * image.scale)) (\(jpeg.count) bytes)")
                keepCameraAlive()
                return jpeg
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        print("[RayBan] No frame within \(timeout)s (camera \(camera == nil ? "never started" : "started, \(framesSinceStart) frames"), starting: \(cameraStarting), app \(UIApplication.shared.applicationState == .background ? "in background" : "in foreground"))")
        keepCameraAlive()
        return allowStale ? latestFrame : nil
    }

    /// Restart the idle countdown; the camera turns off after a quiet stretch to save battery.
    /// Filming mode: the camera stays on, so "turn this on" doesn't wait for it to start.
    var keepCameraOn = false {
        didSet {
            guard keepCameraOn != oldValue else { return }
            print("[RayBan] Filming mode \(keepCameraOn ? "on: camera stays on" : "off")")
            if keepCameraOn { cameraIdleTimer?.invalidate(); Task { await self.startCamera() } }
            else if camera != nil { keepCameraAlive() }
        }
    }

    func keepCameraAlive() {
        cameraIdleTimer?.invalidate()
        if keepCameraOn { return }
        cameraIdleTimer = Timer.scheduledTimer(withTimeInterval: Self.cameraIdleSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.stopCamera() }
        }
    }

    func stopCamera() {
        cameraIdleTimer?.invalidate()
        cameraIdleTimer = nil
        guard camera != nil else { return }
        print("[RayBan] Camera off (idle)")
        streamTokens.clear()
        camera?.stop()
        camera = nil
        cameraOn = false
        isRunning = false
        latestFrame = nil
        latestImage = nil
    }

    func startCamera() async {
        guard let session = deviceSession, session.state == .started, camera == nil, !cameraStarting else { return }
        cameraStarting = true
        cameraStartBegan = Date()
        defer { cameraStarting = false }
        framesSinceStart = 0
        let wearables = Wearables.shared
        print("[RayBan] Starting camera (app \(UIApplication.shared.applicationState == .background ? "in background" : "in foreground"))")
        do {
            let status = try await wearables.checkPermissionStatus(.camera)
            print("[RayBan] Camera permission: \(status)")
            if status != .granted {
                print("[RayBan] Requesting camera permission (opens Meta AI)...")
                guard try await wearables.requestPermission(.camera) == .granted else {
                    connectionStatus = .error("Camera permission denied. Grant it in the Meta AI app.")
                    return
                }
            }
        } catch {
            print("[RayBan] Permission error: \(error)")
            connectionStatus = .error(error.localizedDescription)
            return
        }

        // Wi-Fi build (paid Apple team, VC_WIFI_STREAMING = YES): full 720x1280 @ 30fps, so Claude can
        // read small text. Bluetooth Classic (free Apple ID): 504x896 @ 15fps to fit the bandwidth.
        // Either way the SDK lowers quality on its own if the link can't keep up.
        let config = Self.usesWiFiStreaming
            ? StreamConfiguration(videoCodec: .raw, resolution: .high, frameRate: 30)
            : StreamConfiguration(videoCodec: .raw, resolution: .medium, frameRate: 15)
        print("[RayBan] Requesting \(Self.usesWiFiStreaming ? "720x1280 @ 30fps (Wi-Fi build)" : "504x896 @ 15fps (Bluetooth build)")")
        do {
            guard let newCamera = try session.addCamera(config: config) else {
                connectionStatus = .error("Couldn't create the glasses camera. Try again.")
                return
            }
            camera = newCamera
            cameraOn = true
            keepCameraAlive()
            let stream = newCamera.stream

            stream.statePublisher.listen { [weak self] (state: StreamState) in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    print("[RayBan] Stream state: \(state)")
                    switch state {
                    case .streaming:
                        self.isRunning = true
                    case .stopped:
                        self.isRunning = false
                        self.streamTokens.clear()
                        self.camera?.stop()
                        self.camera = nil
                        self.cameraOn = false
                    default:
                        break
                    }
                }
            }.store(in: streamTokens)

            stream.videoFramePublisher.listen { [weak self] (frame: VideoFrame) in
                guard let image = frame.makeUIImage() else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.latestImage = image
                    self.frameCount += 1
                    self.framesSinceStart += 1
                    self.cameraRetries = 0
                    let now = Date()
                    if now.timeIntervalSince(self.lastCaptureTime) >= self.frameInterval {
                        self.lastCaptureTime = now
                        if let jpeg = image.jpegData(compressionQuality: self.jpegQuality) {
                            self.latestFrame = jpeg
                            if self.frameCount < 5 || self.frameCount % 300 == 0 {
                                print("[RayBan] Frame \(self.frameCount) (\(jpeg.count) bytes)")
                            }
                        }
                    }
                }
            }.store(in: streamTokens)

            stream.errorPublisher.listen { [weak self] (error: StreamError) in
                Task { @MainActor [weak self] in
                    print("[RayBan] Stream error: \(error)")
                    guard let self else { return }
                    let neverStreamed = self.framesSinceStart == 0
                    self.stopCamera()
                    // First failure on a fresh stream: just try the stream again shortly (cheap),
                    // before restarting the whole glasses session (slow, drops buttons and mic).
                    if neverStreamed, self.cameraRetries < 1 {
                        self.cameraRetries += 1
                        print("[RayBan] Camera stream failed (\(error)); retrying the stream once in 1.5 s | \(self.snapshot)")
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(1500))
                            await self.startCamera()
                        }
                        return
                    }
                    // The stream sometimes can't start again on the same session (seen on iPad):
                    // restart the glasses session once, then start the camera when it's back.
                    if neverStreamed, Date().timeIntervalSince(self.lastCameraSessionRestart) > 60 {
                        self.lastCameraSessionRestart = Date()
                        self.cameraAfterRestart = true
                        print("[RayBan] Camera wouldn't start; restarting the glasses session")
                        self.deviceSession?.stop()
                    }
                }
            }.store(in: streamTokens)

            print("[RayBan] Starting camera stream...")
            stream.start()
        } catch {
            print("[RayBan] addCamera failed: \(error)")
            connectionStatus = .error(error.localizedDescription)
        }
    }

    /// Experimental in DAT 1.1: button and touchpad events from the glasses.
    private func startInputs(_ session: DeviceSession) {
        guard inputs == nil else { return }
        do {
            let config = InputsConfiguration(sources: [.captouch, .captureButton, .actionButton], consumeBack: false)
            guard let newInputs = try session.addInputs(configuration: config) else {
                print("[RayBan] Inputs: not available on these glasses")
                return
            }
            inputs = newInputs
            newInputs.statePublisher.listen { state in
                print("[RayBan] Inputs state: \(state)")
            }.store(in: sessionTokens)
            newInputs.errorPublisher.listen { error in
                print("[RayBan] Inputs error: \(error)")
            }.store(in: sessionTokens)
            inputsTask = Task { @MainActor [weak self] in
                for await event in newInputs.events {
                    print("[RayBan] Input: \(event)")
                    if case .capture(.doublePress, _, _) = event {
                        self?.onLookPressed?("capture button double press")
                        continue
                    }
                    let label: String?
                    switch event {
                    case .capture(let press, _, _): label = press == .shortPress ? "capture button" : nil
                    case .select(let source, _): label = "\(source) tap"
                    case .button(let type, _, _): label = "\(type) button"
                    default: label = nil
                    }
                    if let label { self?.onTalkPressed?(label) }
                }
            }
        } catch {
            print("[RayBan] Inputs failed: \(error)")
        }
    }

    func stop() {
        inputsTask?.cancel()
        inputsTask = nil
        inputs = nil
        sessionAttempts = 0
        retryTask?.cancel()
        retryTask = nil
        devicesTask?.cancel()
        devicesTask = nil
        startAfterRegistration = false
        cameraIdleTimer?.invalidate()
        cameraIdleTimer = nil
        streamTokens.clear()
        camera?.stop()
        camera = nil
        cameraOn = false
        let session = deviceSession
        deviceSession = nil
        sessionTokens.clear()
        session?.stop()
        deviceMonitorTask?.cancel()
        deviceMonitorTask = nil
        deviceSelector = nil
        isRunning = false
        connectionStatus = .disconnected
        latestFrame = nil
        latestImage = nil
        glassesName = "Not Connected"
        hasActiveDevice = false
    }

    func consumeFrame() -> Data? {
        return latestFrame
    }

    func cleanup() {
        stop()
        registrationTask?.cancel()
        registrationTask = nil
    }
}
