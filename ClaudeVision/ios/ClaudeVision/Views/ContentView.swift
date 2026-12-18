import SwiftUI
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

// MARK: - Anthropic Accent Color

extension Color {
    static let anthropicOrange = Color(red: 232/255, green: 123/255, blue: 53/255)
}

// MARK: - ContentView

struct ContentView: View {
    @StateObject private var viewModel = SessionViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var textInput = ""
    @State private var hasRequestedPermissions = false
    @State private var isTextFieldFocused = false
    // Attachments (the + button)
    @State private var pending: [ChatAttachment] = []
    @State private var showCamera = false
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var attachError: String?
    @State private var showStatusDetail = false
    @ObservedObject private var meeting = MeetingNotes.shared
    @ObservedObject private var ambient = AmbientEngine.shared
    @ObservedObject private var scheduler = MeetingScheduler.shared

    var body: some View {
        ZStack {
            // -- Camera Preview (edge-to-edge) --
            cameraLayer
                .ignoresSafeArea()

            // -- Gradients that keep text readable over a live camera picture (not needed on the plain backdrop) --
            if viewModel.activeFrameSource == .iPhone || viewModel.rayBanFrame != nil {
                // -- Subtle bottom gradient (replaces heavy overlay) --
                VStack {
                    Spacer()
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.6), .black.opacity(0.85)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: UIScreen.main.bounds.height * 0.55)
                }
                .ignoresSafeArea()

                // -- Top gradient for status bar legibility --
                VStack {
                    LinearGradient(
                        colors: [.black.opacity(0.5), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 140)
                    Spacer()
                }
                .ignoresSafeArea()
            }

            // -- Content Layer: the messages fill the screen and scroll behind the glass cards --
            threadWithBars

            // -- Glow along the bottom edge, drawn over the blur: the mic is live and listening --
            VStack {
                Spacer()
                ListeningGlow(intensity: (viewModel.state == .listening || meeting.isActive) ? 1 : (viewModel.state == .standby ? 0.4 : 0),
                              level: { Self.micLevel(viewModel.speechManager) })
            }
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems,
                      maxSelectionCount: AttachmentMaker.maxCount, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let made = AttachmentMaker.photo(data: data) { addPending(made) }
                }
                photoItems = []
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                do { addPending(try AttachmentMaker.file(at: url)) }
                catch { attachError = error.localizedDescription }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                if let made = AttachmentMaker.photo(image, name: "Photo.jpg") { addPending(made) }
            }
            .ignoresSafeArea()
        }
        .alert("Can't attach that", isPresented: Binding(get: { attachError != nil }, set: { if !$0 { attachError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(attachError ?? "") }
        .sheet(isPresented: $showSettings) {
            SettingsView(
                config: $viewModel.config,
                activeFrameSource: $viewModel.activeFrameSource,
                isConnected: viewModel.isConnected,
                frameSourceStatus: viewModel.frameSourceStatus,
                rayBanManager: viewModel.rayBanManager,
                bridge: viewModel.bridge,
                modeManager: viewModel.modeManager,
                onConnect: { Task { await viewModel.connect() } },
                onConnectGlasses: { Task { await viewModel.connectGlasses() } }
            )
        }
        .onTapGesture {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .animation(.easeInOut(duration: 0.25), value: viewModel.transcript.count)
        .animation(.easeInOut(duration: 0.2), value: viewModel.state)
        .animation(.easeInOut(duration: 0.2), value: viewModel.errorMessage != nil)
        .animation(.easeInOut(duration: 0.25), value: viewModel.codeToastMessage != nil)
        .onChange(of: scenePhase) { _, phase in
            print("[App] scenePhase: \(phase)")
            if phase == .active { viewModel.appBecameActive() }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .task {
            guard !hasRequestedPermissions else { return }
            hasRequestedPermissions = true
            let authorized = await viewModel.speechManager.requestAuthorization()
            if authorized {
                await viewModel.connect()
            }
        }
    }

    private func notesOfferBanner(_ offer: MeetingScheduler.Offer) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "note.text").scaledFont(18).foregroundStyle(Color.anthropicOrange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Take notes for \"\(offer.title)\"?").scaledFont(14, weight: .semibold).foregroundStyle(Color.ink).lineLimit(2)
                Text("Written on this iPhone. The audio isn't kept.").scaledFont(11).foregroundStyle(Color.ink.opacity(0.65))
            }
            Spacer(minLength: 4)
            Button("Not now") { scheduler.dismiss() }
                .scaledFont(13).foregroundStyle(Color.ink.opacity(0.7))
            Button("Start") { triggerHaptic(.medium); scheduler.accept(offer) }
                .scaledFont(13, weight: .semibold).foregroundStyle(Color.anthropicOrange)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .liquidGlass(RoundedRectangle(cornerRadius: 18, style: .continuous), tint: Color.anthropicOrange.opacity(0.18))
    }

    /// Microphone loudness for the glow. In the simulator (no real mic) a test setting can fake a voice.
    private static func micLevel(_ speech: SpeechManager) -> Float {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["VC_FAKE_LEVEL"] == "1" {
            let t = Date().timeIntervalSinceReferenceDate
            return Float(max(0, sin(t * 3.1) * 0.5 + sin(t * 7.3) * 0.3 + 0.1)) * 0.14
        }
        #endif
        return speech.currentLevel()
    }

    // MARK: - Layout: one continuous thread

    /// The messages fill the screen. The controls float over the top and bottom, and the messages blur and fade
    /// behind them. On iOS 26 the system draws that blur (it matches the background and follows the user's
    /// Liquid Glass setting); older iOS gets a plain blur with no tint.
    @ViewBuilder
    private var threadWithBars: some View {
        if #available(iOS 26.0, *) {
            transcriptArea
                .scrollEdgeEffectStyle(.soft, for: .all)
                .safeAreaBar(edge: .top, spacing: 0) { topContent }
                .safeAreaBar(edge: .bottom, spacing: 0) { bottomContent }
        } else {
            transcriptArea
                .safeAreaInset(edge: .top, spacing: 0) {
                    topContent.background(alignment: .top) { edgeBlur(top: true).padding(.bottom, -26).ignoresSafeArea(edges: .top) }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    bottomContent.background(alignment: .bottom) { edgeBlur(top: false).padding(.top, -26).ignoresSafeArea(edges: .bottom) }
                }
        }
    }

    /// The conversation, edge to edge. The cards above and below are safe-area insets, so the messages
    /// scroll underneath them and show through the glass.
    @ViewBuilder
    private var transcriptArea: some View {
        TranscriptView(messages: viewModel.transcript, assistantName: viewModel.speakerName,
                       canLoadEarlier: viewModel.hasMoreHistory && viewModel.isConnected,
                       isLoadingEarlier: viewModel.isLoadingHistory,
                       onLoadEarlier: { Task { await viewModel.loadEarlierMessages() } },
                       status: threadStatus,
                       onReply: { triggerHaptic(.medium); viewModel.setReply($0) })
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// What the agent is doing, as a bubble at the end of the thread. Waiting for the wake word shows nothing.
    private var threadStatus: ThreadStatus? {
        if meeting.isActive || meeting.isSaving { return nil }   // the red Notes chip says it
        switch viewModel.state {
        case .listening: return ThreadStatus(kind: .listening, text: viewModel.currentTranscription)
        case .thinking: return ThreadStatus(kind: .thinking, text: viewModel.currentStepTitle ?? "")
        case .speaking: return ThreadStatus(kind: .speaking)
        default: return nil
        }
    }

    /// Fallback for iOS before 26: a blur of what is behind, strongest at the screen edge and fading to nothing, no tint.
    private func edgeBlur(top: Bool) -> some View {
        Rectangle().fill(.ultraThinMaterial)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.7), .init(color: .clear, location: 1)],
                                 startPoint: top ? .top : .bottom, endPoint: top ? .bottom : .top))
            .allowsHitTesting(false)
    }

    /// Status, glasses and settings, floating on the background.
    private var topContent: some View {
        VStack(spacing: 8) {
            topBar
            if let offer = scheduler.offer {
                notesOfferBanner(offer)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 28)
    }

    /// Live text, banners, attachments, the message field and the mic, floating on the background.
    private var bottomContent: some View {
        VStack(spacing: 0) {
            ApprovalBar(center: ApprovalCenter.shared)
            if let toastMessage = viewModel.codeToastMessage, let detectedCode = viewModel.codeToastDetectedCode {
                codeToastBanner(message: toastMessage, code: detectedCode)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let error = viewModel.errorMessage {
                errorBanner(error)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let target = viewModel.replyTarget {
                ReplyChip(message: target, speaker: viewModel.speakerName) { viewModel.setReply(nil) }
                    .padding(.bottom, 4)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if !pending.isEmpty {
                AttachmentTray(items: $pending)
                    .padding(.bottom, 4)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            textInputBar
            bottomControls
                .padding(.top, 2)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    // MARK: - Camera Layer

    @ViewBuilder
    private var cameraLayer: some View {
        if viewModel.activeFrameSource == .iPhone {
            CameraPreviewView(session: viewModel.cameraManager.captureSession)
        } else {
            ZStack {
                RayBanVideoView(rayBanManager: viewModel.rayBanManager)

                if viewModel.rayBanFrame == nil {
                    AmbientBackdrop()
                    // The glasses status now lives in the header at the top (like a chat avatar).
                    if viewModel.frameSourceStatus.isConnected && viewModel.glassesCameraOn {
                        VStack(spacing: 10) {
                            ProgressView().tint(.anthropicOrange).scaleEffect(1.1)
                            Text("Receiving stream...")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Send

    private var canSend: Bool {
        !textInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pending.isEmpty
    }

    private func addPending(_ item: ChatAttachment) {
        guard pending.count < AttachmentMaker.maxCount else {
            attachError = "You can attach up to \(AttachmentMaker.maxCount) files at a time."
            return
        }
        withAnimation(.easeInOut(duration: 0.15)) { pending.append(item) }
    }

    private func sendTextInput() {
        guard canSend else { return }
        // A request is already being answered: keep the attachments instead of dropping them.
        if viewModel.isProcessing && !pending.isEmpty { return }
        let text = textInput
        let files = pending
        textInput = ""
        withAnimation(.easeInOut(duration: 0.15)) { pending = [] }
        triggerHaptic(.light)
        Task { await viewModel.sendText(text, attachments: files) }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        GlassGroup(spacing: 10) {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    statusRow
                    settingsButton
                }
                if showStatusDetail { statusDetail }
                chatHeader
            }
        }
    }

    private var settingsButton: some View {
        Button {
            triggerHaptic(.light)
            showSettings = true
        } label: {
            Image(systemName: "gearshape.fill")
                .scaledFont(15, weight: .medium)
                .foregroundStyle(Color.ink.opacity(0.85))
                .frame(width: 40, height: 40)
                .liquidGlass(Circle(), interactive: true)
        }
        .buttonStyle(.plain)
    }

    /// Quick switch between providers and depth, shown once the Mac says what it has.
    /// Who answers and how hard they think: shown under the attachment items in the + menu.
    @ViewBuilder
    private var assistantMenuItems: some View {
        if !viewModel.brains.isEmpty {
            Divider()
            Section("Assistant") {
                ForEach(viewModel.brains) { brain in
                    Button {
                        triggerHaptic(.light)
                        viewModel.selectBrain(provider: brain.id)
                    } label: {
                        if brain.id == viewModel.config.brainProvider {
                            Label(brain.name, systemImage: "checkmark")
                        } else {
                            Text(brain.available ? brain.name : "\(brain.name) (\(brain.note))")
                        }
                    }
                    .disabled(!brain.available)
                }
            }
            Section("Depth") {
                ForEach(BrainTier.allCases) { tier in
                    Button {
                        triggerHaptic(.light)
                        viewModel.selectBrain(tier: tier.rawValue)
                    } label: {
                        if tier.rawValue == viewModel.config.brainTier {
                            Label(tier.label, systemImage: "checkmark")
                        } else {
                            Text(tier.label)
                        }
                    }
                }
            }
        }
    }

    /// Chat-style header: Ava's avatar (the synced glasses), her name and a status line, settings on the right.
    private var chatHeader: some View {
        HStack(spacing: 12) {
            // The status light is part of the glass content, so it draws on top of the glass.
            AdventurerGlassesIcon(color: .anthropicOrange)
                .frame(width: 30)
                .frame(width: 48, height: 48)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(viewModel.isConnected && viewModel.frameSourceStatus.isConnected ? Color.green : Color.red)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().stroke(.black, lineWidth: 2))
                }
                .liquidGlass(Circle(), tint: Color.black.opacity(0.25))

            Text(viewModel.speakerName)
                .scaledFont(17, weight: .semibold)
                .foregroundStyle(Color.ink)

            Spacer()
        }
    }

    /// Shown when you tap the status pill. The battery level is not repeated: the pill has it.
    private var statusDetailLines: [String] {
        var lines: [String] = []
        if viewModel.isConnected {
            lines.append("Mac: connected" + (viewModel.bridge.activeRoute == "away" ? " (away, over Tailscale)" : " (home network)"))
        } else {
            lines.append("Mac: not connected")
        }
        if viewModel.frameSourceStatus.isConnected {
            lines.append(viewModel.glassesCameraOn ? "Glasses camera on" : "Glasses connected · double-press to look")
        } else {
            lines.append(viewModel.frameSourceStatus.label)
        }
        return lines
    }

    private var statusDetail: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(statusDetailLines, id: \.self) { line in
                Text(line)
                    .scaledFont(13)
                    .foregroundStyle(Color.ink.opacity(0.85))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(RoundedRectangle(cornerRadius: 16, style: .continuous), tint: Color.black.opacity(0.2))
        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { showStatusDetail = false } }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private var statusRow: some View {
        HStack(spacing: 10) {
            // Connection indicator: tap for details (Mac connection, glasses, what the double press does)
            Button {
                triggerHaptic(.light)
                withAnimation(.easeInOut(duration: 0.2)) { showStatusDetail.toggle() }
            } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(viewModel.isConnected ? .green : .red)
                    .frame(width: 8, height: 8)
                    .shadow(color: viewModel.isConnected ? .green.opacity(0.5) : .red.opacity(0.5), radius: 4)

                Image(systemName: viewModel.connectionMode == .channel ? "bolt.fill" : "globe")
                    .scaledFont(11, weight: .medium)
                    .foregroundStyle(viewModel.isConnected ? .white : Color.ink.opacity(0.5))

                AdventurerGlassesIcon(color: frameSourceColor)
                    .frame(width: 24, height: 10)

                if let level = viewModel.glassesBattery {
                    HStack(spacing: 3) {
                        Image(systemName: batteryIcon(level: level, charging: viewModel.glassesCharging))
                            .scaledFont(11, weight: .medium)
                        Text("\(level)%")
                            .scaledFont(11, weight: .semibold, design: .rounded, digits: true)
                    }
                    .foregroundStyle(level <= 20 && !viewModel.glassesCharging ? .red : .white)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .liquidGlassCapsule(tint: viewModel.isConnected ? Color.green.opacity(0.18) : Color.red.opacity(0.22))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Connection status")
            .accessibilityHint("Shows details")

            if ambient.isActive || ambient.reason.hasPrefix("paused") {
                Button {
                    triggerHaptic(.light)
                    viewModel.config.ambient.enabled = false
                    viewModel.config.ambient.manualUntil = nil
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: ambient.isActive ? "eye.fill" : "eye.slash")
                            .scaledFont(11, weight: .semibold)
                        Text(ambient.isActive ? "Ambient" : "Paused")
                            .scaledFont(11, weight: .semibold, design: .rounded)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .liquidGlassCapsule(tint: (ambient.isActive ? Color.purple : Color.gray).opacity(0.3))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ambient.isActive ? "Ambient mode on, \(ambient.reason). Tap to turn the switch off." : "Ambient mode paused")
            }

            if meeting.isActive || meeting.isSaving {
                Button {
                    triggerHaptic(.medium)
                    if meeting.isActive { Task { await viewModel.stopMeetingNotes() } }
                } label: {
                    HStack(spacing: 6) {
                        if meeting.isSaving {
                            ProgressView().scaleEffect(0.7).tint(Color.ink)
                            Text("Writing notes").scaledFont(12, weight: .semibold, design: .rounded)
                        } else {
                            Circle().fill(.red).frame(width: 8, height: 8)
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                let secs = Int(context.date.timeIntervalSince(meeting.startedAt ?? context.date))
                                Text("Notes \(secs / 60):\(String(format: "%02d", secs % 60))")
                                    .scaledFont(12, weight: .semibold, design: .rounded, digits: true)
                            }
                            Image(systemName: "stop.fill").scaledFont(9)
                        }
                    }
                    .foregroundStyle(Color.ink)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .liquidGlassCapsule(tint: Color.red.opacity(0.28), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(meeting.isActive ? "Stop meeting notes" : "Writing notes")
            }

            Spacer()
        }
    }

    // MARK: - Live Transcription

    private var liveTranscriptionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform")
                .scaledFont(13, weight: .medium)
                .foregroundColor(Color.anthropicOrange)
                .symbolEffect(.variableColor.iterative, isActive: true)

            Text(viewModel.currentTranscription)
                .font(.subheadline)
                .foregroundStyle(Color.ink)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous), tint: Color.anthropicOrange.opacity(0.22))
    }

    // MARK: - QR/Barcode Toast

    private func codeToastBanner(message: String, code: DetectedCode) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "qrcode")
                .scaledFont(16, weight: .medium)
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 2) {
                Text(code.type.uppercased())
                    .scaledFont(10, weight: .bold, design: .monospaced)
                    .foregroundStyle(.green.opacity(0.8))
                Text(code.value)
                    .scaledFont(13, weight: .medium)
                    .foregroundStyle(Color.ink)
                    .lineLimit(2)
            }

            Spacer()

            // Copy button
            Button {
                triggerHaptic(.light)
                viewModel.copyCodeToClipboard(code)
            } label: {
                Image(systemName: "doc.on.doc")
                    .scaledFont(13, weight: .medium)
                    .foregroundStyle(Color.ink.opacity(0.7))
                    .frame(width: 30, height: 30)
                    .background(Color.ink.opacity(0.15), in: Circle())
            }

            // Send to Claude button
            Button {
                triggerHaptic(.medium)
                viewModel.sendCodeToChat(code)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .scaledFont(24)
                    .foregroundColor(.green)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .liquidGlass(RoundedRectangle(cornerRadius: 18, style: .continuous), tint: Color.green.opacity(0.22))
    }

    // MARK: - Error Banner

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .scaledFont(13)
                .foregroundStyle(Color.ink)

            Text(error)
                .font(.caption)
                .foregroundStyle(Color.ink)
                .lineLimit(2)

            Spacer()

            Button {
                viewModel.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .scaledFont(10, weight: .bold)
                    .foregroundStyle(Color.ink.opacity(0.7))
                    .frame(width: 22, height: 22)
                    .background(Color.ink.opacity(0.2), in: Circle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .liquidGlass(RoundedRectangle(cornerRadius: 18, style: .continuous), tint: Color.red.opacity(0.55))
    }

    // MARK: - Text Input Bar

    private var textInputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            attachButton
            composerField
        }
    }

    /// The + next to the field, like iMessage: camera, photo library or any file.
    private var attachButton: some View {
        Menu {
            if CameraPicker.isAvailable {
                Button { showCamera = true } label: { Label("Take Photo", systemImage: "camera") }
            }
            Button { showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
            Button { showFileImporter = true } label: { Label("Choose File", systemImage: "folder") }
            Divider()
            if meeting.isActive {
                Button(role: .destructive) { Task { await viewModel.stopMeetingNotes() } } label: { Label("Stop Meeting Notes", systemImage: "stop.circle") }
            } else {
                Button { viewModel.startMeetingNotes(title: nil, source: "menu") } label: { Label("Start Meeting Notes", systemImage: "note.text") }
            }
            assistantMenuItems
        } label: {
            Image(systemName: "plus")
                .scaledFont(18, weight: .semibold)
                .foregroundStyle(Color.ink)
                .frame(width: 38, height: 38)
                .liquidGlass(Circle(), interactive: true)
        }
        .accessibilityLabel("Attach")
    }

    private var composerField: some View {
        // iMessage field: 17 pt text, 38 pt tall, send button inset 4 pt inside the right end.
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message...", text: $textInput, axis: .vertical)
                .scaledFont(17)
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .foregroundStyle(Color.ink)
                .tint(.anthropicOrange)
                .onSubmit { sendTextInput() }
                .padding(.vertical, 8)

            if canSend {
                Button(action: sendTextInput) {
                    Image(systemName: "arrow.up.circle.fill")
                        .scaledFont(30)
                        .foregroundColor(Color.anthropicOrange)
                        .symbolRenderingMode(.hierarchical)
                }
                .padding(.bottom, 4)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, canSend ? 4 : 14)
        .liquidGlass(RoundedRectangle(cornerRadius: 19, style: .continuous), interactive: true)
        .animation(.easeInOut(duration: 0.15), value: canSend)
    }

    // MARK: - Bottom Controls

    private var bottomControls: some View {
        HStack(spacing: 0) {
            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)

            // Mic button (prominent center)
            Button {
                triggerHaptic(viewModel.state == .speaking ? .rigid : .medium)
                if viewModel.state == .speaking {
                    viewModel.interruptSpeaking()
                } else if viewModel.isConnected {
                    viewModel.toggleListening()
                } else {
                    Task { await viewModel.connect() }
                }
            } label: {
                ZStack {
                    // Outer pulse ring for listening state
                    if viewModel.state == .listening {
                        Circle()
                            .stroke(Color.red.opacity(0.3), lineWidth: 3)
                            .frame(width: 68, height: 68)
                            .scaleEffect(viewModel.state == .listening ? 1.15 : 1.0)
                            .opacity(viewModel.state == .listening ? 0 : 1)
                            .animation(
                                .easeOut(duration: 1.2).repeatForever(autoreverses: false),
                                value: viewModel.state
                            )
                    }

                    // Main button
                    Color.clear
                        .frame(width: 60, height: 60)
                        .liquidGlass(Circle(), tint: micButtonColor.opacity(0.75), interactive: true)
                        .shadow(color: micButtonColor.opacity(0.35), radius: 10, y: 3)

                    if viewModel.isProcessing {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.1)
                    } else {
                        Image(systemName: micButtonIcon)
                            .scaledFont(22, weight: .semibold)
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)

            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 4)
        .padding(.horizontal, 12)
    }

    // MARK: - Helpers

    private func batteryIcon(level: Int, charging: Bool) -> String {
        if charging { return "battery.100percent.bolt" }
        switch level {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    @ViewBuilder
    private var stateIcon: some View {
        switch viewModel.state {
        case .disconnected: Image(systemName: "wifi.slash")
        case .idle: Image(systemName: "checkmark")
        case .standby: Image(systemName: "ear")
        case .listening: Image(systemName: "waveform")
        case .thinking: Image(systemName: "brain")
        case .speaking: Image(systemName: "speaker.wave.2.fill")
        }
    }

    private var stateColor: Color {
        switch viewModel.state {
        case .disconnected: return .red
        case .idle: return .green
        case .standby: return .green
        case .listening: return .anthropicOrange
        case .thinking: return .yellow
        case .speaking: return .blue
        }
    }

    private var micButtonColor: Color {
        switch viewModel.state {
        case .listening: return .red
        case .thinking: return .anthropicOrange
        case .speaking: return .blue
        default: return viewModel.isConnected ? .anthropicOrange : .gray
        }
    }

    private var micButtonGradient: LinearGradient {
        let base = micButtonColor
        return LinearGradient(
            colors: [base, base.opacity(0.8)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var micButtonIcon: String {
        switch viewModel.state {
        case .listening: return "mic.fill"
        case .thinking: return "ellipsis"
        case .speaking: return "stop.fill"
        case .disconnected: return "wifi.slash"
        default: return "mic"
        }
    }

    private var frameSourceColor: Color {
        switch viewModel.frameSourceStatus {
        case .connected: return .green
        case .connecting: return .yellow
        case .error: return .red
        default: return Color.ink.opacity(0.5)
        }
    }

    private func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}

// MARK: - Camera Preview (iPhone AVCaptureSession)

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        uiView.previewLayer.session = session
    }

    class PreviewContainerView: UIView {
        let previewLayer = AVCaptureVideoPreviewLayer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            layer.addSublayer(previewLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            previewLayer.frame = bounds
        }
    }
}

// MARK: - Ray-Ban Video Feed (high-performance UIImageView renderer)

struct RayBanVideoView: UIViewRepresentable {
    let rayBanManager: RayBanManager

    func makeUIView(context: Context) -> RayBanVideoUIView {
        let view = RayBanVideoUIView()
        view.manager = rayBanManager
        return view
    }

    func updateUIView(_ uiView: RayBanVideoUIView, context: Context) {
        // Manager reference stays the same — frames push via observation
    }

    class RayBanVideoUIView: UIView {
        private let imageView = UIImageView()
        private var displayLink: CADisplayLink?
        weak var manager: RayBanManager? {
            didSet { startDisplayLink() }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            addSubview(imageView)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            imageView.frame = bounds
        }

        private func startDisplayLink() {
            displayLink?.invalidate()
            displayLink = CADisplayLink(target: self, selector: #selector(updateFrame))
            displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 30)
            displayLink?.add(to: .main, forMode: .common)
        }

        @objc private func updateFrame() {
            guard let manager else { return }
            // Read latestImage directly — UIKit image view swap is near-zero cost
            Task { @MainActor in
                if let image = manager.latestImage {
                    self.imageView.image = image
                }
            }
        }

        override func removeFromSuperview() {
            displayLink?.invalidate()
            displayLink = nil
            super.removeFromSuperview()
        }
    }
}
