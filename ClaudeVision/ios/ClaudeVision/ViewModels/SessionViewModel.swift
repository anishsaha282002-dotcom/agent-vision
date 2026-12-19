import Foundation
import Combine
import AVFoundation
import UIKit

enum SessionState: String {
    case disconnected = "Disconnected"
    case idle = "Ready"
    case standby = "Waiting for wake word"
    case listening = "Listening"
    case thinking = "Thinking"
    case speaking = "Speaking"
}

@MainActor
class SessionViewModel: ObservableObject {
    @Published var state: SessionState = .disconnected { didSet { if oldValue != state { updateNowPlaying(); updateLiveActivity() } } }
    @Published var transcript: [TranscriptMessage] = []
    @Published var currentTranscription: String = ""
    @Published var isConnected: Bool = false
    @Published var errorMessage: String?
    @Published var isProcessing: Bool = false
    /// Providers the Mac offers; empty until it answers (or when it runs an older server).
    @Published var brains: [BrainInfo] = []
    @Published var connectionMode: ClaudeBridge.ConnectionMode = .channel

    @Published var config: ClaudeConfig {
        didSet {
            bridge.updateConfig(config)
            speechManager.configureElevenLabs(
                apiKey: config.activeElevenLabsKey,
                voiceId: config.elevenLabsVoiceId
            )
            speechManager.setVoice(config.elevenLabsVoiceId)
            speechManager.configureHomeAssistantVoice(baseURL: config.homeAssistantBaseURL, engineId: config.activeHomeAssistantVoice)
            speechManager.configureAppleVoices(primary: config.appleVoiceId, backup: config.appleBackupVoiceId)
            applyBetaFeatures()
            applyFilmingMode()
            AmbientEngine.shared.apply(config.ambient)
            AmbientListener.shared.setActive(AmbientEngine.shared.isListening, everyMinutes: config.ambient.listenEveryMinutes)
            scheduleAmbientReview()
            config.save()
        }
    }

    // Frame sources
    // Remembered between launches so you don't have to reselect Meta Ray-Ban.
    // Glasses only: the iPhone-camera source was removed from the UI.
    @Published var activeFrameSource: FrameSourceType = .rayBan {
        didSet {
            UserDefaults.standard.set(activeFrameSource.rawValue, forKey: "activeFrameSource")
            switchFrameSource()
        }
    }
    @Published var frameSourceStatus: FrameSourceStatus = .disconnected
    @Published var glassesCameraOn = false
    /// The next request was started with a double press, so it should include what the glasses see.
    private var lookRequested = false
    @Published var rayBanFrame: UIImage?
    @Published var glassesBattery: Int?
    /// Scroll-back through earlier conversations (text only, from the Mac's journal).
    @Published var hasMoreHistory = true
    /// What the assistant is doing right now (its latest step), shown in the thread's status line.
    @Published var currentStepTitle: String?
    /// A message chosen with Reply: the next thing you send quotes it.
    @Published var replyTarget: TranscriptMessage?
    private var pendingSteps: [ActivityStep] = []
    private var stepsStartedAt: Date?
    @Published var isLoadingHistory = false
    @Published var glassesCharging = false

    // Mode system
    @Published var modeManager = ModeManager()

    // QR/Barcode toast
    @Published var codeToastMessage: String?
    @Published var codeToastDetectedCode: DetectedCode?

    let bridge: ClaudeBridge
    let speechManager = SpeechManager()
    let cameraManager = CameraManager()
    let rayBanManager = RayBanManager()
    private var cancellables = Set<AnyCancellable>()

    init(config: ClaudeConfig = ClaudeConfig.load()) {
        var config = config
        #if DEBUG && targetEnvironment(simulator)
        TestHooks.apply(to: &config)
        #endif
        self.config = config
        self.bridge = ClaudeBridge(config: config)
        setupBindings()
        setupNotes()
        setupAmbient()
        setupBridgeCallbacks()
        setupCodeDetection()
        rayBanManager.startMonitoringRegistration()
        speechManager.configureElevenLabs(
            apiKey: config.activeElevenLabsKey,
            voiceId: config.elevenLabsVoiceId
        )
        speechManager.configureHomeAssistantVoice(baseURL: config.homeAssistantBaseURL, engineId: config.activeHomeAssistantVoice)
        speechManager.configureAppleVoices(primary: config.appleVoiceId, backup: config.appleBackupVoiceId)
        applyBetaFeatures()
        #if DEBUG
        if CommandLine.arguments.contains("-demoTranscript") {
            transcript = [
                TranscriptMessage(role: .user, text: "What's on my calendar this afternoon?"),
                TranscriptMessage(role: .assistant, text: "You've got the design review at 2, then a free block until your 4:30 call."),
                TranscriptMessage(role: .user, text: "Remind me to send the invoice before that."),
                TranscriptMessage(role: .assistant, text: "Done. I'll remind you at 4 so it goes out before the call."),
            ]
        }
        #endif

        // Forward Ray-Ban frames for SwiftUI reactivity
        rayBanManager.$latestImage
            .receive(on: RunLoop.main)
            .assign(to: &$rayBanFrame)

        rayBanManager.$batteryLevel.receive(on: RunLoop.main).assign(to: &$glassesBattery)
        rayBanManager.$isCharging.receive(on: RunLoop.main).assign(to: &$glassesCharging)
        rayBanManager.$cameraOn.receive(on: RunLoop.main).assign(to: &$glassesCameraOn)

        // Forward Ray-Ban connection status
        rayBanManager.$connectionStatus
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                guard let self, self.activeFrameSource == .rayBan else { return }
                self.frameSourceStatus = status
                if status.isConnected { self.autoStartListening() }
            }
            .store(in: &cancellables)

        // Forward bridge connection state
        bridge.$isConnected
            .receive(on: RunLoop.main)
            .sink { [weak self] connected in
                self?.isConnected = connected
                if connected {
                    self?.syncBrain(); BackgroundKeeper.shared.clearDisconnectedNotice()
                    AmbientEngine.shared.pushStateNow()
                    Task { @MainActor in
                        guard let self else { return }
                        await NotesSync.shared.flush(bridge: self.bridge)
                        await self.recoverLeftoverMeeting()
                        await self.postDailyDigest()
                        self.runPendingIntentAction()
                    }
                }
                self?.applyStayAlive()
            }
            .store(in: &cancellables)

        bridge.$mode
            .receive(on: RunLoop.main)
            .assign(to: &$connectionMode)

        #if DEBUG && targetEnvironment(simulator)
        TestHooks.autoSend(self)
        TestHooks.autoNotes(self)
        #endif

        // activeFrameSource's didSet does not run for its initial value, so nothing
        // started the glasses at launch. Start the chosen source explicitly.
        Task { @MainActor [weak self] in
            print("[App] Starting frame source at launch: \(self?.activeFrameSource.rawValue ?? "?")")
            self?.startActiveFrameSource()
        }
    }

    // MARK: - Beta features


    /// Push the Beta switches to the parts that use them. Everything off = original behaviour.
    func applyBetaFeatures() {
        let b = config.beta
        if b.anyOn { print("[Beta] active: speech=\(b.useOnDeviceSTT) quickSend=\(b.useQuickSend) quickAnswers=\(b.useQuickAnswers) smartPause=\(b.useSmartPause) ack=\(b.useAcknowledge) firstReply=\(b.useFastFirstReply) bargeIn=\(b.useBargeIn) stayAlive=\(b.useStayAlive) alerts=\(b.useDisconnectAlerts) brief=\(b.useBriefAnswers)") }
        speechManager.betaOnDeviceSTT = config.beta.useOnDeviceSTT
        speechManager.betaQuickSend = config.beta.useQuickSend
        speechManager.betaSmartPause = config.beta.useSmartPause
        speechManager.betaBargeIn = config.beta.useBargeIn
        applyStayAlive()
        if config.beta.useDisconnectAlerts { BackgroundKeeper.shared.requestNotificationPermission() }
        if config.beta.useQuickAnswers, #available(iOS 26.0, *) {
            LocalAnswerer.assistantName = config.assistantName
            LocalAnswerer.prewarm()
        }
    }

    // MARK: - Provider and depth

    /// Your own assistant name (the wake word) if you chose one; else whoever is answering.
    var speakerName: String {
        if !config.agentName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return config.assistantName }
        return config.wakeWord.lowercased() == "claude" ? currentBrainName : config.assistantName
    }

    var currentBrainName: String {
        brains.first { $0.id == config.brainProvider }?.name ?? "Claude"
    }

    /// Tell the Mac who should answer. Sent on every connect too, since the phone's choice wins.
    func syncBrain() {
        let provider = config.brainProvider, tier = config.brainTier
        Task { [weak self, bridge] in
            guard let state = await bridge.brain(provider: provider, tier: tier) else {
                // Refused (e.g. the provider is no longer set up): show what the Mac is using.
                if let current = await bridge.brain() {
                    await MainActor.run { self?.adopt(current) }
                }
                return
            }
            await MainActor.run {
                guard let self else { return }
                self.brains = state.providers
                print("[Brain] \(state.provider) · \(state.tier)\(state.restarting == true ? " (restarting the Claude session)" : "")")
            }
        }
    }

    private func adopt(_ state: BrainState) {
        brains = state.providers
        if config.brainProvider != state.provider { config.brainProvider = state.provider }
    }

    func selectBrain(provider: String? = nil, tier: String? = nil) {
        var next = config
        if let provider { next.brainProvider = provider }
        if let tier { next.brainTier = tier }
        guard next.brainProvider != config.brainProvider || next.brainTier != config.brainTier else { return }
        config = next
        syncBrain()
    }

    /// BETA quick answers: reply on the phone when the request is simple. nil = send to Claude.
    private func betaQuickAnswer(_ text: String) async -> String? {
        guard config.beta.useQuickAnswers else { return nil }
        let started = Date()
        if #available(iOS 26.0, *) {
            guard let reply = await LocalAnswerer.answer(text) else {
                print("[Beta] Quick answers: passing to Claude (\(Int(Date().timeIntervalSince(started) * 1000)) ms)")
                return nil
            }
            print("[Beta] Quick answer on-device in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            return reply
        }
        return ClockAnswer.answer(text)
    }

    /// BETA stay-alive: silent keep-alive audio + lock-screen / AirPods controls.
    private func applyStayAlive() {
        let keeper = BackgroundKeeper.shared
        if config.beta.useStayAlive && isConnected {
            keeper.startKeepAlive()
            keeper.onRemoteToggle = { [weak self] in self?.talkPressed("remote") }
            keeper.installRemoteControls()
            updateNowPlaying()
        } else {
            keeper.stopKeepAlive()
            keeper.removeRemoteControls()
        }
    }

    /// Lock Screen and Dynamic Island: shown while notes are running, a permission request waits, or the assistant works.
    func updateLiveActivity() {
        let agent = config.assistantName
        let notes = MeetingNotes.shared
        let approvals = ApprovalCenter.shared.pending
        if let a = approvals.first {
            LiveActivityManager.shared.update(phase: "approval", title: a.title, agent: agent)
        } else if notes.isActive {
            LiveActivityManager.shared.update(phase: "meeting", title: notes.title.isEmpty ? "Meeting notes" : notes.title, agent: agent, since: notes.startedAt ?? Date())
        } else if state == .thinking {
            LiveActivityManager.shared.update(phase: "thinking", title: "Thinking…", agent: agent)
        } else if state == .speaking {
            LiveActivityManager.shared.update(phase: "speaking", title: "Speaking", agent: agent)
        } else {
            LiveActivityManager.shared.update(phase: nil, title: "", agent: agent)
        }
        LiveActivityManager.shared.saveSnapshot(agent: agent, lastReply: lastAssistantText, pending: approvals.count)
    }

    private var lastAssistantText: String { transcript.last(where: { $0.role == .assistant })?.text ?? "" }

    private func updateNowPlaying() {
        guard config.beta.useStayAlive, isConnected else { return }
        BackgroundKeeper.shared.setNowPlaying(title: config.assistantName, status: state.rawValue)
    }

    // MARK: BETA acknowledgement

    private var ackGeneration = 0
    private static let ackPhrases = ["One sec.", "Let me check.", "Working on it.", "Hang on."]

    /// If Claude hasn't answered after a few seconds, say a short filler so it never feels dead.
    private func scheduleAcknowledge() {
        guard config.beta.useAcknowledge else { return }
        ackGeneration += 1
        let generation = ackGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.ackGeneration == generation, self.isProcessing,
                  !self.speechManager.isSpeaking, !self.speechManager.isListening else { return }
            let phrase = Self.ackPhrases.randomElement() ?? "One sec."
            print("[Beta] Still waiting after 5 s; saying \"\(phrase)\"")
            self.speechManager.speak(phrase)
        }
    }

    // MARK: Background recovery (always on)

    private var userPausedListening = false
    private var watchdog: Timer?

    /// Take the audio back after an interruption / reset and get listening again, even in the background.
    private func recoverAudio(_ why: String) {
        guard isConnected, !userPausedListening else { return }
        print("[Background] Recovering audio: \(why)")
        BackgroundKeeper.shared.beginTask("recover")
        try? AudioSessionManager.shared.configureForVoiceChat()
        BackgroundKeeper.shared.ensureKeepAlive()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            if self.isConnected, !self.speechManager.isListening, !self.speechManager.isSpeaking, !self.isProcessing {
                self.startListening()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { BackgroundKeeper.shared.endTask("recover") }
        }
    }

    /// Every 20 s: if everything says we should be listening but the mic is idle, bring it back.
    private func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isConnected, !self.userPausedListening, !self.isProcessing,
                      !self.speechManager.isSpeaking, !self.speechManager.isListening,
                      self.frameSourceStatus.isConnected || self.activeFrameSource == .iPhone else { return }
                print("[Background] Watchdog: mic was idle; restarting listening")
                self.recoverAudio("watchdog")
            }
        }
    }

    // MARK: - Bridge Callbacks

    private func setupBridgeCallbacks() {
        // Permission prompts from the Claude session: card, notification, watch and (on the glasses) spoken.
        let approvals = ApprovalCenter.shared
        approvals.sendOverSocket = { [weak self] id, decision, by in self?.bridge.sendApproval(id: id, behavior: decision.rawValue, by: by) ?? false }
        approvals.onNew = { [weak self] a in
            Task { @MainActor [weak self] in
                guard let self, self.isConnected, !self.isProcessing, !self.speechManager.isSpeaking, !FocusQuiet.isOn,
                      self.state == .standby || self.state == .listening else { return }
                self.speechManager.stopListening()
                self.state = .speaking
                self.speechManager.speak(a.spokenPrompt)
                self.observeSpeechCompletion()
            }
        }
        approvals.onChange = { [weak self] in self?.updateLiveActivity() }
        bridge.onAction = { [weak self] id, action in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let r = await PhoneActions.perform(action, config: self.config)
                self.bridge.sendJSON(["type": "action_result", "id": id, "ok": r.ok, "message": r.message])
            }
        }
        bridge.onAmbient = { [weak self] id, request in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let r = await self.performAmbient(request)
                self.bridge.sendJSON(["type": "action_result", "id": id, "ok": r.ok, "message": r.message])
            }
        }
        bridge.onCamera = { [weak self] id, request in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let r = await CameraRequests.perform(request, config: self.config, glasses: self.rayBanManager, phoneCamera: self.cameraManager)
                guard r.ok, let file = r.file else {
                    self.bridge.sendJSON(["type": "action_result", "id": id, "ok": false, "message": r.message])
                    return
                }
                do { try await self.bridge.uploadCapture(id: id, file: file, ext: r.ext) }
                catch { self.bridge.sendJSON(["type": "action_result", "id": id, "ok": false, "message": "The capture could not be sent to the Mac."]) }
            }
        }
        bridge.onApproval = { a in Task { @MainActor in ApprovalCenter.shared.received(a) } }
        bridge.onApprovalDone = { id, behavior, by in Task { @MainActor in ApprovalCenter.shared.done(id: id, behavior: behavior, by: by) } }
        WatchLink.shared.onCommand = { [weak self] command in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if command == "meeting" { self.startMeetingNotes(title: nil, source: "watch") } else { self.talkPressed("watch") }
            }
        }

        // When Claude replies via the channel
        bridge.onStep = { [weak self] kind, title, detail in
            Task { @MainActor [weak self] in
                guard let self, self.isProcessing else { return }
                if self.stepsStartedAt == nil { self.stepsStartedAt = Date() }
                self.pendingSteps.append(ActivityStep(kind: ActivityStep.Kind(rawValue: kind) ?? .tool, title: title, detail: detail))
                self.currentStepTitle = title
            }
        }

        // A short status from the Mac ("Ava wants to take a photo. Say approve..."): spoken or shown, but it is not the answer,
        // so it must not end the request, the background task or the listening state.
        bridge.onNotice = { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self, !text.isEmpty else { return }
                if UIApplication.shared.applicationState != .active { BackgroundKeeper.shared.notifyReply(text) }
                if !self.speechManager.isSpeaking { self.speechManager.speak(text) }
            }
        }

        bridge.onReply = { [weak self] rawText, audioUrl in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let (text, thoughts) = { () -> (String, [ActivityStep]) in let r = ThoughtSplitter.split(rawText); return (r.spoken, r.steps) }()

                if let t = self.sentAt {
                    print("[Latency] reply received \(String(format: "%.1f", Date().timeIntervalSince(t))) s after the request was sent (Claude + network)")
                    self.sentAt = nil
                }
                BackgroundKeeper.shared.endTask("request")
                self.ackGeneration += 1
                if Self.isIgnoreReply(text) {
                    self.pendingSteps = []; self.currentStepTitle = nil; self.stepsStartedAt = nil
                    // She judged it wasn't for her: forget it, say nothing, go back to listening.
                    if let id = self.openMicMessageID, let i = self.transcript.lastIndex(where: { $0.id == id }) { self.transcript.remove(at: i) }
                    self.openMicMessageID = nil
                    ListeningStore.shared.falseTrigger()
                    print("[Listening] Not meant for the assistant; staying quiet")
                    self.isProcessing = false
                    self.state = .idle
                    self.disarm(tone: false)
                    if self.isConnected { self.startListening() }
                    return
                }
                if self.openMicMessageID != nil { ListeningStore.shared.answered(); self.openMicMessageID = nil }
                if UIApplication.shared.applicationState != .active, !text.isEmpty { BackgroundKeeper.shared.notifyReply(text) }
                // What it did on the way is folded into a row between the bubbles; only the spoken text is a bubble.
                let steps = self.pendingSteps + thoughts
                if !steps.isEmpty {
                    let took = self.stepsStartedAt.map { Date().timeIntervalSince($0) }
                    self.transcript.append(TranscriptMessage(role: .activity, text: "", steps: steps, duration: took))
                }
                self.pendingSteps = []; self.currentStepTitle = nil; self.stepsStartedAt = nil
                guard !text.isEmpty else { self.isProcessing = false; self.state = .idle; return }
                var message = TranscriptMessage(role: .assistant, text: text)
                message.speaker = self.speakerName
                self.transcript.append(message)
                self.lastReplyAsked = text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
                self.updateLiveActivity()
                self.isProcessing = false

                if let audioUrl, let url = URL(string: audioUrl) {
                    // Play TTS audio from channel server
                    self.state = .speaking
                    self.speechManager.playRemoteAudio(url: url) { [weak self] in
                        Task { @MainActor in
                            guard let self, self.isConnected, self.state == .speaking else { return }
                            self.startListening(followUp: true)
                        }
                    }
                } else {
                    // Fallback to local TTS
                    self.state = .speaking
                    self.speechManager.speak(text)
                    self.observeSpeechCompletion()
                }
            }
        }

        bridge.onStatus = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if status == "connected" {
                    Task { @MainActor in await self.syncApprovals() }
                    self.state = .idle
                    self.errorMessage = nil
                    try? AudioSessionManager.shared.configureForVoiceChat()
                    self.startActiveFrameSource()
                    self.autoStartListening()
                }
            }
        }

        bridge.onDisconnect = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.state = .disconnected
                if self.config.beta.useDisconnectAlerts, UIApplication.shared.applicationState != .active {
                    BackgroundKeeper.shared.notifyDisconnected("The connection to your Mac dropped. Open the app to reconnect.")
                }
            }
        }
    }

    // MARK: - QR/Barcode Detection

    private func setupCodeDetection() {
        cameraManager.$lastDetectedCode
            .compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] code in
                guard let self else { return }
                self.handleDetectedCode(code)
            }
            .store(in: &cancellables)
    }

    private func handleDetectedCode(_ code: DetectedCode) {
        if modeManager.activeMode.id == "qr_scanner" {
            // In QR Scanner mode: automatically send to Claude
            let message = "I scanned a \(code.type) code: \(code.value). What is this?"
            Task { await self.sendText(message) }
        } else {
            // In other modes: show a toast notification
            codeToastDetectedCode = code
            codeToastMessage = "\(code.type): \(code.value)"
            // Auto-dismiss toast after 5 seconds
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                if self?.codeToastDetectedCode?.timestamp == code.timestamp {
                    self?.codeToastMessage = nil
                    self?.codeToastDetectedCode = nil
                }
            }
        }
    }

    func sendCodeToChat(_ code: DetectedCode) {
        codeToastMessage = nil
        codeToastDetectedCode = nil
        let message = "I scanned a \(code.type) code: \(code.value). What is this?"
        Task { await self.sendText(message) }
    }

    func copyCodeToClipboard(_ code: DetectedCode) {
        UIPasteboard.general.string = code.value
        codeToastMessage = "Copied!"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.codeToastMessage = nil
            self?.codeToastDetectedCode = nil
        }
    }

    // MARK: - Connection

    func connect() async {
        errorMessage = nil
        guard config.anyHostIsUsable else {
            errorMessage = config.hostProblem
            return
        }

        // Try channel mode first (WebSocket -> Claude Code session)
        bridge.mode = .channel
        bridge.connectWebSocket()

        // Also check health endpoint for status
        do {
            let health = try await bridge.checkHealth()
            if health.status == "ok" {
                print("[Session] Channel server health OK")
            }
        } catch {
            print("[Session] Health check failed (channel may still connect via WS): \(error.localizedDescription)")
        }
    }

    func disconnect() {
        speechManager.shutdownMic()
        speechManager.stopSpeaking()
        cameraManager.stop()
        rayBanManager.stop()
        bridge.disconnect()
        frameSourceStatus = .disconnected
        state = .disconnected
    }

    func connectGlasses() async {
        await rayBanManager.register(force: true)
    }

    /// Settings button and app-foreground hook: start the glasses connection again from scratch.
    func restartGlasses() {
        rayBanManager.restart()
    }

    /// The app came to the foreground: make sure the glasses source is trying to connect.
    func appBecameActive() {
        config.shareConnection()
        updateLiveActivity()
        Task { await NoteSpotlight.refresh(enabled: config.spotlightNotes) }
        bridge.reconnectIfNeeded()
        runPendingIntentAction()
        Task { await postDailyDigest() }
        guard activeFrameSource == .rayBan, !rayBanManager.connectionStatus.isConnected else { return }
        print("[App] Foreground: glasses not connected, starting the source")
        startActiveFrameSource()
    }

    // MARK: - Frame Source

    private func switchFrameSource() {
        cameraManager.stop()
        rayBanManager.stop()

        if activeFrameSource == .rayBan {
            // Reconfigure audio session for Bluetooth, then route mic
            try? AudioSessionManager.shared.configureForVoiceChat()
            // Retry mic routing after DAT SDK has had time to set up streaming
            // The SDK may reset the audio route when it starts
            // No timed re-routing here: changing the audio route while the DAT session starts makes the glasses report "Device unavailable".
            if isConnected && !speechManager.isListening {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    self?.startListening()
                }
            }
        }
        startActiveFrameSource()
    }

    private func startActiveFrameSource() {
        do {
            switch activeFrameSource {
            case .iPhone:
                cameraManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
                try cameraManager.start()
                frameSourceStatus = .connected
            case .rayBan:
                rayBanManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
                try rayBanManager.start()
            }
            errorMessage = nil
        } catch {
            frameSourceStatus = .error(error.localizedDescription)
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Interrupt

    func interruptSpeaking() {
        speechManager.stopSpeaking()
        print("[Session] Speaking interrupted by user — resuming listening")
        // Brief delay for audio session to settle after stopping playback
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.startListening()
        }
    }

    // MARK: - Voice

    func toggleListening() {
        if state == .standby {
            talkPressed("screen")
            return
        }
        if speechManager.isListening {
            userPausedListening = true
            speechManager.stopListening()
            state = .idle
        } else {
            userPausedListening = false
            startListening()
        }
    }

    /// Wake-word mode: true while what's said next will be sent without the wake word
    /// (after the wake word alone, a glasses button press, or a reply that asked a question).
    private var armed = false
    private var micRetryPending = false
    private var lastListenStart = Date.distantPast
    private var quickRecognitionEnds = 0
    private var micFailures = 0
    private var currentRequestId: UUID?
    private var armTimer: Timer?
    /// How the open listening window started: right after the wake word or a button press (the speaker
    /// is certainly you), or as a follow-up after a reply (could be anyone nearby).
    private enum ArmTrust { case direct, followUp }
    private var armTrust: ArmTrust = .direct
    /// When speech was last ignored as distant, so a quick repeat on purpose can teach us we were too strict.
    private var lastRejectedAt = Date.distantPast
    /// The user message sent with the "assistant may stay silent" hint, removed again if she does.
    private var openMicMessageID: UUID?
    /// The last reply ended with a question, so a follow-up is expected.
    private var lastReplyAsked = false
    /// Time the last request was sent, for latency logging.
    private var sentAt: Date?
    private var lastPointingLog = Date.distantPast
    private static let buttonWindow: TimeInterval = 10

    private var wakeMode: Bool { config.listenMode == "wake" }

    /// Start the mic by itself once both Claude and the glasses video are up,
    /// so the wake word works without pressing anything first. Waits a moment so
    /// the glasses' audio route isn't changed while their session is starting.
    func autoStartListening() {
        guard isConnected, frameSourceStatus.isConnected, !FocusQuiet.isOn else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.isConnected, !self.speechManager.isListening,
                  !self.speechManager.isSpeaking, !self.isProcessing else { return }
            print("[Session] Auto-starting listening")
            self.startListening()
        }
    }

    func startListening(followUp: Bool) {
        if followUp && wakeMode {
            let window = ListeningStore.shared.followUpWindow(config.listening)
            print("[Session] Conversation window open for \(Int(window)) s (no wake word needed)")
            armTrust = .followUp
            arm(for: window)
        }
        startListening()
    }

    private func arm(for seconds: TimeInterval) {
        armed = true
        if state == .standby { state = .listening }
        scheduleDisarm(after: seconds)
    }

    private func scheduleDisarm(after seconds: TimeInterval) {
        armTimer?.invalidate()
        armTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.armed else { return }
                // Still talking: wait for the pause instead of cutting off mid-sentence.
                if !self.speechManager.transcribedText.trimmingCharacters(in: .whitespaces).isEmpty {
                    self.scheduleDisarm(after: 1.5)
                    return
                }
                self.disarm(tone: true)
            }
        }
    }

    private func disarm(tone: Bool) {
        armTimer?.invalidate()
        armTimer = nil
        guard armed else { return }
        armed = false
        if wakeMode && state == .listening {
            state = .standby
            if tone { speechManager.playEarcon(up: false) }
        }
    }

    /// Glasses button / touchpad / on-screen mic in standby: start listening now,
    /// fresh, and send whatever is said next (until a pause), no wake word needed.
    func talkPressed(_ source: String) {
        guard isConnected else { return }
        print("[Session] Talk pressed (\(source))")
        if MeetingNotes.shared.isActive { Task { await stopMeetingNotes() }; return }
        if speechManager.isSpeaking { speechManager.stopSpeaking() }
        speechManager.playEarcon(up: true)
        armed = true
        armTrust = .direct
        startListening()
        scheduleDisarm(after: Self.buttonWindow)
    }

    /// Returns the text to send, or nil to ignore it and keep listening.
    /// Double press: turn the camera on and listen. The camera warms up while you talk.
    func lookPressed(_ source: String) {
        guard isConnected else { return }
        print("[Session] Look pressed (\(source))")
        lookRequested = true
        Task { await rayBanManager.startCamera() }
        // A double press may arrive right after its first press already started listening.
        if armed && speechManager.isListening {
            scheduleDisarm(after: Self.buttonWindow)
        } else {
            talkPressed(source)
        }
    }

    /// What to send, and whether the speaker is certainly you (said the wake word, or pressed the button).
    private struct Gated { let text: String; let trusted: Bool }

    private func gate(_ text: String) -> Gated? {
        let stripped = Self.stripWakeWord(text, word: config.wakeWord)
        if !wakeMode { return Gated(text: stripped ?? text, trusted: stripped != nil) }
        if let rest = stripped {
            if rest.isEmpty {
                // Just the wake word: listen for the actual request.
                print("[Session] Wake word alone heard; listening for the request for \(Int(Self.buttonWindow)) s")
                speechManager.playEarcon(up: true)
                armTrust = .direct
                arm(for: Self.buttonWindow)
                return nil
            }
            return Gated(text: rest, trusted: true)
        }
        return armed ? Gated(text: text, trusted: armTrust == .direct) : nil
    }

    /// Should this request carry the "you may stay silent" hint?
    private func shouldAskModel() -> Bool {
        switch config.listening.modelCheck {
        case "off": return false
        case "always": return true
        default: return !wakeMode || ListeningStore.shared.profile.recentlyBusy() || speechManager.roomNoise() > 0.012
        }
    }

    private static func isIgnoreReply(_ text: String) -> Bool {
        text.lowercased().filter { $0.isLetter } == "ignore"
    }

    /// "Hey Claude, turn off the lamp" -> "turn off the lamp"; "Hey Claude" -> "";
    /// no wake word at the start -> nil. Accepts common mishearings of some names.
    static func stripWakeWord(_ text: String, word: String) -> String? {
        let w = word.lowercased().trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { return nil }
        var variants = [String]()
        // Longest first, so "Mark's" isn't cut short at "Mark".
        if w == "mars" { variants += ["mars's", "mark's", "mar's", "mars'", "marks", "mark"] }
        if w == "claude" { variants += ["claude's", "cloud's", "clouds", "cloud", "claud", "clod"] }
        variants.append(NSRegularExpression.escapedPattern(for: w))
        let pattern = "^\\W*(?:(?:hey|hi|hay|okay|ok|yo)[\\s,]+)?(?:" + variants.joined(separator: "|") + ")\\b[\\s,.!?:;-]*"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            // "...are you still there, Ava?": the wake word at the END also addresses her.
            let tail = "[\\s,]+(?:(?:hey|hi|hay|okay|ok|yo)[\\s,]+)?(?:" + variants.joined(separator: "|") + ")\\W*$"
            if let tre = try? NSRegularExpression(pattern: tail, options: [.caseInsensitive]),
               let tm = tre.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), tm.range.location > 0 {
                let head = ns.substring(to: tm.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
                if !head.isEmpty { return head.prefix(1).uppercased() + head.dropFirst() }
            }
            return nil
        }
        var rest = ns.substring(from: m.range.upperBound).trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = rest.first { rest = first.uppercased() + rest.dropFirst() }
        return rest
    }

    func startListening() {
        if speechManager.isSpeaking {
            speechManager.stopSpeaking()
        }
        do {
            speechManager.contextualStrings = ["Hey \(config.wakeWord)", config.wakeWord]
            try speechManager.startListening()
            lastListenStart = Date()
            if micFailures > 0 { print("[Session] Mic back after \(micFailures) failed starts") }
            micFailures = 0
            state = (wakeMode && !armed) ? .standby : .listening
            errorMessage = nil
        } catch {
            micFailures += 1
            errorMessage = "Mic: \(error.localizedDescription)"
            if micFailures == 1 || micFailures % 10 == 0 {
                print("[Session] Mic start failed (\(micFailures)x): \(error.localizedDescription); retrying")
            }
            // A stale engine keeps failing after the audio route changes while locked: rebuild it.
            if micFailures >= 3 { speechManager.rebuildAudioEngine() }
            if !micRetryPending {
                micRetryPending = true
                // In the background iOS won't start a recording at all, so don't spin: look again every 15 s.
                let delay = UIApplication.shared.applicationState != .active ? 15.0 : (micFailures < 3 ? 1.0 : 2.5)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self else { return }
                    self.micRetryPending = false
                    if self.isConnected && !self.speechManager.isListening && !self.speechManager.isSpeaking && !self.isProcessing {
                        self.startListening()
                    }
                }
            }
        }
    }

    /// Filming mode keeps the glasses camera on and sends after ~1 s of quiet instead of the usual pause.
    func applyFilmingMode() {
        speechManager.setPauseThreshold(config.filmingMode ? min(config.speechPauseThreshold, 1.0) : config.speechPauseThreshold)
        rayBanManager.keepCameraOn = config.filmingMode
    }

    private func setupBindings() {
        // When the glasses' audio link comes back, get the mic going again right away.
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.micFailures > 0, self.isConnected,
                      !self.speechManager.isListening, !self.speechManager.isSpeaking, !self.isProcessing else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self, !self.speechManager.isListening else { return }
                    print("[Session] Audio route changed; retrying mic")
                    self.speechManager.rebuildAudioEngine()
                    self.startListening()
                }
            }
            .store(in: &cancellables)

        // Warm the camera up mid-sentence when you point at something ("this", "that lamp"),
        // instead of waiting for you to finish talking.
        speechManager.$transcribedText
            .receive(on: RunLoop.main)
            .sink { [weak self] partial in
                guard let self, !self.rayBanManager.cameraOn, !partial.isEmpty,
                      HomeAssistantClient.pointsAtSomething(partial) else { return }
                let addressed = !self.wakeMode || self.armed
                    || Self.stripWakeWord(partial, word: self.config.wakeWord) != nil
                guard addressed else { return }
                if Date().timeIntervalSince(self.lastPointingLog) > 3 {
                    self.lastPointingLog = Date()
                    print("[Session] Pointing words heard, warming camera")
                }
                Task { await self.rayBanManager.startCamera() }
            }
            .store(in: &cancellables)

        speechManager.$transcribedText
            .receive(on: RunLoop.main)
            .assign(to: &$currentTranscription)

        speechManager.onSpeechPause = { [weak self] text in
            Task { @MainActor in
                guard let self else { return }
                self.offerToAmbientListening(text)
                if MeetingNotes.shared.isActive { await self.handleMeetingSpeech(text); return }
                guard let heard = self.gate(text) else {
                    print("[Session] Heard, not sent (not addressed; say \"Hey \(self.config.wakeWord)\" or press the button): \"\(text.prefix(60))\"")
                    self.startListening()
                    return
                }
                let store = ListeningStore.shared
                let mic = MicKind.current
                let level = self.speechManager.utteranceLevel()
                if heard.trusted {
                    // Certainly you: learn how loud you are, and note if we just ignored you by mistake.
                    if let level { store.learnUser(level: level, mic: mic) }
                    if Date().timeIntervalSince(self.lastRejectedAt) < 15 {
                        self.lastRejectedAt = .distantPast
                        store.miss()
                        print("[Listening] You repeated what we ignored; relaxing the distant-voice filter")
                    }
                } else if let level, store.profile.rejects(level: level, mic: mic, strictness: store.strictness(self.config.listening)) {
                    print("[Listening] Ignored quieter, distant speech (\(String(format: "%.3f", level)) vs your usual \(String(format: "%.3f", store.profile.userLevel(mic: mic) ?? 0))): \"\(heard.text.prefix(40))\"")
                    self.lastRejectedAt = Date()
                    self.startListening()
                    return
                }
                self.armTimer?.invalidate()
                self.armed = false
                // "Approve" or "deny" answers the permission request the glasses just read out.
                if heard.trusted, let ask = ApprovalCenter.shared.pending.first, let decision = ApprovalVoice.parse(heard.text, risk: ask.risk) {
                    await ApprovalCenter.shared.answer(ask.id, decision, by: "voice")
                    self.speechManager.speak(decision == .allow ? "Approved." : "Denied.")
                    self.observeSpeechCompletion()
                    return
                }
                // Place reminders and arrival briefings: "remind me to ... when I get home".
                if heard.trusted, let place = AmbientCommand.parsePlace(heard.text) {
                    await self.handlePlaceCommand(place, heard: heard.text)
                    return
                }
                // "Save that to my passwords": copy what you just said and open Passwords (nothing was stored anywhere else).
                if heard.trusted, AmbientCommand.isSavePassword(heard.text) {
                    self.transcript.append(TranscriptMessage(role: .user, text: heard.text))
                    if let said = AmbientListener.shared.takeCredential() {
                        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: said]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
                        if let url = URL(string: "passwords://") { UIApplication.shared.open(url, options: [:], completionHandler: nil) }
                        self.localReply("Copied for one minute. In Passwords tap plus, paste it into a new entry and check it, since speech recognition can get passwords wrong.", spoken: "Copied. Paste it into a new entry in Passwords, and check it.")
                    } else {
                        self.localReply("I don't have anything to save. I only keep what you said in the last two minutes, and only while ambient listening is on.")
                    }
                    return
                }
                // Ambient mode commands: only speech that is certainly yours.
                if heard.trusted, let ambient = AmbientCommand.parse(heard.text) {
                    await self.handleAmbientCommand(ambient, heard: heard.text)
                    return
                }
                // Notes are commands you give on purpose: only speech that is certainly yours can start them.
                if heard.trusted, let command = NoteCommand.parse(heard.text, noteWord: self.config.notes.noteWord) {
                    await self.handleNoteCommand(command, heard: heard.text)
                    return
                }
                await self.handleUserSpeech(heard.text, openMic: !heard.trusted && self.shouldAskModel())
            }
        }

        speechManager.onRecognitionEnded = { [weak self] in
            Task { @MainActor in
                guard let self, self.isConnected, !self.isProcessing,
                      !self.speechManager.isSpeaking,
                      self.state == .standby || self.state == .listening else { return }
                // A recognizer that dies right after starting would otherwise restart 3x a second forever.
                self.quickRecognitionEnds = Date().timeIntervalSince(self.lastListenStart) < 3 ? self.quickRecognitionEnds + 1 : 0
                let delay = self.quickRecognitionEnds < 3 ? 0.3 : min(Double(self.quickRecognitionEnds), 15)
                if self.quickRecognitionEnds == 3 { print("[Session] Recognizer keeps stopping at once; backing off") }
                try? await Task.sleep(for: .seconds(delay))
                guard !self.speechManager.isListening, !self.speechManager.isSpeaking else { return }
                self.startListening()
            }
        }

        rayBanManager.onLookPressed = { [weak self] source in
            Task { @MainActor in self?.lookPressed(source) }
        }
        rayBanManager.onTalkPressed = { [weak self] source in
            Task { @MainActor in self?.talkPressed(source) }
        }

        applyFilmingMode()

        NotificationCenter.default.publisher(for: .audioInterruptionEnded)
            .sink { [weak self] _ in self?.recoverAudio("interruption ended") }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .sink { [weak self] _ in
                self?.speechManager.rebuildAudioEngine()
                self?.recoverAudio("media services reset")
            }
            .store(in: &cancellables)
        speechManager.onBargeIn = { [weak self] in
            guard let self, self.state == .speaking else { return }
            self.speechManager.stopSpeaking()
            self.startListening(followUp: true)
        }
        startWatchdog()

        NotificationCenter.default.publisher(for: .audioInterruptionBegan)
            .sink { [weak self] _ in
                self?.speechManager.shutdownMic()
                self?.speechManager.stopSpeaking()
                self?.state = .idle
            }
            .store(in: &cancellables)
    }

    // MARK: - Send Message

    func sendText(_ text: String, attachments: [ChatAttachment] = [], openMic: Bool = false) async {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else { return }
        await handleUserSpeech(text.trimmingCharacters(in: .whitespacesAndNewlines), attachments: attachments, openMic: openMic)
    }

    private func handleUserSpeech(_ text: String, attachments: [ChatAttachment] = [], openMic: Bool = false) async {
        guard !isProcessing else {
            print("[Session] Busy with the last request; dropped: \"\(text)\"")
            return
        }
        isProcessing = true
        pendingSteps = []; currentStepTitle = nil; stepsStartedAt = nil
        sentAt = Date()
        print("[Latency] sending: \"\(text.prefix(60))\" (pause threshold \(config.speechPauseThreshold) s)")
        speechManager.playSentEarcon()
        BackgroundKeeper.shared.beginTask("request")
        scheduleAcknowledge()
        // Safety net: never stay stuck "thinking" (lost reply, hung camera) and ignore the user.
        let requestId = UUID()
        currentRequestId = requestId
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
            guard let self, self.currentRequestId == requestId, self.isProcessing else { return }
            print("[Session] No reply after 45 s; unsticking")
            BackgroundKeeper.shared.endTask("request")
            self.isProcessing = false
            self.state = .idle
            self.startListening()
        }

        // A message chosen with Reply is quoted above this one, and its text goes to the assistant as context.
        let quote = replyTarget.map { MessageQuote(id: $0.id, speaker: $0.role == .user ? "You" : ($0.speaker ?? speakerName), text: String($0.text.prefix(300))) }
        replyTarget = nil
        let userMessage = TranscriptMessage(role: .user, text: text, attachments: attachments.map(\.forTranscript), quote: quote)
        transcript.append(userMessage)
        openMicMessageID = (openMic && attachments.isEmpty) ? userMessage.id : nil
        currentTranscription = ""
        state = .thinking
        errorMessage = nil

        let wantsLook = attachments.isEmpty && (lookRequested || HomeAssistantClient.pointsAtSomething(text))
        lookRequested = false

        // Fast path: plain home commands go straight to Home Assistant.
        if attachments.isEmpty, !wantsLook, !HomeAssistantClient.needsVision(text), !HomeAssistantClient.isPersonalQuestion(text),
           config.homeAssistantFirst, let haURL = config.homeAssistantBaseURL,
           !HomeAssistantClient.needsVision(text) {
            let token = HomeAssistantToken.load()
            if !token.isEmpty,
               let result = await HomeAssistantClient(baseURL: haURL, token: token).handle(text) {
                transcript.append(TranscriptMessage(role: .assistant, text: result.speech))
                bridge.logLocalExchange(heard: text, said: result.speech)
                lastReplyAsked = result.speech.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
                state = .speaking
                speechManager.speak(result.speech)
                observeSpeechCompletion()
                isProcessing = false
                return
            }
        }

        // BETA: simple requests answered on the phone (never when the camera is wanted).
        if attachments.isEmpty, !wantsLook, let reply = await betaQuickAnswer(text) {
            transcript.append(TranscriptMessage(role: .assistant, text: reply))
            bridge.logLocalExchange(heard: text, said: reply, via: "on-device (beta)")
            lastReplyAsked = reply.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
            state = .speaking
            speechManager.speak(reply)
            observeSpeechCompletion()
            isProcessing = false
            return
        }

        // Vision modes were removed; the session's own instructions cover behavior.
        var fullText = text
        if let quote {
            fullText += "\n[The user is replying to \(quote.speaker)'s earlier message: \"\(quote.text)\"]"
        }
        if openMic && attachments.isEmpty {
            fullText += "\n[Open microphone: this may be background speech, or the user talking to someone else. If it clearly isn't meant for you, reply with exactly (ignore) and nothing else. If you are unsure, answer normally.]"
        }
        if config.beta.useBriefAnswers {
            fullText += "\n[Voice mode: keep the spoken answer to one or two short sentences unless I ask for detail.]"
        }
        if config.beta.useFastFirstReply {
            fullText += "\n[Voice mode: if the full answer will take a moment, first call the reply tool with a 3 to 6 word spoken acknowledgement, then call it again with the full answer. If the answer itself is only a few words, reply once.]"
        }

        // Grab latest frame
        var image: Data?
        let source: String
        switch activeFrameSource {
        case .iPhone:
            image = cameraManager.consumeFrame()
            source = "iphone"
        case .rayBan:
            // Camera runs only on demand: a double press, or words like "this"/"that".
            image = wantsLook ? await rayBanManager.captureFrame() : nil
            source = "rayban"
        }

        if bridge.mode == .channel, !(await bridge.ensureConnected()) {
            // After a long idle the connection can be gone: say so instead of waiting in silence.
            print("[Session] Not connected to the Mac; not sending")
            BackgroundKeeper.shared.endTask("request")
            errorMessage = "Can't reach your Mac right now. Check that Tailscale or Wi-Fi is on, then try again."
            isProcessing = false
            state = .idle
            return
        }

        if !attachments.isEmpty {
            // Attachments replace the camera frame: the user chose what to show.
            guard bridge.mode == .channel else {
                errorMessage = "Attachments need the Mac connection (channel mode)."
                isProcessing = false; state = .idle
                return
            }
            do {
                try await bridge.uploadFiles(text: fullText, files: attachments, source: "iphone")
                print("[Session] Sent to channel: \"\(text)\" with \(attachments.count) attachment(s)")
            } catch {
                print("[Session] Attachment upload failed: \(error)")
                BackgroundKeeper.shared.endTask("request")
                errorMessage = "Couldn't send the attachment. \(error.localizedDescription)"
                isProcessing = false; state = .idle
            }
        } else if bridge.mode == .channel {
            // Channel mode: send via WebSocket or HTTP upload
            if let imageData = image, imageData.count > 100_000 {
                // Large images: use HTTP multipart (avoids base64 bloat)
                do {
                    try await bridge.uploadImage(text: fullText, image: imageData, source: source)
                } catch {
                    print("[Session] Upload error, falling back to WS: \(error)")
                    bridge.sendMessage(text: fullText, image: imageData, source: source)
                }
            } else {
                // Small images or text-only: send via WebSocket
                bridge.sendMessage(text: fullText, image: image, source: source)
            }
            print("[Session] Sent to channel: \"\(text)\" with \(image != nil ? "image" : "no image")")
            // Reply comes back via onReply callback — don't set isProcessing = false here

        } else {
            // Gateway mode: REST fallback
            do {
                let response = try await bridge.chatREST(text: fullText, images: image.map { [$0] } ?? [])
                transcript.append(TranscriptMessage(
                    role: .assistant,
                    text: response.text,
                    toolCalls: response.tool_calls
                ))
                state = .speaking
                speechManager.speak(response.text)
                observeSpeechCompletion()
            } catch {
                errorMessage = error.localizedDescription
                state = .idle
            }
            isProcessing = false
        }
    }

    /// After a reconnect: ask the Mac which permission requests are still waiting.
    func syncApprovals() async {
        let (code, body) = await bridge.call("GET", "approvals", timeout: 8)
        guard code == 200, let list = body["approvals"] as? [[String: Any]] else { return }
        ApprovalCenter.shared.sync(list.compactMap(Approval.init(json:)))
    }

    // MARK: - Siri and Shortcuts

    /// A Siri or Shortcuts action that needed the app open (listen, meeting notes), run once the Mac is connected.
    func runPendingIntentAction() {
        guard isConnected, let action = IntentLaunch.take() else { return }
        print("[Siri] Running \(action)")
        switch action {
        case let a where a.hasPrefix("note:"):
            let title = String(a.dropFirst(5))
            Task { await sendText("What's in my note \"\(title)\"?") }
        case "meeting": startMeetingNotes(title: nil, source: "siri")
        default: talkPressed("siri")
        }
    }

    // MARK: - Earlier messages

    /// Loads the 20 messages before the oldest one shown. Called when you scroll to the top.
    func setReply(_ message: TranscriptMessage?) { replyTarget = message }

    func loadEarlierMessages() async {
        guard !isLoadingHistory, hasMoreHistory else { return }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        // A little before the oldest message here, so the live conversation isn't loaded twice.
        let boundary = (transcript.first?.timestamp ?? Date()).addingTimeInterval(transcript.isEmpty ? 0 : -3)
        guard let page = await bridge.history(before: boundary, limit: 20) else { return }
        let providers: Set<String> = ["claude", "codex", "gemini"]
        let older = page.turns.map { turn -> TranscriptMessage in
            let user = turn.role == "user"
            var message = TranscriptMessage(role: user ? .user : .assistant, text: turn.text,
                                            timestamp: Date(timeIntervalSince1970: turn.ts / 1000))
            if !user { message.speaker = providers.contains(turn.brain) ? speakerName : turn.brain.capitalized }
            return message
        }
        hasMoreHistory = page.more
        print("[History] Loaded \(older.count) earlier messages (more: \(page.more))")
        guard !older.isEmpty else { return }
        transcript.insert(contentsOf: older, at: 0)
    }

    // MARK: - Ambient mode

    private func setupAmbient() {
        let engine = AmbientEngine.shared
        engine.onSettingsChanged = { [weak self] s in self?.config.ambient = s }
        engine.announce = { [weak self] text in self?.announceAmbient(text) }
        engine.captureFrame = { [weak self] in
            guard let self, self.activeFrameSource == .rayBan, self.frameSourceStatus.isConnected else { return nil }
            let frame = await self.rayBanManager.captureFrame(timeout: 10, allowStale: false)
            // A glance every half minute must not keep the glasses camera streaming all night: turn it off between looks.
            if !self.rayBanManager.keepCameraOn, !self.isProcessing, self.state != .thinking { self.rayBanManager.stopCamera() }
            return frame
        }
        engine.isBusy = { [weak self] in
            guard let self else { return true }
            return !self.isConnected || self.isProcessing || self.speechManager.isSpeaking || self.state == .thinking
                || self.state == .speaking || MeetingNotes.shared.isActive || FocusQuiet.isOn
        }
        engine.pushState = { [weak self] json in self?.bridge.sendJSON(json) }
        engine.fetchHome = { [weak self] in await self?.importHomeFromMac() ?? "Not connected." }
        engine.upload = { [weak self] data in await self?.bridge.uploadAmbientFrame(data) ?? (false, "unreachable") }
        let listener = AmbientListener.shared
        listener.wakeWord = { [weak self] in self?.config.wakeWord ?? "" }
        listener.send = { [weak self] items, place in
            guard let self else { return .retry }
            var body: [String: Any] = ["source": "audio", "items": items.map(\.json)]
            if let place { body["place"] = place }
            guard let data = try? JSONSerialization.data(withJSONObject: body) else { return .drop }
            do { try await self.bridge.postJSON("staging/add", data); return .sent }
            catch ClaudeBridgeError.serverError(let code, _) where code == 409 { return .drop }
            catch { return .retry }
        }
        engine.listeningChanged = { [weak self] on in
            AmbientListener.shared.setActive(on, everyMinutes: self?.config.ambient.listenEveryMinutes ?? 10)
        }
        engine.fetchStaged = { [weak self] in await self?.bridge.fetchStaged() }
        engine.decideStaged = { [weak self] id, promote in await self?.bridge.decideStaged(id: id, promote: promote).message ?? "Not connected." }
        engine.onArrive = { [weak self] place in Task { @MainActor in await self?.giveArrivalBriefing(place) } }
        bridge.onHome = { [weak self] id, say in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let token = HomeAssistantToken.load()
                guard let url = self.config.homeAssistantBaseURL, !token.isEmpty else {
                    self.bridge.sendJSON(["type": "action_result", "id": id, "ok": false, "message": "Home Assistant isn't set up in this app's settings."]); return
                }
                var client = HomeAssistantClient(baseURL: url, token: token)
                client.timeout = 8
                if let r = await client.handle(say) { self.bridge.sendJSON(["type": "action_result", "id": id, "ok": true, "message": r.speech]) }
                else { self.bridge.sendJSON(["type": "action_result", "id": id, "ok": false, "message": "Home Assistant didn't understand that or has no matching device exposed to Assist."]) }
            }
        }
        engine.apply(config.ambient)
        scheduleAmbientReview()
    }

    /// A short spoken briefing when you get to a place that has one switched on. Built on the phone from the calendar,
    /// reminders and the ambient inbox, so it costs nothing and works without the assistant.
    private func giveArrivalBriefing(_ place: AmbientPlace) async {
        var parts = ["You're at \(place.name)."]
        if let digest = await AppleSync.shared.digest(for: Date(), skipWords: config.notes.skipList) {
            let iso = ISO8601DateFormatter()
            let upcoming = (digest["agenda"] as? [[String: String]] ?? []).compactMap { e -> (Date, String)? in
                guard let s = e["start"], let d = iso.date(from: s), d > Date(), d < Date().addingTimeInterval(6 * 3600) else { return nil }
                return (d, e["title"] ?? "Event")
            }.prefix(3)
            if !upcoming.isEmpty { parts.append("Next: " + upcoming.map { "\($0.1) at \($0.0.formatted(date: .omitted, time: .shortened))" }.joined(separator: ", ") + ".") }
            if let due = digest["due"] as? [String], !due.isEmpty { parts.append("\(due.count) reminder\(due.count == 1 ? "" : "s") due: \(due.prefix(2).joined(separator: ", ")).") }
        }
        if let items = await bridge.fetchStaged(), !items.isEmpty { parts.append("\(items.count) thing\(items.count == 1 ? "" : "s") waiting in your ambient inbox.") }
        announceAmbient(parts.joined(separator: " "))
    }

    private func handlePlaceCommand(_ command: AmbientCommand.PlaceCommand, heard: String) async {
        transcript.append(TranscriptMessage(role: .user, text: heard))
        let engine = AmbientEngine.shared
        switch command {
        case .brief(let name, let on):
            localReply(engine.setBrief(named: name, on: on))
        case .reminder(let title, let name, let arrive):
            guard let place = engine.place(named: name) else {
                localReply("I don't have a place called \(name). Say add my current location as \(name), or add my home to auto ambient, then ask again.")
                return
            }
            let saved = await AppleSync.shared.addPlaceReminder(title: title, placeName: place.name, latitude: place.latitude, longitude: place.longitude, radius: place.radius, arrive: arrive)
            localReply(saved ? "I'll remind you to \(title.lowercased()) when you \(arrive ? "get to" : "leave") \(place.name)." : "I couldn't add that reminder. Allow Reminders for Agent Vision in iPhone Settings.",
                       spoken: saved ? "Reminder set." : nil)
        }
    }

    private var lastReviewKey = ""

    /// A daily reminder to look through what ambient mode picked up.
    private func scheduleAmbientReview() {
        let a = config.ambient
        let wanted = a.reviewReminder && (a.look || a.listen) && (a.enabled || !a.places.isEmpty)
        let key = wanted ? "on-\(a.reviewHour)" : "off"
        guard key != lastReviewKey else { return }
        lastReviewKey = key
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["ambient.review"])
        guard wanted else { return }
        let content = UNMutableNotificationContent()
        content.title = "Ambient inbox"
        content.body = "See what ambient mode picked up today and keep what matters."
        content.threadIdentifier = "ambient"
        var when = DateComponents()
        when.hour = a.reviewHour
        center.add(UNNotificationRequest(identifier: "ambient.review", content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: true)))
    }

    /// Hands what you said to ambient listening, only if it passes the "this is your voice" check.
    private func offerToAmbientListening(_ text: String) {
        guard config.ambient.listen, AmbientEngine.shared.isListening, !MeetingNotes.shared.isActive else { return }
        let store = ListeningStore.shared, mic = MicKind.current
        // Loudness check against your learned level (a close microphone). With no learned level yet, nothing is kept.
        guard store.profile.userLevel(mic: mic) != nil, let level = speechManager.utteranceLevel(),
              !store.profile.rejects(level: level, mic: mic, strictness: max(0.5, store.strictness(config.listening))) else { return }
        AmbientListener.shared.heard(text, place: AmbientEngine.shared.currentPlaceName)
    }

    private func inboxText() async -> String {
        guard let items = await bridge.fetchStaged() else { return "I couldn't reach your Mac to read the ambient inbox." }
        guard !items.isEmpty else { return "Your ambient inbox is empty." }
        let first = items.prefix(3).map { "\($0.kind): \($0.text)" }.joined(separator: ". ")
        return "\(items.count) waiting. \(first). Open Settings, Ambient mode to go through them, or say promote all or dismiss all in my ambient inbox."
    }

    private func decideAllInbox(promote: Bool) async -> String {
        guard let items = await bridge.fetchStaged() else { return "I couldn't reach your Mac." }
        guard !items.isEmpty else { return "Your ambient inbox is empty." }
        var done = 0, skipped = 0
        for item in items {
            if promote && item.sensitive { skipped += 1; continue }   // personal items are only ever promoted one by one
            if await bridge.decideStaged(id: item.id, promote: promote).ok { done += 1 }
        }
        let verb = promote ? "Saved \(done) to your vault" : "Dismissed \(done)"
        return skipped > 0 ? "\(verb). \(skipped) personal item\(skipped == 1 ? "" : "s") left for you to review one at a time." : "\(verb)."
    }

    /// Automatic changes (arriving somewhere, a time limit running out): spoken when the app is open, a notification otherwise.
    private func announceAmbient(_ text: String) {
        guard !MeetingNotes.shared.isActive, !FocusQuiet.isOn else { return }
        if UIApplication.shared.applicationState == .active {
            speechManager.speak(text)
            observeSpeechCompletion()
        } else {
            let content = UNMutableNotificationContent()
            content.title = "Ambient mode"
            content.body = text
            content.threadIdentifier = "ambient"
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "ambient.\(UUID().uuidString)", content: content, trigger: nil))
        }
    }

    private func handleAmbientCommand(_ command: AmbientCommand, heard: String) async {
        transcript.append(TranscriptMessage(role: .user, text: heard))
        let engine = AmbientEngine.shared
        engine.muteAnnouncements()
        var reply: String
        switch command {
        case .turnOn(let minutes): reply = engine.turnOn(minutes: minutes)
        case .turnOff: reply = engine.turnOff()
        case .status: reply = engine.statusText()
        case .list: reply = engine.listText()
        case .addHere(let name, let block): reply = Self.describe(await engine.addCurrentLocation(name: name, block: block, source: "voice"), block: block, engine: engine)
        case .addAddress(let address, let name): reply = Self.describe(await engine.addAddress(address, name: name, block: false, source: "voice"), block: false, engine: engine)
        case .importHome: reply = await importHomeFromMac()
        case .remove(let name): reply = engine.remove(named: name)
        case .clearAll: reply = engine.clearPlaces()
        case .setLook(let on): reply = engine.setLook(on)
        case .setListen(let on):
            reply = engine.setListen(on)
            if on, ListeningStore.shared.profile.userLevel(mic: MicKind.current) == nil {
                reply += " I'm still learning how loud you are, so I won't keep anything until you've said \"Hey \(config.wakeWord)\" a few times."
            }
        case .inbox: reply = await inboxText()
        case .inboxPromoteAll: reply = await decideAllInbox(promote: true)
        case .inboxDismissAll: reply = await decideAllInbox(promote: false)
        }
        localReply(reply)
    }

    private static func describe(_ result: AmbientEngine.PlaceResult, block: Bool, engine: AmbientEngine) -> String {
        switch result {
        case .added(let p):
            var text = block ? "Added \(p.name). Ambient mode will never run within \(Int(p.radius)) metres of here."
                             : "Added \(p.name). Ambient mode will turn on by itself within \(Int(p.radius)) metres of here."
            if engine.authorization != .authorizedAlways { text += " So it works with the app closed, set Location to Always for Agent Vision in iPhone Settings." }
            return text
        case .exists(let p): return "\(p.name) is already an ambient rule for this spot."
        case .failed(let message): return message
        }
    }

    /// Asks the Mac for the home address on its Contacts card, then turns each into a place rule.
    private func importHomeFromMac() async -> String {
        switch await bridge.fetchHomeAddresses() {
        case .failure(let error): return error.message
        case .success(let addresses): return await AmbientEngine.shared.importHome(addresses)
        }
    }

    /// What the assistant asked for (the server already got your approval on this phone or watch where it matters).
    private func performAmbient(_ request: [String: Any]) async -> (ok: Bool, message: String) {
        let engine = AmbientEngine.shared
        let name = request["name"] as? String
        let radius = (request["radius"] as? Double) ?? Double(request["radius"] as? Int ?? 150)
        let block = (request["mode"] as? String) == "block"
        func place(_ r: AmbientEngine.PlaceResult) -> (Bool, String) {
            if case .failed(let m) = r { return (false, m) }
            return (true, Self.describe(r, block: block, engine: engine))
        }
        switch request["op"] as? String {
        case "status": return (true, engine.statusText())
        case "list": return (true, engine.listText())
        case "on": return (true, engine.turnOn(minutes: request["minutes"] as? Int))
        case "off": return (true, engine.turnOff())
        case "remove": return (true, engine.remove(named: name ?? ""))
        case "add_here": return place(await engine.addCurrentLocation(name: name, radius: radius, block: block, source: "assistant"))
        case "add_address": return place(await engine.addAddress(request["address"] as? String ?? "", name: name, radius: radius, block: block, source: "assistant"))
        case "import_home":
            let items = (request["addresses"] as? [[String: Any]] ?? []).compactMap { d -> (name: String, address: String)? in
                guard let a = d["address"] as? String else { return nil }
                return (d["name"] as? String ?? "Home", a)
            }
            let text = await engine.importHome(items)
            return (!text.hasPrefix("No home"), text)
        default: return (false, "unknown ambient request")
        }
    }

    // MARK: - Notes

    private func setupNotes() {
        let scheduler = MeetingScheduler.shared
        scheduler.onStart = { [weak self] title in self?.startMeetingNotes(title: title, source: "calendar") }
        // Starting by itself only works while the phone can use the mic: the app is open, or already listening.
        scheduler.canAutoStart = { [weak self] in
            guard let self else { return false }
            return UIApplication.shared.applicationState == .active || self.speechManager.isListening
        }
        scheduler.configure(config.notes)
        CallWatcher.shared.onEnded = { [weak self] ended in self?.handleCallEnded(ended) }
        CallWatcher.shared.start()
        if let title = MeetingScheduler.pendingStartTitle {
            MeetingScheduler.pendingStartTitle = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.startMeetingNotes(title: title, source: "calendar") }
        }
    }

    private func localReply(_ text: String, spoken: String? = nil) {
        var message = TranscriptMessage(role: .assistant, text: text)
        message.speaker = "Notes"
        transcript.append(message)
        isProcessing = false
        state = .speaking
        speechManager.speak(spoken ?? text)
        speechManager.$isSpeaking.dropFirst().filter { !$0 }.first().receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, self.isConnected, self.state == .speaking else { return }
            self.startListening()
        }.store(in: &cancellables)
    }

    private static func friendly(_ date: Date, time: Bool) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(time ? "EEEMMMdjmm" : "EEEMMMd")
        return f.string(from: date)
    }

    private func handleNoteCommand(_ command: NoteCommand, heard: String) async {
        switch command {
        case .quick(let text):
            transcript.append(TranscriptMessage(role: .user, text: "Note: \(text)"))
            let saved = await NotesSync.shared.send(path: "note", json: ["text": text], bridge: bridge)
            localReply(saved ? "Saved to your notes." : "Noted. It will be saved when your Mac is reachable.",
                       spoken: "Noted.")
        case .startMeeting(let title):
            startMeetingNotes(title: title, source: "voice")
        case .stopMeeting:
            if MeetingNotes.shared.isActive { await stopMeetingNotes() } else { localReply("Meeting notes aren't running.") }
        case .reminder(let title, let due, let hasTime):
            guard config.notes.voiceCapture else { await handleUserSpeech(heard); return }
            transcript.append(TranscriptMessage(role: .user, text: heard))
            if await AppleSync.shared.addReminder(title: title, due: due, hasTime: hasTime) {
                let when = due.map { " for " + Self.friendly($0, time: hasTime) } ?? ""
                localReply("Reminder added: \(title)\(when).", spoken: "Reminder added.")
            } else {
                localReply("I couldn't add that reminder. Allow Reminders for Agent Vision in iPhone Settings.", spoken: "I couldn't add that reminder.")
            }
        case .event(let title, let start, let minutes, let allDay):
            guard config.notes.voiceCapture else { await handleUserSpeech(heard); return }
            transcript.append(TranscriptMessage(role: .user, text: heard))
            if await AppleSync.shared.addEvent(title: title, start: start, minutes: minutes, allDay: allDay) {
                localReply("Added to your calendar: \(title), \(Self.friendly(start, time: !allDay)).", spoken: "Added to your calendar.")
            } else {
                localReply("I couldn't add that event. Allow Calendars for Agent Vision in iPhone Settings.", spoken: "I couldn't add that event.")
            }
        case .needsDate(let title):
            guard config.notes.voiceCapture else { await handleUserSpeech(heard); return }
            transcript.append(TranscriptMessage(role: .user, text: heard))
            localReply("I didn't hear a date for \"\(title)\". Say it again with a day and time.", spoken: "I didn't catch a date. Say it again with a day and time.")
        }
    }

    /// Starts taking meeting notes. Used by voice, the + menu and calendar prompts.
    func startMeetingNotes(title: String?, source: String, spoken: String? = nil) {
        guard MeetingNotes.shared.begin(title: title, source: source) else {
            localReply("Meeting notes are already running.")
            return
        }
        print("[Notes] Meeting notes started (\(source))")
        updateLiveActivity()
        speechManager.playEarcon(up: true)
        triggerNotesFeedback()
        armed = false
        armTimer?.invalidate()
        state = .listening
        if spoken != nil || config.notes.announce {
            // Spoken first, so the announcement isn't written into the notes.
            state = .speaking
            speechManager.speak(spoken ?? "I'm taking meeting notes. Say \"\(config.wakeWord), stop notes\" when you're done.")
            speechManager.$isSpeaking.dropFirst().filter { !$0 }.first().receive(on: RunLoop.main).sink { [weak self] _ in
                guard let self, MeetingNotes.shared.isActive else { return }
                self.state = .listening
                self.startListening()
                if self.isCallDictation { self.armDictationTimer(idle: 12) }
            }.store(in: &cancellables)
        } else {
            startListening()
        }
    }

    // MARK: Calls

    /// A short spoken note after a work call: iOS never lets an app hear the call itself.
    private var isCallDictation = false
    private var dictationTimer: Timer?
    private var dictationStartedAt = Date()

    private func handleCallEnded(_ ended: CallWatcher.Ended) {
        let notes = config.notes
        guard notes.callNotes, ended.seconds >= 30 else { return }
        if notes.callDirections == "incoming", !ended.incoming { return }
        guard notes.isWorkTime() else { print("[Notes] Call ended outside work hours; not offering notes"); return }
        guard !MeetingNotes.shared.isActive else { return }
        let minutes = max(1, ended.seconds / 60)
        let label = "Call (\(ended.incoming ? "incoming" : "outgoing"), \(minutes) min)"
        print("[Notes] \(label) ended; offering a spoken note")
        // Give the audio system a moment to come back from the call.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, !MeetingNotes.shared.isActive else { return }
            if UIApplication.shared.applicationState == .active || self.speechManager.isListening {
                self.isCallDictation = true
                self.dictationStartedAt = Date()
                self.startMeetingNotes(title: label, source: "call",
                                       spoken: "Your call ended. Tell me what to note, or stay quiet to skip.")
            } else {
                MeetingScheduler.shared.offerNow(title: label)   // a notification with a Start button
            }
        }
    }

    private func armDictationTimer(idle: TimeInterval) {
        dictationTimer?.invalidate()
        dictationTimer = Timer.scheduledTimer(withTimeInterval: idle, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isCallDictation, MeetingNotes.shared.isActive else { return }
                if MeetingNotes.shared.wordCount == 0 {
                    print("[Notes] Nothing said after the call; skipping")
                    self.isCallDictation = false
                    MeetingNotes.shared.discard()
                    self.speechManager.stopListening()
                    self.speechManager.playEarcon(up: false)
                    self.state = .idle
                    self.startListening()
                } else {
                    await self.stopMeetingNotes()
                }
            }
        }
    }

    private func triggerNotesFeedback() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }

    private func handleMeetingSpeech(_ text: String) async {
        if let rest = Self.stripWakeWord(text, word: config.wakeWord), NoteCommand.parse(rest, noteWord: config.notes.noteWord) == .stopMeeting {
            await stopMeetingNotes()
            return
        }
        MeetingNotes.shared.add(text)
        if isCallDictation {
            // A note, not a meeting: five minutes at most.
            if Date().timeIntervalSince(dictationStartedAt) > 300 { await stopMeetingNotes(); return }
            armDictationTimer(idle: 10)
        }
        startListening()   // the mic stays on; a fresh recognition picks up the next stretch
    }

    func stopMeetingNotes() async {
        defer { updateLiveActivity() }
        guard MeetingNotes.shared.isActive else { return }
        let wasCall = isCallDictation
        isCallDictation = false
        dictationTimer?.invalidate()
        speechManager.stopListening()
        speechManager.playEarcon(up: false)
        state = .thinking
        let outcome = await MeetingNotes.shared.finish(settings: config.notes, bridge: bridge, minWords: wasCall ? 3 : 15, agent: currentBrainName)
        if let outcome {
            var extra = ""
            if config.notes.remindersFromMeetings, !outcome.actionItems.isEmpty {
                let n = await AppleSync.shared.addActionItems(outcome.actionItems, from: outcome.title, agent: currentBrainName)
                if n > 0 { extra = " \(n) action item\(n == 1 ? "" : "s") added to Reminders." }
            }
            let where_ = (outcome.savedOnMac ? "Saved to your notes." : "Will be saved when your Mac is reachable.") + extra
            let body = outcome.summarized ? outcome.summary : "No summary was possible on this iPhone, so the transcript was kept."
            localReply("\(outcome.title)\n\(body)\n\(where_)", spoken: outcome.savedOnMac ? "Meeting notes saved." : "Meeting notes are ready and will be saved when your Mac is reachable.")
        } else {
            localReply("Not enough was said to make notes.", spoken: "Not enough was said to make notes.")
        }
    }

    /// Writes today's agenda and reminders into the vault's Daily note (at most every two hours).
    func postDailyDigest(force: Bool = false) async {
        guard config.notes.dailyNote, isConnected else { return }
        let key = "DailyDigestAt"
        let last = UserDefaults.standard.double(forKey: key)
        guard force || Date().timeIntervalSince1970 - last > 2 * 3600 else { return }
        guard await AppleSync.shared.calendarAccess() else { return }
        if config.notes.dailyNote { _ = await AppleSync.shared.remindersAccess() }
        guard let digest = await AppleSync.shared.digest(for: Date(), skipWords: config.notes.skipList),
              let body = try? JSONSerialization.data(withJSONObject: digest) else { return }
        do {
            try await bridge.postJSON("daily", body)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
            print("[Notes] Daily note updated")
        } catch { print("[Notes] Daily note not updated: \(error.localizedDescription)") }
    }

    /// A meeting that was running when the app was closed: finish it now so nothing is lost.
    private func recoverLeftoverMeeting() async {
        guard let saved = MeetingNotes.shared.leftover() else { return }
        print("[Notes] Finishing a meeting that was still open (\(saved.segments.count) parts)")
        _ = await MeetingNotes.shared.finish(settings: config.notes, bridge: bridge, recovered: saved, agent: currentBrainName)
    }

    private func observeSpeechCompletion() {
        speechManager.$isSpeaking
            .dropFirst()
            .filter { !$0 }
            .first()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isConnected, self.state == .speaking else { return }
                self.startListening(followUp: true)
            }
            .store(in: &cancellables)
    }

    func resetConversation() async {
        transcript.removeAll()
        bridge.resetConversation()
        errorMessage = nil
    }
}

#if DEBUG && targetEnvironment(simulator)
extension SessionViewModel {
    /// Simulator tests: a quick note, and a whole meeting fed in as recognised speech.
    func testNotes(quick: String?, meeting: [String]?) async {
        for _ in 0..<60 where !isConnected { try? await Task.sleep(for: .seconds(1)) }
        if let quick { await handleNoteCommand(.quick(quick), heard: quick) }
        if let said = ProcessInfo.processInfo.environment["VC_SAY"], let command = AmbientCommand.parse(said) {
            await handleAmbientCommand(command, heard: said)
        } else if let said = ProcessInfo.processInfo.environment["VC_SAY"], let command = NoteCommand.parse(said, noteWord: config.notes.noteWord) {
            await handleNoteCommand(command, heard: said)
        }
        // VC_INTENT_ASK / VC_INTENT_NOTE: what Siri would run, without opening the app (uses the saved settings).
        let env = ProcessInfo.processInfo.environment
        if env["VC_INTENT_ASK"] != nil || env["VC_INTENT_NOTE"] != nil { config.save() }
        if let q = env["VC_INTENT_ASK"] {
            let reply = (try? await IntentChannel.ask(q, task: "test")) ?? "FAILED"
            print("[Test] intent ask -> \(reply)")
        }
        if let n = env["VC_INTENT_NOTE"] { print("[Test] intent note saved: \(await IntentChannel.note(n))") }
        if let a = env["VC_INTENT_ACTION"] { IntentLaunch.request(a); runPendingIntentAction(); try? await Task.sleep(for: .seconds(2)); print("[Test] intent action \(a): meeting active \(MeetingNotes.shared.isActive)") }
        if ProcessInfo.processInfo.environment["VC_DIGEST"] == "1" { await postDailyDigest(force: true) }
        if let pages = Int(ProcessInfo.processInfo.environment["VC_HISTORY"] ?? "") {
            for _ in 0..<pages { await loadEarlierMessages(); try? await Task.sleep(for: .seconds(1)) }
            print("[Test] history loaded: \(transcript.count) messages, more: \(hasMoreHistory)")
        }
        if let meeting {
            startMeetingNotes(title: nil, source: "test")
            for part in meeting { MeetingNotes.shared.add(part) }
            try? await Task.sleep(for: .seconds(2))
            await stopMeetingNotes()
        }
        // VC_CALL="incoming:120": a call of that many seconds just ended. VC_CALL_SAY: what is said afterwards.
        if let call = ProcessInfo.processInfo.environment["VC_CALL"] {
            let parts = call.split(separator: ":")
            let incoming = parts.first == "incoming"
            let seconds = Int(parts.last ?? "120") ?? 120
            let id = UUID()
            let now = Date()
            CallWatcher.shared.handle(id: id, hasConnected: true, hasEnded: false, outgoing: !incoming, now: now.addingTimeInterval(-Double(seconds)))
            CallWatcher.shared.handle(id: id, hasConnected: true, hasEnded: true, outgoing: !incoming, now: now)
            for _ in 0..<20 where !MeetingNotes.shared.isActive { try? await Task.sleep(for: .seconds(1)) }
            if let say = ProcessInfo.processInfo.environment["VC_CALL_SAY"] {
                try? await Task.sleep(for: .seconds(6))
                await handleMeetingSpeech(say)
            }
        }
        print("[Test] notes done")
    }
}
#endif
