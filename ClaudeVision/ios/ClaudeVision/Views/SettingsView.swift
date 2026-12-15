import SwiftUI
import AVFoundation

struct SettingsView: View {
    @Binding var config: ClaudeConfig
    @Binding var activeFrameSource: FrameSourceType
    let isConnected: Bool
    let frameSourceStatus: FrameSourceStatus
    let rayBanManager: RayBanManager
    @ObservedObject var modeManager: ModeManager
    let onConnect: () -> Void
    let onConnectGlasses: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var installedVoices = AppleVoices.installedEnglish()
    @State private var testResult: String?
    @State private var isTesting = false
    @State private var showRayBanInstructions = false
    @State private var showAddCustomMode = false
    @State private var haToken: String = HomeAssistantToken.load()
    @State private var haTestResult: String?
    @State private var haVoices: [(id: String, name: String)] = []

    // Anthropic brand accent
    private let accentColor = Color(red: 232/255, green: 123/255, blue: 53/255)

    var body: some View {
        NavigationStack {
            List {
                // -- Connection Status --
                connectionStatusSection

                // -- Server Settings --
                serverSection
                homeAssistantSection

                // -- Voice & Speech --
                voiceSection

                // -- ElevenLabs key and voice, only when it is the selected TTS provider --
                if config.ttsProvider == "elevenlabs" {
                    elevenLabsSection
                }

                // -- Meta Ray-Ban Glasses --
                rayBanSection

                // -- Experiments (all off by default) --
                betaSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .tint(accentColor)
            .sheet(isPresented: $showRayBanInstructions) {
                RayBanInstructionsView()
            }
            .sheet(isPresented: $showAddCustomMode) {
                AddCustomModeView(modeManager: modeManager)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onConnect()
                        dismiss()
                    } label: {
                        Text("Connect")
                            .fontWeight(.semibold)
                    }
                }
            }
        }
    }

    // MARK: - Connection Status

    private var connectionStatusSection: some View {
        Section {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isConnected ? .green.opacity(0.15) : .red.opacity(0.15))
                        .frame(width: 36, height: 36)
                    Image(systemName: isConnected ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(isConnected ? .green : .red)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(isConnected ? "Connected" : "Disconnected")
                        .font(.headline)
                    Text(isConnected ? "Gateway is reachable" : "Tap Connect to establish a session")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Circle()
                    .fill(isConnected ? .green : .red)
                    .frame(width: 10, height: 10)
                    .shadow(color: isConnected ? .green.opacity(0.5) : .clear, radius: 4)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Server Settings

    private var serverSection: some View {
        Section {
            HStack(spacing: 14) {
                settingIcon("server.rack", color: .blue)
                Text("Host")
                Spacer()
                TextField("Mac IP, e.g. 192.168.1.20", text: $config.gatewayHost)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                settingIcon("globe", color: .blue)
                Text("Away Host")
                Spacer()
                TextField("Optional: your-mac.tailnet.ts.net", text: $config.awayHost)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                settingIcon("number", color: .blue)
                Text("Port")
                Spacer()
                TextField("18790", text: Binding(
                    get: { String(config.gatewayPort) },
                    set: { config.gatewayPort = Int($0) ?? 18790 }
                ))
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.numberPad)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                settingIcon("key.fill", color: .blue)
                Text("Channel Token")
                Spacer()
                SecureField("paste token", text: $config.channelToken)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            // Test Connection Button
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                testConnection()
            } label: {
                HStack(spacing: 14) {
                    settingIcon("bolt.horizontal.circle.fill", color: accentColor)

                    Text("Test Connection")
                        .foregroundStyle(.primary)

                    Spacer()

                    if isTesting {
                        ProgressView()
                            .tint(accentColor)
                    } else if let result = testResult {
                        HStack(spacing: 4) {
                            Image(systemName: result.contains("OK") ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(result.contains("OK") ? .green : .red)
                            Text(result)
                                .font(.caption)
                                .foregroundStyle(result.contains("OK") ? .green : .red)
                        }
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        } header: {
            Label("Gateway Connection", systemImage: "network")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
    }

    // MARK: - Home Assistant

    private var homeAssistantSection: some View {
        Section {
            HStack(spacing: 14) {
                settingIcon("house.fill", color: .orange)
                Text("Address")
                Spacer()
                TextField("server.tailnet.ts.net:8123", text: $config.homeAssistantURL)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                settingIcon("key.fill", color: .orange)
                Text("Access Token")
                Spacer()
                SecureField("long-lived token", text: $haToken)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: haToken) { _, newValue in HomeAssistantToken.save(newValue) }
            }

            Toggle(isOn: $config.homeAssistantFirst) {
                HStack(spacing: 14) {
                    settingIcon("bolt.fill", color: .orange)
                    Text("Try Home Assistant first")
                }
            }

            Button {
                testHomeAssistant()
            } label: {
                HStack(spacing: 14) {
                    settingIcon("checkmark.seal.fill", color: .orange)
                    Text("Test Home Assistant").foregroundStyle(.primary)
                    Spacer()
                    if let r = haTestResult {
                        Text(r).font(.caption).foregroundStyle(r.hasPrefix("OK") ? .green : .red)
                    }
                }
            }
        } header: {
            Label("Home Assistant", systemImage: "house")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
    }

    /// Lists Home Assistant's speech engines (tts.* entities) for the Voice picker.
    private func loadHAVoices() async {
        guard let base = config.homeAssistantBaseURL, !haToken.isEmpty else { haVoices = []; return }
        var req = URLRequest(url: base.appendingPathComponent("api/states"))
        req.timeoutInterval = 5
        req.setValue("Bearer \(haToken.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let states = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        haVoices = states.compactMap { st in
            guard let id = st["entity_id"] as? String, id.hasPrefix("tts.") else { return nil }
            let name = (st["attributes"] as? [String: Any])?["friendly_name"] as? String ?? id
            return (id, name)
        }.sorted { $0.name < $1.name }
    }

    private func testHomeAssistant() {
        haTestResult = "…"
        Task {
            guard let base = config.homeAssistantBaseURL, !haToken.isEmpty else {
                haTestResult = "Add address and token"
                return
            }
            var req = URLRequest(url: base.appendingPathComponent("api/"))
            req.timeoutInterval = 5
            req.setValue("Bearer \(haToken.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
            do {
                let (_, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                haTestResult = code == 200 ? "OK" : (code == 401 ? "Token rejected" : "HTTP \(code)")
            } catch {
                haTestResult = "Can't reach it"
            }
        }
    }

    // MARK: - Modes Section

    private var modesSection: some View {
        Section {
            // Active mode display
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(modeManager.activeMode.swiftColor.opacity(0.15))
                        .frame(width: 36, height: 36)
                    Image(systemName: modeManager.activeMode.icon)
                        .font(.system(size: 18))
                        .foregroundStyle(modeManager.activeMode.swiftColor)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Active: \(modeManager.activeMode.name)")
                        .font(.headline)
                    Text(modeManager.activeMode.systemPrompt.prefix(60) + "...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.vertical, 2)

            // Built-in modes with visibility toggles
            ForEach(VisionMode.builtInModes) { mode in
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(mode.swiftColor.opacity(0.15))
                            .frame(width: 30, height: 30)
                        Image(systemName: mode.icon)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(mode.swiftColor)
                    }
                    Text(mode.name)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { modeManager.isBuiltInModeVisible(mode.id) },
                        set: { _ in modeManager.toggleBuiltInModeVisibility(id: mode.id) }
                    ))
                    .labelsHidden()
                }
            }

            // Custom modes (swipe to delete)
            let customModes = modeManager.allModes.filter { !$0.isBuiltIn }
            if !customModes.isEmpty {
                ForEach(customModes) { mode in
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(mode.swiftColor.opacity(0.15))
                                .frame(width: 30, height: 30)
                            Image(systemName: mode.icon)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(mode.swiftColor)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(mode.name)
                                .font(.body)
                            Text("Custom")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(mode.swiftColor.opacity(0.6))
                    }
                }
                .onDelete { indexSet in
                    for index in indexSet {
                        let mode = customModes[index]
                        modeManager.deleteCustomMode(id: mode.id)
                    }
                }
            }

            // Add Custom Mode button
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showAddCustomMode = true
            } label: {
                HStack(spacing: 14) {
                    settingIcon("plus.circle.fill", color: accentColor)
                    Text("Add Custom Mode")
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        } header: {
            Label("Vision Modes", systemImage: "eye.circle")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
    }

    // MARK: - Camera Source

    private var cameraSection: some View {
        Section {
            Picker("Source", selection: $activeFrameSource) {
                ForEach(FrameSourceType.allCases) { source in
                    Label(source.rawValue, systemImage: source.icon)
                        .tag(source)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

            HStack(spacing: 14) {
                settingIcon("camera.badge.ellipsis", color: .purple)
                Text("Status")
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(frameStatusDotColor)
                        .frame(width: 8, height: 8)
                    Text(frameSourceStatus.label)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    settingIcon("timer", color: .purple)
                    Text("Frame Interval")
                    Spacer()
                    Text("\(config.videoFrameInterval, specifier: "%.1f")s")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $config.videoFrameInterval, in: 0.5...5.0, step: 0.5)
                    .tint(accentColor)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    settingIcon("photo.badge.checkmark", color: .purple)
                    Text("JPEG Quality")
                    Spacer()
                    Text("\(Int(config.videoJPEGQuality * 100))%")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $config.videoJPEGQuality, in: 0.1...1.0, step: 0.1)
                    .tint(accentColor)
            }
        } header: {
            Label("Camera Source", systemImage: "camera")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
    }

    // MARK: - Ray-Ban Section

    private var rayBanSection: some View {
        Section {
            Toggle(isOn: $config.filmingMode) {
                HStack(spacing: 14) {
                    settingIcon("video.fill", color: .red)
                    Text("Filming mode")
                }
            }

            // Device row
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(accentColor.opacity(0.15))
                        .frame(width: 36, height: 36)
                    Image(systemName: "eyeglasses")
                        .font(.system(size: 18))
                        .foregroundStyle(accentColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(rayBanManager.glassesName)
                        .font(.body)
                    if activeFrameSource == .rayBan {
                        Text("Stream: \(frameSourceStatus.label)")
                            .font(.caption)
                            .foregroundStyle(frameSourceStatus.isConnected ? .green : accentColor)
                    }
                }

                Spacer()

                if rayBanManager.hasActiveDevice {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("Paired")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
            }
            .padding(.vertical, 2)

            // Registration status
            HStack(spacing: 14) {
                settingIcon("person.badge.key", color: .mint)
                Text("Registration")
                Spacer()
                Text(rayBanManager.isRegistered ? "Registered" : "Not Registered")
                    .font(.subheadline)
                    .foregroundStyle(rayBanManager.isRegistered ? .green : accentColor)
            }

            // What the SDK says about the glasses right now, and the last problem in plain words
            VStack(alignment: .leading, spacing: 6) {
                Text(rayBanManager.deviceSummary)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                if let issue = rayBanManager.lastIssue {
                    Text(issue)
                        .font(.caption)
                        .foregroundStyle(accentColor)
                }
            }

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                rayBanManager.restart()
            } label: {
                HStack(spacing: 14) {
                    settingIcon("arrow.clockwise.circle.fill", color: accentColor)
                    Text("Restart Glasses Connection")
                        .foregroundStyle(.primary)
                    Spacer()
                }
            }

            // Connect button: also shown when registered, so Meta AI can be opened to wake the glasses link
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onConnectGlasses()
            } label: {
                HStack(spacing: 14) {
                    settingIcon("link.circle.fill", color: accentColor)
                    Text(rayBanManager.isRegistered ? "Open Meta AI to Reconnect Glasses" : "Connect Glasses via Meta AI")
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "arrow.up.right.square")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                }
            }

            // Setup instructions
            Button {
                showRayBanInstructions = true
            } label: {
                HStack(spacing: 14) {
                    settingIcon("book.closed.fill", color: .indigo)
                    Text("Setup Instructions")
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        } header: {
            Label("Meta Ray-Ban Glasses", systemImage: "eyeglasses")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
    }

    // MARK: - Voice Section

    private var voiceSection: some View {
        Section {
            HStack(spacing: 14) {
                settingIcon("ear", color: .green)
                Picker("Listen", selection: $config.listenMode) {
                    Text("Always").tag("always")
                    Text("Wake word or button").tag("wake")
                }
            }

            if config.listenMode == "wake" {
                HStack(spacing: 14) {
                    settingIcon("text.bubble", color: .green)
                    Text("Wake Word")
                    Spacer()
                    TextField("Claude", text: $config.wakeWord)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    settingIcon("waveform", color: .green)
                    Text("Pause Threshold")
                    Spacer()
                    Text("\(config.speechPauseThreshold, specifier: "%.1f")s")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $config.speechPauseThreshold, in: 0.5...4.0, step: 0.5)
                    .tint(accentColor)
            }

            HStack(spacing: 14) {
                settingIcon("speaker.wave.3.fill", color: .green)
                Picker("TTS Provider", selection: $config.ttsProvider) {
                    Text("iPhone").tag("iphone")
                    Text("ElevenLabs").tag("elevenlabs")
                    Text("Home Assistant").tag("homeassistant")
                }
            }
            .task(id: config.homeAssistantURL + haToken) { await loadHAVoices() }

            if config.ttsProvider == "homeassistant" {
                homeAssistantVoicePicker
            }

            if config.ttsProvider != "iphone" {
                Text("The iPhone voice below is used if \(config.ttsProvider == "elevenlabs" ? "ElevenLabs" : "Home Assistant") can't speak.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            appleVoicePickers
        } header: {
            Label("Voice & Speech", systemImage: "mic.circle")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
    }

    private var homeAssistantVoicePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                settingIcon("house.fill", color: .orange)
                Picker("HA Voice", selection: $config.homeAssistantVoice) {
                    Text("Choose a voice").tag("")
                    ForEach(haVoices, id: \.id) { v in Text(v.name).tag(v.id) }
                    if !config.homeAssistantVoice.isEmpty && !haVoices.contains(where: { $0.id == config.homeAssistantVoice }) {
                        Text(config.homeAssistantVoice).tag(config.homeAssistantVoice)
                    }
                }
            }
            if config.homeAssistantBaseURL == nil || haToken.isEmpty {
                Text("Add your Home Assistant address and access token above to list its voices.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Apple voice pickers

    @ViewBuilder
    private var appleVoicePickers: some View {
        let voices = installedVoices
        VStack(alignment: .leading, spacing: 10) {
            if !voices.contains(where: { $0.quality != .default }) {
                missingVoiceNotice
            }
            HStack(spacing: 14) {
                settingIcon("person.wave.2.fill", color: .green)
                Picker("Voice", selection: $config.appleVoiceId) {
                    Text("Automatic (best installed)").tag("")
                    ForEach(voices, id: \.identifier) { v in
                        Text(AppleVoices.label(v)).tag(v.identifier)
                    }
                    if !config.appleVoiceId.isEmpty && !voices.contains(where: { $0.identifier == config.appleVoiceId }) {
                        Text("Not installed").tag(config.appleVoiceId)
                    }
                }
                .pickerStyle(.menu)
            }
            HStack(spacing: 14) {
                settingIcon("arrow.uturn.backward.circle.fill", color: .green)
                Picker("Backup Voice", selection: $config.appleBackupVoiceId) {
                    Text("Automatic").tag("")
                    ForEach(voices, id: \.identifier) { v in
                        Text(AppleVoices.label(v)).tag(v.identifier)
                    }
                    if !config.appleBackupVoiceId.isEmpty && !voices.contains(where: { $0.identifier == config.appleBackupVoiceId }) {
                        Text("Not installed").tag(config.appleBackupVoiceId)
                    }
                }
                .pickerStyle(.menu)
            }
            Button {
                VoicePreviewer.shared.preview(identifier: config.appleVoiceId, backup: config.appleBackupVoiceId)
            } label: {
                Label("Preview voice", systemImage: "play.circle.fill")
            }
            Text("Premium voices sound best. To add more: iPhone Settings → \(voiceDownloadPath), then download a Premium voice. The backup voice is used if the main one gets removed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        // A voice can be downloaded while the app is in the background.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { installedVoices = AppleVoices.installedEnglish() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification).receive(on: RunLoop.main)) { _ in
            installedVoices = AppleVoices.installedEnglish()
        }
    }

    /// Where iOS keeps the voice downloads. iOS 26 renamed Spoken Content.
    private var voiceDownloadPath: String {
        if #available(iOS 26.0, *) {
            return "Accessibility → Read & Speak → Voices → English"
        }
        return "Accessibility → Spoken Content → Voices → English"
    }

    /// Shown while only basic voices are installed. iOS has no public link to the download screen.
    private var missingVoiceNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Only basic voices are installed", systemImage: "arrow.down.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            Text("For a natural sounding voice, download a free Premium or Enhanced one. In the Settings app, open \(voiceDownloadPath), pick a voice (Ava is the default here), then come back.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(.borderless)
            Text("It opens on VisionClaude's page. Tap Back until you reach the main Settings list.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Beta Section

    private var betaStatusLines: [String] {
        var lines: [String] = []
        if #available(iOS 26.0, *) {
            lines.append("On-device model: \(LocalAnswerer.unavailableReason())")
        } else {
            lines.append("Needs iOS 26 or newer for on-device speech and answers.")
        }
        return lines
    }

    private var betaSection: some View {
        Section {
            Toggle(isOn: $config.beta.enabled) {
                HStack(spacing: 14) {
                    settingIcon("flask.fill", color: .purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable beta features")
                        Text("Master switch. Off = the app works exactly as before.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if config.beta.enabled {
                betaToggle("On-device speech recognition", "Apple's newer SpeechAnalyzer instead of the classic recognizer. Falls back automatically if it can't run.", "waveform", $config.beta.onDeviceSTT)
                betaToggle("Quick send", "After a finished sentence, send after a short pause (about 1 s) instead of the full pause setting.", "bolt.fill", $config.beta.quickSend)
                betaToggle("Quick answers on the phone", "Greetings, thanks, time/date and simple facts are answered instantly on the phone. Anything else still goes to Claude.", "iphone.gen3", $config.beta.quickAnswers)
                betaToggle("Smart pause", "Waits a little longer when a sentence is clearly unfinished (\"and…\", \"so…\", \"the…\") so you aren't cut off.", "ellipsis.bubble.fill", $config.beta.smartPause)
                betaToggle("Brief spoken answers", "Asks Claude to keep spoken answers to one or two sentences, so replies start and finish sooner. Adds a short line to what's sent.", "text.badge.minus", $config.beta.briefAnswers)
                betaToggle("Say \"one sec\" when \(config.assistantName) is slow", "If there's no reply after 5 seconds, \(config.assistantName) says a short filler so it never feels dead.", "hourglass", $config.beta.acknowledge)
                betaToggle("Fast first reply", "Claude answers in two steps: a quick spoken acknowledgement, then the full answer. Adds a short line to what's sent.", "bubble.left.and.bubble.right.fill", $config.beta.fastFirstReply)
                betaToggle("Interrupt by talking", "Talk over a reply to stop it and take your turn. Works only with the glasses or a headset mic.", "hand.raised.fill", $config.beta.bargeIn)
                betaToggle("Lock screen & AirPods control", "Plays inaudible audio so iOS keeps the app running, and shows a lock-screen card. An AirPods or headset button press acts like the talk button.", "lock.iphone", $config.beta.stayAlive)
                betaToggle("Offline alert", "Sends a notification if the connection to your Mac drops while the app isn't open. Asks for notification permission.", "bell.badge.fill", $config.beta.disconnectAlerts)

                Button(role: .destructive) {
                    config.beta.allOff()
                } label: {
                    Text("Turn all beta features off")
                }
            }
        } header: {
            Text("Beta")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Experiments to try. Each has its own switch, and the base setup keeps working if any of them misbehave.")
                if config.beta.enabled { ForEach(betaStatusLines, id: \.self) { Text($0) } }
            }
        }
    }

    private func betaToggle(_ title: String, _ detail: String, _ icon: String, _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            HStack(spacing: 14) {
                settingIcon(icon, color: .purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - ElevenLabs Section

    private var elevenLabsSection: some View {
        Section {
            HStack(spacing: 14) {
                settingIcon("key.fill", color: .cyan)
                Text("API Key")
                Spacer()
                SecureField("ElevenLabs API key", text: $config.elevenLabsAPIKey)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            if !config.elevenLabsAPIKey.isEmpty {
                let selectedVoice = ElevenLabsVoice.voice(for: config.elevenLabsVoiceId)

                // Voice picker (Navigation-style for better UX)
                Picker(selection: $config.elevenLabsVoiceId) {
                    ForEach(ElevenLabsVoice.allVoices) { voice in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(voice.name)
                                    .font(.body)
                                Text(voice.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tag(voice.id)
                    }
                } label: {
                    HStack(spacing: 14) {
                        settingIcon("person.wave.2.fill", color: .cyan)
                        Text("Voice")
                        Spacer()
                        Text(selectedVoice.name)
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: config.elevenLabsVoiceId) { _, newValue in
                    let voice = ElevenLabsVoice.voice(for: newValue)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    print("[Settings] Voice changed to: \(voice.name)")
                }
            }
        } header: {
            Label("ElevenLabs TTS", systemImage: "waveform.circle")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
    }

    // MARK: - Helpers

    private func settingIcon(_ name: String, color: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(color.opacity(0.15))
                .frame(width: 30, height: 30)
            Image(systemName: name)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(color)
        }
    }

    private var frameStatusDotColor: Color {
        switch frameSourceStatus {
        case .connected: return .green
        case .connecting: return .yellow
        case .error: return .red
        default: return .gray
        }
    }

    private func testConnection() {
        isTesting = true
        testResult = nil

        Task {
            do {
                let bridge = ClaudeBridge(config: config)
                let health = try await bridge.checkHealth()
                testResult = "OK (\(health.status), \(bridge.activeRoute))"
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                testResult = "Failed"
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            isTesting = false
        }
    }
}

// MARK: - Add Custom Mode Sheet

struct AddCustomModeView: View {
    @ObservedObject var modeManager: ModeManager
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var selectedIcon = "star.fill"
    @State private var selectedColor = "#E87B35"
    @State private var systemPrompt = ""
    @State private var quickActionsText = ""

    private let accentColor = Color(red: 232/255, green: 123/255, blue: 53/255)

    // Grid of common SF Symbols for the icon picker
    private let iconOptions: [String] = [
        "star.fill", "heart.fill", "flame.fill", "leaf.fill",
        "hammer.fill", "paintbrush.fill", "wrench.fill", "scissors",
        "cart.fill", "bag.fill", "creditcard.fill", "house.fill",
        "building.2.fill", "car.fill", "airplane", "bus.fill",
        "cross.case.fill", "stethoscope", "pill.fill", "syringe.fill",
        "book.fill", "graduationcap.fill", "pencil", "ruler.fill",
        "music.note", "film.fill", "camera.fill", "photo.fill",
        "gamecontroller.fill", "sportscourt.fill", "figure.walk", "dumbbell.fill",
        "cup.and.saucer.fill", "fork.knife", "wineglass.fill", "birthday.cake.fill",
        "pawprint.fill", "globe", "map.fill", "location.fill",
        "magnifyingglass", "lightbulb.fill", "antenna.radiowaves.left.and.right", "wifi",
        "lock.fill", "key.fill", "shield.fill", "checkmark.seal.fill",
        "chart.bar.fill", "chart.pie.fill", "function", "number"
    ]

    // Preset colors for the color picker
    private let colorOptions: [String] = [
        "#E87B35", "#EF4444", "#F59E0B", "#EAB308",
        "#22C55E", "#06B6D4", "#3B82F6", "#6366F1",
        "#A855F7", "#EC4899", "#F43F5E", "#84CC16"
    ]

    var body: some View {
        NavigationStack {
            Form {
                // Name
                Section("Mode Name") {
                    TextField("e.g. Chef, Gardener, Tutor", text: $name)
                }

                // Icon
                Section("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 8), spacing: 8) {
                        ForEach(iconOptions, id: \.self) { icon in
                            Button {
                                selectedIcon = icon
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                Image(systemName: icon)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(selectedIcon == icon ? .white : .primary)
                                    .frame(width: 36, height: 36)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(selectedIcon == icon ? previewColor : Color(.systemGray5))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Color
                Section("Color") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                        ForEach(colorOptions, id: \.self) { hex in
                            let color = hexToColor(hex)
                            Button {
                                selectedColor = hex
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(color)
                                        .frame(width: 36, height: 36)
                                    if selectedColor == hex {
                                        Circle()
                                            .strokeBorder(.white, lineWidth: 2.5)
                                            .frame(width: 36, height: 36)
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // System Prompt
                Section {
                    TextEditor(text: $systemPrompt)
                        .frame(minHeight: 100)
                        .font(.body)
                } header: {
                    Text("System Prompt")
                }

                // Quick Actions
                Section {
                    TextField("What is this?, Check condition, Read label", text: $quickActionsText)
                } header: {
                    Text("Quick Actions (comma-separated)")
                }

                // Preview
                Section("Preview") {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(previewColor.opacity(0.15))
                                .frame(width: 40, height: 40)
                            Image(systemName: selectedIcon)
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(previewColor)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name.isEmpty ? "Untitled Mode" : name)
                                .font(.headline)
                            Text(systemPrompt.isEmpty ? "No system prompt" : String(systemPrompt.prefix(50)) + "...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .navigationTitle("New Custom Mode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        saveMode()
                    }
                    .fontWeight(.semibold)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || systemPrompt.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var previewColor: Color {
        hexToColor(selectedColor)
    }

    private func hexToColor(_ hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return .orange }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    private func saveMode() {
        let actions = quickActionsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        modeManager.addCustomMode(
            name: name.trimmingCharacters(in: .whitespaces),
            icon: selectedIcon,
            color: selectedColor,
            prompt: systemPrompt.trimmingCharacters(in: .whitespaces),
            quickActions: actions
        )

        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
    }
}

// MARK: - Ray-Ban Setup Instructions Sheet

struct RayBanInstructionsView: View {
    @Environment(\.dismiss) private var dismiss
    private let accentColor = Color(red: 232/255, green: 123/255, blue: 53/255)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // Header
                    HStack(spacing: 16) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(accentColor.opacity(0.15))
                                .frame(width: 56, height: 56)
                            Image(systemName: "eyeglasses")
                                .font(.system(size: 28))
                                .foregroundStyle(accentColor)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Meta Ray-Ban Setup")
                                .font(.title2.bold())
                            Text("Developer Mode Configuration")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.bottom, 4)

                    Divider()

                    // Prerequisites
                    sectionHeader("Prerequisites", icon: "checkmark.circle")
                    bulletPoint("Meta Ray-Ban Smart Glasses or Ray-Ban Display glasses")
                    bulletPoint("Meta AI app installed on this iPhone")
                    bulletPoint("Glasses paired and connected via Meta AI app")
                    linkButton("Download Meta AI App", url: "https://apps.apple.com/app/meta-ai/id1662457680")

                    Divider()

                    // Step-by-step
                    sectionHeader("Step 1: Pair Your Glasses", icon: "wave.3.right")
                    stepView(1, "Open the Meta AI app on your iPhone")
                    stepView(2, "Sign in with your Meta account")
                    stepView(3, "Follow the in-app pairing flow to connect your glasses via Bluetooth")
                    stepView(4, "Make sure glasses are fully updated (Meta AI app will prompt if needed)")

                    Divider()

                    sectionHeader("Step 2: Enable Developer Mode", icon: "wrench.and.screwdriver")
                    stepView(5, "In the Meta AI app, go to:\nSettings → App Info, then tap the app version number 5 times")
                    stepView(6, "Turn Developer Mode ON for your glasses (it can switch off after Meta AI or firmware updates)")
                    stepView(7, "Restart your glasses with the power switch: off, wait 5 seconds, on")

                    Divider()

                    sectionHeader("Step 3: Connect in VisionClaude", icon: "eyeglasses")
                    stepView(8, "Return to VisionClaude")
                    stepView(9, "Tap \"Connect Glasses via Meta AI\" and approve VisionClaude in the Meta AI app")
                    stepView(10, "Back in VisionClaude, set Camera Source to Meta Ray-Ban")
                    stepView(11, "The first time, Meta AI asks for camera permission — tap Allow. Wear the glasses with the arms unfolded")
                    stepView(12, "Once connected, the camera feed from your glasses will appear in VisionClaude")

                    Divider()

                    sectionHeader("Troubleshooting", icon: "questionmark.circle")
                    bulletPoint("\"Device unavailable\" or \"session keeps stopping\": turn the glasses off and on, wear them with the arms open, then tap Restart Glasses Connection in Settings")
                    bulletPoint("Registration fails: check Developer Mode is still ON in Meta AI (updates can turn it off). Meta AI keeps one Developer Mode app at a time")
                    bulletPoint("No device found: glasses powered on, arms unfolded, connected to this iPhone in Meta AI")
                    bulletPoint("Glasses need update: open Meta AI and install the firmware update (Meta's SDK needs glasses firmware V130+)")
                    bulletPoint("App won't open after a week: free Apple IDs re-sign every 7 days — re-run ./setup.sh with the iPhone plugged in")
                    linkButton("DAT Developer Docs", url: "https://wearables.developer.meta.com/docs/develop/")
                    linkButton("Meta SDK on GitHub", url: "https://github.com/meta/meta-wearables-dat-ios")

                    Spacer(minLength: 40)
                }
                .padding(20)
            }
            .navigationTitle("Ray-Ban Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func sectionHeader(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.headline)
            .foregroundStyle(accentColor)
    }

    private func bulletPoint(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "circle.fill")
                .font(.system(size: 5))
                .foregroundStyle(accentColor)
                .padding(.top, 7)
            Text(text)
                .font(.body)
        }
        .padding(.leading, 4)
    }

    private func stepView(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle()
                    .fill(accentColor)
                    .frame(width: 28, height: 28)
                Text("\(number)")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
            }
            Text(text)
                .font(.body)
        }
        .padding(.leading, 4)
    }

    private func linkButton(_ title: String, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.right.square")
                Text(title)
            }
            .font(.subheadline)
            .foregroundStyle(accentColor)
        }
        .padding(.leading, 18)
    }
}
