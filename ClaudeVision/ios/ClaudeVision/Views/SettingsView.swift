import SwiftUI
import AVFoundation
import UserNotifications

struct SettingsView: View {
    @Binding var config: ClaudeConfig
    @Binding var activeFrameSource: FrameSourceType
    let isConnected: Bool
    let frameSourceStatus: FrameSourceStatus
    let rayBanManager: RayBanManager
    /// The live connection to the Mac (already knows whether home or away is in use).
    let bridge: ClaudeBridge
    @ObservedObject var modeManager: ModeManager
    let onConnect: () -> Void
    let onConnectGlasses: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var installedVoices = AppleVoices.installedEnglish()
    @ObservedObject private var listeningStore = ListeningStore.shared
    @State private var micModeName = MicMode.activeName
    @State private var notesFolder = ""
    @State private var notesFolderDraft = ""
    @State private var notesFolderMessage: String?
    @State private var calendarDenied = false
    @State private var memory: [String: Any] = [:]
    @State private var memoryGrant = true
    @State private var memoryMessage: String?
    @State private var confirmMemory = false
    @State private var memoryBusy = false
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

                // -- Background voices: TVs, other people, talking to someone else --
                backgroundVoicesSection

                // -- Quick notes and meeting notes --
                notesSection

                // -- Ambient mode: automatic looks through the glasses --
                ambientSection

                // -- A starter memory bank for the assistants --
                memorySection

                // -- Watch, Siri, Spotlight and what the assistant may do on this phone --
                phoneSection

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
                        .scaledFont(20)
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
                        .scaledFont(18)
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
                            .scaledFont(14, weight: .medium)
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
                                .scaledFont(14, weight: .medium)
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
                            .scaledFont(10)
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
                        .scaledFont(18)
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

            HStack(spacing: 14) {
                settingIcon("person.text.rectangle", color: .green)
                Text("Agent Name")
                Spacer()
                TextField(config.wakeWord.isEmpty ? "Assistant" : config.wakeWord.capitalized, text: $config.agentName)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                settingIcon("text.bubble", color: .green)
                Text("Wake Word")
                Spacer()
                TextField("Claude", text: $config.wakeWord)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .foregroundStyle(.secondary)
            }
            Text("The name shown above replies (empty: the wake word) and the word that gets her attention, as in \"Hey \(config.wakeWord.isEmpty ? "Claude" : config.wakeWord)\". Use your own agent's name. The wake word is used when Listen is set to \"Wake word or button\", and for the follow-up filters below.")
                .font(.caption)
                .foregroundStyle(.secondary)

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

    // MARK: - Background voices

    private func strictnessLabel(_ v: Double) -> String {
        v < 0.05 ? "Off" : v < 0.25 ? "Low" : v < 0.5 ? "Medium" : v < 0.75 ? "High" : "Strict"
    }

    private var backgroundVoicesSection: some View {
        let auto = config.listening.autoTune
        let learned = listeningStore.profile
        return Section {
            Toggle(isOn: $config.listening.autoTune) {
                HStack(spacing: 14) {
                    settingIcon("sparkles", color: .teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Learn from use")
                        Text("Adjusts the values below from how loud you are, how busy the room is, and when she answers something that wasn't for her. Off: your values are used exactly as set.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    settingIcon("person.wave.2", color: .teal)
                    Text("Distant voices")
                    Spacer()
                    Text(auto ? "Auto: \(strictnessLabel(learned.strictness))" : strictnessLabel(config.listening.strictness))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Slider(value: auto ? .constant(learned.strictness) : $config.listening.strictness, in: 0...1, step: 0.05)
                    .tint(accentColor)
                    .disabled(auto)
                Text("Speech noticeably quieter than your own voice (a TV, people across the room) isn't sent. Applies to follow-ups and \"Always\" listening, never right after \"Hey \(config.wakeWord)\" or a button press.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    settingIcon("timer", color: .teal)
                    Text("Follow-up window")
                    Spacer()
                    Text(auto ? "Auto: \(Int(learned.followUpWindow)) s" : "\(Int(config.listening.followUpWindow)) s")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                Slider(value: auto ? .constant(learned.followUpWindow) : $config.listening.followUpWindow, in: 8...40, step: 1)
                    .tint(accentColor)
                    .disabled(auto)
                Text("How long after a reply you can answer without saying \"Hey \(config.wakeWord)\".")
                    .font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 14) {
                    settingIcon("bubble.left.and.exclamationmark.bubble.right", color: .teal)
                    Picker("Let her stay silent", selection: $config.listening.modelCheck) {
                        Text("Off").tag("off")
                        Text("Auto").tag("auto")
                        Text("Always").tag("always")
                    }
                }
                Text("When speech arrives without the wake word, she is told it may be background talk and answers nothing if it clearly wasn't for her. Auto: only in a busy room or after a mistake. Note: the words are still sent to the assistant to decide.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    settingIcon("waveform.badge.mic", color: .teal)
                    Text("Voice Isolation")
                    Spacer()
                    Text(micModeName).font(.subheadline).foregroundStyle(.secondary)
                }
                Button("Choose microphone mode") { MicMode.showPicker() }
                Text("iOS can filter out everything except the speaker's voice. It works best here: pick Voice Isolation while the app is listening.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                let mics = learned.levels.sorted { $0.key < $1.key }.map { "\($0.key) \(String(format: "%.3f", $0.value.mean)) (\($0.value.count))" }.joined(separator: ", ")
                Text("Learned so far").font(.subheadline.weight(.semibold))
                Text("Your voice level: \(mics.isEmpty ? "not enough yet" : mics)\nNot for her: \(learned.falseTriggers) · Ignored by mistake: \(learned.misses) · Follow-ups answered: \(learned.answeredFollowUps)")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Reset learning", role: .destructive) { listeningStore.reset() }
            }
        } header: {
            Label("Background Voices", systemImage: "person.2.wave.2")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            micModeName = MicMode.activeName
        }
    }

    // MARK: - Ambient mode

    @ObservedObject private var ambientEngine = AmbientEngine.shared
    @State private var ambientNote: String?
    @State private var ambientBusy = false
    @State private var staged: [ClaudeBridge.StagedItem]?
    @State private var stagedNote: String?

    private func loadStaged() {
        Task { @MainActor in
            staged = await ambientEngine.fetchStaged?()
            stagedNote = staged == nil ? "Couldn't reach your Mac." : nil
        }
    }

    private func decide(_ item: ClaudeBridge.StagedItem, promote: Bool) {
        Task { @MainActor in
            stagedNote = await ambientEngine.decideStaged?(item.id, promote)
            staged?.removeAll { $0.id == item.id }
            loadStaged()
        }
    }

    private var ambientSwitch: Binding<Bool> {
        Binding(get: { config.ambient.enabled }, set: { on in
            config.ambient.enabled = on
            config.ambient.manualUntil = on && config.ambient.autoOffMinutes > 0 ? Date().addingTimeInterval(Double(config.ambient.autoOffMinutes) * 60) : nil
        })
    }

    private func runAmbient(_ work: @escaping () async -> String) {
        guard !ambientBusy else { return }
        ambientBusy = true
        ambientNote = nil
        Task { @MainActor in
            ambientNote = await work()
            ambientBusy = false
        }
    }

    private var ambientSection: some View {
        Section {
            Toggle(isOn: ambientSwitch) {
                HStack(spacing: 14) {
                    settingIcon("eye", color: .purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ambient mode")
                        Text(ambientEngine.isActive ? "On: \(ambientEngine.reason)" : (ambientEngine.reason.hasPrefix("paused") ? ambientEngine.reason.capitalized : "Off"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text("While it is on, the glasses look around every so often and send a picture to the assistant only when the scene changed. The assistant stays silent unless something matters. Say \"turn on ambient mode\" or \"turn off ambient mode\".")
                .font(.caption).foregroundStyle(.secondary)

            Toggle(isOn: $config.ambient.look) {
                VStack(alignment: .leading, spacing: 2) { Text("Look"); Text("Pictures from the glasses").font(.caption).foregroundStyle(.secondary) }
            }
            Toggle(isOn: $config.ambient.listen) {
                VStack(alignment: .leading, spacing: 2) { Text("Listen"); Text("Short notes from what you say").font(.caption).foregroundStyle(.secondary) }
            }
            if config.ambient.listen {
                Picker("Check what I said every", selection: $config.ambient.listenEveryMinutes) {
                    ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                Text("Only your voice is kept (judged by how loud and close it is, so say \"Hey \(config.wakeWord.isEmpty ? "Claude" : config.wakeWord)\" a few times first so it learns your level). What you say is turned into text on this phone and thrown away after a few minutes; only a handful of short lines (decisions, to-dos, facts) are sent to a separate staging vault on your Mac. Nothing reaches your real vault until it is checked.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Look every", selection: $config.ambient.intervalSeconds) {
                ForEach([15, 30, 60, 120, 300], id: \.self) { Text($0 < 60 ? "\($0) seconds" : "\($0 / 60) minute\($0 == 60 ? "" : "s")").tag($0) }
            }
            Picker("Sensitivity", selection: $config.ambient.sensitivity) {
                Text("Low: big changes only").tag("low")
                Text("Normal").tag("normal")
                Text("High: small changes too").tag("high")
            }
            Stepper("At most \(config.ambient.maxPerHour) pictures an hour", value: $config.ambient.maxPerHour, in: 1...60)
            Picker("Switch off by itself after", selection: $config.ambient.autoOffMinutes) {
                Text("Never").tag(0)
                ForEach([60, 120, 240, 480], id: \.self) { Text("\($0 / 60) hour\($0 == 60 ? "" : "s")").tag($0) }
            }
            Toggle("Say it when ambient mode turns on or off", isOn: $config.ambient.announce)

            if config.ambient.places.isEmpty {
                Text("No places yet. Say \"add my current location to auto ambient\", or \"add my home to auto ambient\".")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach($config.ambient.places) { $place in
                HStack(spacing: 12) {
                    Image(systemName: place.isBlock ? "eye.slash" : "location.circle.fill")
                        .foregroundStyle(place.isBlock ? Color.red : Color.purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(place.name)
                        Text("\(place.isBlock ? "Never runs here" : "Turns on by itself") · \(Int(place.radius)) m · \(place.source)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !place.isBlock {
                        Toggle("Brief", isOn: $place.brief).labelsHidden().accessibilityLabel("Brief me when I arrive at \(place.name)")
                        Text("Brief").font(.caption2).foregroundStyle(.secondary)
                    }
                    Button {
                        config.ambient.places.removeAll { $0.id == place.id }
                    } label: { Image(systemName: "trash").foregroundStyle(.secondary) }
                        .buttonStyle(.borderless)
                }
            }
            Button {
                runAmbient {
                    switch await ambientEngine.addCurrentLocation(name: nil, block: false, source: "settings") {
                    case .added(let p): return "Added \(p.name)."
                    case .exists(let p): return "\(p.name) already covers this spot."
                    case .failed(let m): return m
                    }
                }
            } label: { Label("Turn on by itself at my current location", systemImage: "location.fill") }
            Button {
                runAmbient {
                    switch await ambientEngine.addCurrentLocation(name: nil, block: true, source: "settings") {
                    case .added(let p): return "Added \(p.name). Ambient mode will never run here."
                    case .exists(let p): return "\(p.name) already covers this spot."
                    case .failed(let m): return m
                    }
                }
            } label: { Label("Never run at my current location", systemImage: "eye.slash") }
            Button {
                runAmbient { await ambientEngine.fetchHome?() ?? "Not connected to your Mac." }
            } label: { Label("Add my home from Contacts on the Mac", systemImage: "house") }
            if ambientBusy { ProgressView() }
            if let note = ambientNote { Text(note).font(.caption).foregroundStyle(.secondary) }
            if !config.ambient.places.isEmpty, ambientEngine.authorization != .authorizedAlways {
                Button("Allow Location \"Always\" so places work with the app closed") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .font(.caption)
            }
            Toggle("Daily reminder to review the inbox", isOn: $config.ambient.reviewReminder)
            if config.ambient.reviewReminder {
                Picker("Remind me at", selection: $config.ambient.reviewHour) {
                    ForEach(0..<24, id: \.self) { h in Text(Calendar.current.date(from: DateComponents(hour: h)).map { $0.formatted(date: .omitted, time: .shortened) } ?? "\(h):00").tag(h) }
                }
            }
            Button { loadStaged() } label: {
                Label(staged.map { "Ambient inbox (\($0.count) waiting)" } ?? "Open ambient inbox", systemImage: "tray")
            }
            if let note = stagedNote { Text(note).font(.caption).foregroundStyle(.secondary) }
            ForEach(staged ?? []) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.text)
                    Text("\(item.kind) · \(item.source)\(item.place.map { " · \($0)" } ?? "") · \(Int(item.confidence * 100))%\(item.sensitive ? " · personal" : "") · expires \(item.expires.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button(item.kind == "todo" ? "Make a reminder" : "Save to vault") { decide(item, promote: true) }.buttonStyle(.borderedProminent).controlSize(.small)
                        Button("Dismiss") { decide(item, promote: false) }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            Text("Pictures go to your Mac only while it is on, are deleted when you turn it off, and are never sent while you are talking to the assistant or in a meeting. Your location stays on this phone. Tell people nearby if you use it around them; laws about recording differ by place.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Label("Ambient mode", systemImage: "eye")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
    }

    // MARK: - Notes

    private var notesSection: some View {
        Section {
            HStack(spacing: 14) {
                settingIcon("note.text", color: .orange)
                Text("Quick note word")
                Spacer()
                TextField("note", text: $config.notes.noteWord)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.secondary)
            }
            Text("Say \"Hey \(config.wakeWord.isEmpty ? "Claude" : config.wakeWord), \(config.notes.noteWord.isEmpty ? "note" : config.notes.noteWord): call the plumber\" and it is saved straight to your notes, no assistant needed. \"Start meeting notes\" and \"stop notes\" work the same way, and so does the Start Meeting Notes item in the + menu.")
                .font(.caption).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 14) {
                    settingIcon("folder", color: .orange)
                    Text("Notes folder on your Mac")
                }
                Text(notesFolder.isEmpty ? "Connect to your Mac to see it." : notesFolder)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                TextField("Use a different folder, e.g. /Users/you/Notes", text: $notesFolderDraft)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.callout)
                Button("Use this folder") {
                    let draft = notesFolderDraft.trimmingCharacters(in: .whitespaces)
                    guard !draft.isEmpty else { return }
                    Task {
                        notesFolderMessage = await bridge.setNotesFolder(draft)
                        if notesFolderMessage == nil { notesFolder = draft; notesFolderDraft = ""; notesFolderMessage = "Saved." }
                    }
                }
                .disabled(notesFolderDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                if let m = notesFolderMessage { Text(m).font(.caption).foregroundStyle(m == "Saved." ? .green : .red) }
                Text("Plain Markdown files: a quick-notes file per day (Inbox) and one note per meeting (Meetings). Works as an Obsidian vault or inbox, and needs no Obsidian. It must be inside your home folder.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Toggle(isOn: $config.notes.announce) {
                HStack(spacing: 14) {
                    settingIcon("speaker.wave.2", color: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Say it out loud when notes start")
                        Text("A tone and the red Notes chip always show. This also speaks \"I'm taking meeting notes\", for in-person meetings where people nearby should know.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Toggle(isOn: $config.notes.keepTranscript) {
                HStack(spacing: 14) {
                    settingIcon("text.alignleft", color: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep the transcript with the note")
                        Text("Off: only the summary is saved. Audio is never saved either way. Words are turned into text on this iPhone and the sound is dropped.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Toggle(isOn: $config.notes.offerBeforeMeetings) {
                HStack(spacing: 14) {
                    settingIcon("calendar", color: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Offer notes before meetings")
                        Text("Reads your calendar on this iPhone only and asks \"Take notes for ...?\" just before a meeting with others or a call link starts.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if calendarDenied {
                Text("Calendar access is off. Allow it in iPhone Settings → Agent Vision → Calendars.")
                    .font(.caption).foregroundStyle(.red)
            }
            HStack(spacing: 14) {
                settingIcon("play.circle", color: .orange)
                Picker("Start by itself", selection: $config.notes.autoStart) {
                    Text("Never").tag("off")
                    Text("Meetings with a call link").tag("video")
                    Text("Every meeting with others").tag("all")
                }
            }
            Text("Starting by itself still plays the tone and shows the banner and chip. It needs the app open, or already listening, because iOS won't let an app start the microphone from the background.")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                Text("Never take notes when the title has")
                TextField("private, confidential, HR", text: $config.notes.skipWords, axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $config.notes.callNotes) {
                    HStack(spacing: 14) {
                        settingIcon("phone.arrow.down.left", color: .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Notes after a call")
                            Text("When a work call ends, she asks what to note and writes down what you say. iOS never lets an app hear a call, so this is your spoken note after it, not a recording of the call. A short tone and a spoken prompt always come first, and staying quiet skips it.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if config.notes.callNotes {
                    Picker("Which calls", selection: $config.notes.callDirections) {
                        Text("Incoming calls").tag("incoming")
                        Text("Incoming and outgoing").tag("both")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $config.notes.workHoursOnly) {
                    HStack(spacing: 14) {
                        settingIcon("briefcase", color: .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Only during work hours")
                            Text("Calls and meetings that start notes by themselves are limited to these times. Off: any time.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if config.notes.workHoursOnly {
                    HStack(spacing: 6) {
                        ForEach([(2, "M"), (3, "T"), (4, "W"), (5, "T"), (6, "F"), (7, "S"), (1, "S")], id: \.0) { day, letter in
                            let on = config.notes.workDays.contains(day)
                            Button {
                                if on { config.notes.workDays.removeAll { $0 == day } } else { config.notes.workDays.append(day) }
                            } label: {
                                Text(letter).scaledFont(13, weight: .semibold)
                                    .frame(width: 34, height: 34)
                                    .background(on ? accentColor.opacity(0.85) : Color.white.opacity(0.1), in: Circle())
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    DatePicker("From", selection: minutesBinding($config.notes.workStart), displayedComponents: .hourAndMinute)
                    DatePicker("Until", selection: minutesBinding($config.notes.workEnd), displayedComponents: .hourAndMinute)
                }
            }

            // Apple apps and the vault
            VStack(alignment: .leading, spacing: 10) {
                Text("Apple apps").font(.subheadline.weight(.semibold))
                Toggle(isOn: $config.notes.voiceCapture) {
                    HStack(spacing: 14) {
                        settingIcon("checklist", color: .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Voice reminders and calendar events")
                            Text("\"Hey \(config.wakeWord.isEmpty ? "Claude" : config.wakeWord), remind me to call Bob tomorrow at 3\" goes into Reminders. \"Add to my calendar lunch with Dana Friday at noon\" goes into Calendar. They sync by iCloud, and Siri finds them there. Needs a day in the sentence for calendar events. iOS asks for access the first time.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle(isOn: $config.notes.remindersFromMeetings) {
                    HStack(spacing: 14) {
                        settingIcon("list.bullet.rectangle", color: .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Action items to Reminders")
                            Text("Each action item from a meeting becomes a reminder in a list called Vision Agent - Claude (named after the assistant), noting which meeting it came from.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle(isOn: $config.notes.dailyNote) {
                    HStack(spacing: 14) {
                        settingIcon("calendar.day.timeline.left", color: .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Daily note in the vault")
                            Text("Writes today's agenda and reminders into Daily/<date>.md on your Mac, with links to the notes and meetings you captured that day, so her memory knows your day. Meetings with a skip word in the title appear as \"Private meeting\".")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle(isOn: $config.notes.appleNotesCopy) {
                    HStack(spacing: 14) {
                        settingIcon("note.text.badge.plus", color: .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Copy meeting notes to Apple Notes")
                            Text("The Mac puts each finished meeting note in an iCloud Notes folder called Vision Agent - Claude (named after the assistant), which syncs to your devices. It needs Notes to be turned on for iCloud. The first time, macOS asks whether to allow it to control Notes: answer on the Mac.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Text("Summaries are written by Apple's on-device model. If this iPhone can't, the transcript is kept instead so nothing is lost. Card numbers, ID numbers, keys and spoken passwords are removed before anything is saved. Laws about recording conversations differ by place: tell people when you take notes.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Label("Notes", systemImage: "note.text")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
        .task { await loadNotesFolder() }
        .onChange(of: config.notes) { _, new in
            MeetingScheduler.shared.configure(new)
            if new.remindersFromMeetings { Task { _ = await AppleSync.shared.remindersAccess() } }
            if new.dailyNote { Task { _ = await AppleSync.shared.calendarAccess(); _ = await AppleSync.shared.remindersAccess() } }
            if new.offerBeforeMeetings || new.autoStart != "off" {
                Task {
                    calendarDenied = !(await MeetingScheduler.shared.requestAccess())
                    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .timeSensitive])
                }
            }
        }
    }

    /// A time of day stored as minutes after midnight.
    private func minutesBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
            set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0) }
        )
    }

    private func loadNotesFolder() async {
        notesFolder = await bridge.notesFolder() ?? ""
    }

    // MARK: - Watch, Siri and phone actions

    private var phoneSection: some View {
        Section {
            HStack(spacing: 14) {
                settingIcon("applewatch", color: .mint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(WatchLink.shared.isPaired ? "Apple Watch app installed" : "Apple Watch app not installed")
                    Text("Permission requests from Claude show on the watch with Approve and Deny. You can also answer by voice on the glasses, or from the notification.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $config.allowPhoneActions) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let the assistant act on this phone")
                    Text("When you ask it to, it can send you a notification, add a reminder or calendar event, or save a note. Off by default.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: config.allowPhoneActions) { _, on in
                if on { Task { _ = await AppleSync.shared.remindersAccess(); _ = await AppleSync.shared.calendarAccess() } }
            }

            Toggle(isOn: $config.spotlightNotes) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show note titles in Spotlight")
                    Text("Titles only, nothing from inside your notes. Tapping one asks the assistant about it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: config.spotlightNotes) { _, on in Task { await NoteSpotlight.refresh(enabled: on) } }

            VStack(alignment: .leading, spacing: 4) {
                Text("Siri, Shortcuts and controls").font(.subheadline.weight(.medium))
                Text("Add Listen or Meeting notes to Control Center, the Lock Screen or the Action Button. Add \"Stay quiet\" to a Focus. Send photos, links and files from any app with the share sheet's \"Send to \(config.assistantName)\".")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Label("Watch, Siri & phone", systemImage: "applewatch")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
    }

    // MARK: - Memory bank

    private var memoryReady: Bool { memory["initialized"] as? Bool == true }

    private var memorySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 14) {
                    settingIcon("brain.head.profile", color: .pink)
                    Text(memoryReady ? "Memory bank is ready" : "No memory bank yet")
                }
                if memoryReady {
                    Text("\(memory["files"] as? Int ?? 0) notes in \(memory["dir"] as? String ?? "")")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    Text("A folder of plain Markdown notes your assistants can read, with a place for people, projects and facts. Works with Obsidian but doesn't need it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $memoryGrant) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let the assistants use it")
                    Text("Claude may read the folder and add lines to Shared Memory; ChatGPT and Gemini load the index. Changes your Claude session's read rules on the Mac. Off: only the notes are created.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Button {
                confirmMemory = true
            } label: {
                HStack {
                    Image(systemName: memoryReady ? "arrow.triangle.2.circlepath" : "square.and.arrow.down")
                    Text(memoryReady ? "Add missing starter notes" : "Create memory bank")
                    if memoryBusy { Spacer(); ProgressView() }
                }
            }
            .disabled(memoryBusy)
            .confirmationDialog("Create the memory bank in your notes folder?", isPresented: $confirmMemory, titleVisibility: .visible) {
                Button("Create") { Task { await createMemoryBank() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The Mac copies starter notes into \(notesFolder.isEmpty ? "the notes folder" : notesFolder). Existing files are never overwritten." + (memoryGrant ? " The assistants are allowed to read it." : ""))
            }
            if let m = memoryMessage { Text(m).font(.caption).foregroundStyle(.secondary) }

            Toggle(isOn: Binding(get: { memory["schedule"] as? Bool == true }, set: { on in Task { await setMemorySchedule(on) } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nightly cleanup")
                    Text("At 3:30 each night the Mac moves old days and quick notes into Archive, moves repeated lines out of Shared Memory, and refreshes the Recent links in MEMORY.md. Nothing is ever deleted. Needs a Mac (launchd).")
                        .font(.caption).foregroundStyle(.secondary)
                    if let last = memory["lastRun"] as? String, !last.isEmpty {
                        Text("Last run \(last.prefix(16).replacingOccurrences(of: "T", with: " "))").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(!memoryReady)
        } header: {
            Label("Memory Bank", systemImage: "brain.head.profile")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        }
        .task { await loadMemory() }
    }

    private func loadMemory() async {
        let (code, body) = await bridge.call("GET", "memory/status")
        if code == 200 { memory = body }
    }

    private func createMemoryBank() async {
        memoryBusy = true
        defer { memoryBusy = false }
        let (code, body) = await bridge.call("POST", "memory/init", body: ["grantAssistants": memoryGrant])
        if code == 200 {
            let n = (body["created"] as? [Any])?.count ?? 0
            memoryMessage = n == 0 ? "Everything was already there." : "Created \(n) starter file\(n == 1 ? "" : "s")."
        } else {
            memoryMessage = body["error"] as? String ?? "Could not create it."
        }
        await loadMemory()
    }

    private func setMemorySchedule(_ on: Bool) async {
        let (code, body) = await bridge.call("POST", "memory/schedule", body: ["enabled": on])
        memoryMessage = code == 200 ? (body["message"] as? String) : (body["error"] as? String ?? "Could not change the schedule.")
        await loadMemory()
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
                .scaledFont(14, weight: .medium)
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
                                    .scaledFont(16, weight: .medium)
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
                                            .scaledFont(12, weight: .bold)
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
                                .scaledFont(20, weight: .medium)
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
                                .scaledFont(28)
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
                .scaledFont(5)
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
