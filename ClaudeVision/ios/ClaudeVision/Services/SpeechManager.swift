import Foundation
import Speech
import AVFoundation
import UIKit

// MARK: - ElevenLabs Voice Directory

struct ElevenLabsVoice: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let description: String
    let gender: String

    var icon: String {
        gender == "female" ? "person.crop.circle.fill" : "person.crop.circle"
    }

    static let allVoices: [ElevenLabsVoice] = [
        ElevenLabsVoice(id: "21m00Tcm4TlvDq8ikWAM", name: "Rachel", description: "Calm & warm", gender: "female"),
        ElevenLabsVoice(id: "29vD33N1CtxCmqQRPOHJ", name: "Drew", description: "Well-rounded", gender: "male"),
        ElevenLabsVoice(id: "2EiwWnXFnvU5JabPnv8n", name: "Clyde", description: "Deep & strong", gender: "male"),
        ElevenLabsVoice(id: "5Q0t7uMcjvnagumLfvZi", name: "Paul", description: "Ground news", gender: "male"),
        ElevenLabsVoice(id: "AZnzlk1XvdvUeBnXmlld", name: "Domi", description: "Assertive", gender: "female"),
        ElevenLabsVoice(id: "CYw3kZ02Hs0563khs1Fj", name: "Dave", description: "British conversational", gender: "male"),
        ElevenLabsVoice(id: "D38z5RcWu1voky8WS1ja", name: "Fin", description: "Irish", gender: "male"),
        ElevenLabsVoice(id: "EXAVITQu4vr4xnSDxMaL", name: "Sarah", description: "Soft & young", gender: "female"),
        ElevenLabsVoice(id: "ErXwobaYiN019PkySvjV", name: "Antoni", description: "Well-rounded", gender: "male"),
        ElevenLabsVoice(id: "MF3mGyEYCl7XYWbV9V6O", name: "Elli", description: "Young & emotional", gender: "female"),
    ]

    static func voice(for id: String) -> ElevenLabsVoice {
        allVoices.first { $0.id == id } ?? allVoices[0]
    }
}

// MARK: - ElevenLabs REST TTS Client (no package dependency)

class ElevenLabsTTSClient {
    private let apiKey: String
    private let session = URLSession.shared

    init(apiKey: String) {
        self.apiKey = apiKey
    }

    /// Synthesize with optimized latency settings
    func synthesize(text: String, voiceId: String) async throws -> Data {
        // Use streaming endpoint for lower time-to-first-byte
        let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceId)/stream")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.timeoutInterval = 15

        let body: [String: Any] = [
            "text": text,
            // Flash model — ~75% faster than multilingual_v2, still high quality
            "model_id": "eleven_flash_v2_5",
            "voice_settings": [
                "stability": 0.5,
                "similarity_boost": 0.75,
                "style": 0.0,
                "use_speaker_boost": true
            ],
            // Optimize for low latency
            "optimize_streaming_latency": 3
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            let errorBody = String(data: data, encoding: .utf8) ?? "unknown"
            throw NSError(domain: "ElevenLabs", code: statusCode,
                         userInfo: [NSLocalizedDescriptionKey: "ElevenLabs API error \(statusCode): \(errorBody)"])
        }

        return data
    }
}

// MARK: - Audio Player for MP3 data

class AudioDataPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioDataPlayer()
    private var player: AVAudioPlayer?
    private var completion: (() -> Void)?

    func play(data: Data, completion: @escaping () -> Void) {
        self.completion = completion

        do {
            let session = AVAudioSession.sharedInstance()
            // Keep the voice-chat session (glasses HFP) instead of
            // switching to .playback, which drops the glasses link.
            if session.category != .playAndRecord {
                try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
                try session.setActive(true)
            }

            player = try AVAudioPlayer(data: data)
            player?.delegate = self
            player?.play()
        } catch {
            print("[AudioPlayer] Error: \(error)")
            completion()
        }
    }

    func stop() {
        player?.stop()
        player = nil
        completion?()
        completion = nil
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.completion?()
            self.completion = nil
        }
    }
}

// MARK: - Speech Manager

@MainActor
class SpeechManager: NSObject, ObservableObject {
    // STT state
    @Published var transcribedText: String = ""
    @Published var isListening: Bool = false
    @Published var isSpeaking: Bool = false { didSet { if oldValue != isSpeaking { updateBargeGate() } } }

    // STT
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var audioEngine = AVAudioEngine()

    // TTS — ElevenLabs (direct REST, no package)
    private var elevenLabsClient: ElevenLabsTTSClient?
    private var elevenLabsVoiceId: String = "21m00Tcm4TlvDq8ikWAM" // Rachel default

    // TTS — a Home Assistant speech engine (e.g. a Fish Audio voice), streamed.
    // Takes priority over ElevenLabs when set. Token is read from the Keychain.
    private var haVoiceBaseURL: URL?
    private var haVoiceEngine: String = ""
    private let wavStream = WAVStreamPlayer()

    // Fallback TTS — Apple (if no ElevenLabs key)
    private let appleSynthesizer = AVSpeechSynthesizer()
    private var appleVoiceId: String = ""
    private var appleBackupVoiceId: String = ""
    /// Apple utterances queued or playing.
    private var appleActive = Set<ObjectIdentifier>()

    // BETA switches (Settings → Beta). Both off = the original behaviour.
    var betaOnDeviceSTT = false
    var betaQuickSend = false
    var betaSmartPause = false
    /// Interrupt-by-talking: voice detection while Ava speaks, only with a headset or glasses mic.
    var betaBargeIn = false { didSet { if oldValue != betaBargeIn { updateBargeGate() } } }
    /// Called when the user starts talking over a reply.
    var onBargeIn: (() -> Void)?
    private nonisolated(unsafe) var bargeActive = false
    private let bargeLock = NSLock()
    private nonisolated(unsafe) var bargeDetector = BargeInDetector()
    private nonisolated(unsafe) var bargeRing: [AVAudioPCMBuffer] = []
    private var preroll: [AVAudioPCMBuffer] = []
    /// The SpeechAnalyzer session (iOS 26+), type-erased because the class needs a newer OS.
    private var analyzerSession: AnyObject?
    private var analyzerFailedOnce = false

    /// Words to bias recognition toward (the wake word).
    var contextualStrings: [String] = []

    // Pause detection
    private var silenceTimer: Timer?
    private var pauseThreshold: TimeInterval = 2.0
    var onSpeechPause: ((String) -> Void)?
    var onSpeechFinished: (() -> Void)?
    /// Recognition stopped by itself (error/timeout), not because speech was handled.
    var onRecognitionEnded: (() -> Void)?

    override init() {
        super.init()
        appleSynthesizer.delegate = self
    }

    // MARK: - Configuration

    func configureElevenLabs(apiKey: String, voiceId: String? = nil) {
        if !apiKey.isEmpty {
            elevenLabsClient = ElevenLabsTTSClient(apiKey: apiKey)
            if let voiceId { elevenLabsVoiceId = voiceId }
            let voice = ElevenLabsVoice.voice(for: elevenLabsVoiceId)
            print("[Speech] ElevenLabs TTS configured (voice: \(voice.name))")
        } else {
            if elevenLabsClient != nil || !loggedNoKey {
                print("[Speech] ElevenLabs off (not selected or no key)")
                loggedNoKey = true
            }
            elevenLabsClient = nil
        }
    }

    func configureHomeAssistantVoice(baseURL: URL?, engineId: String) {
        let engine = engineId.trimmingCharacters(in: .whitespacesAndNewlines)
        haVoiceBaseURL = engine.isEmpty ? nil : baseURL
        haVoiceEngine = engine
        if haVoiceBaseURL != nil { print("[Speech] Home Assistant voice: \(engine)") }
    }

    func configureAppleVoices(primary: String, backup: String) {
        appleVoiceId = primary
        appleBackupVoiceId = backup
    }

    private var loggedNoKey = false

    func setVoice(_ voiceId: String) {
        guard voiceId != elevenLabsVoiceId else { return }
        elevenLabsVoiceId = voiceId
        let voice = ElevenLabsVoice.voice(for: voiceId)
        print("[Speech] Voice changed to: \(voice.name)")
    }

    // MARK: - Authorization

    func requestAuthorization() async -> Bool {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        return status == .authorized
    }

    // MARK: - STT (Apple Speech — on-device)

    // The mic (audio engine + tap) stays on the whole time the app is connected; only the
    // recognition request starts and stops. While the phone is locked, iOS lets an app keep
    // recording but often refuses to start recording again, so the mic must never go off
    // between requests. While the reply is playing, buffers are simply dropped.
    private var micRunning = false
    private var engineObserver: NSObjectProtocol?

    /// What was heard before Apple's recognizer ended or finalized mid-request. Kept so a
    /// request isn't cut off: only a real pause (pauseThreshold of silence) ends it.
    private var carried = ""
    private var lastEndingCode = 0
    private var sameEndings = 0

    func startListening() throws {
        if isSpeaking { stopSpeaking() }
        endRecognition()
        carried = ""
        if !micRunning || !audioEngine.isRunning { try startMic() }
        beginRecognition()
        if !preroll.isEmpty {
            // Audio from just before the interruption, so the start of the sentence isn't lost.
            let heard = preroll; preroll = []
            for b in heard {
                recognitionRequest?.append(b)
                if #available(iOS 26.0, *) { (analyzerSession as? AnalyzerRecognizer)?.feed(b) }
            }
        }
        isListening = true
        transcribedText = ""
        resetUtteranceLevel()
    }

    private func beginRecognition() {
        if betaOnDeviceSTT, !analyzerFailedOnce, #available(iOS 26.0, *), beginAnalyzerRecognition() { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = contextualStrings
        if speechRecognizer?.supportsOnDeviceRecognition == true {
            request.requiresOnDeviceRecognition = true
        }
        recognitionRequest = request

        recognitionTask = speechRecognizer?.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.recognitionRequest === request else { return }
                if let result {
                    let heard = result.bestTranscription.formattedString
                    if self.transcribedText.isEmpty && !heard.isEmpty {
                        print("[Speech] Hearing: \"\(heard.prefix(40))\"")
                    }
                    self.transcribedText = [self.carried, heard].filter { !$0.isEmpty }.joined(separator: " ")
                    if !heard.isEmpty { self.resetSilenceTimer() }
                    if result.isFinal { self.continueAfterRecognizerStopped(reason: "final") }
                    return
                }
                if let error {
                    let ns = error as NSError
                    // Log the first of a run of identical errors, then every 20th.
                    self.sameEndings = self.lastEndingCode == ns.code ? self.sameEndings + 1 : 0
                    self.lastEndingCode = ns.code
                    if self.sameEndings % 20 == 0 { print("[Speech] Recognition ended: \(ns.domain) \(ns.code) (x\(self.sameEndings + 1))") }
                    if !self.transcribedText.trimmingCharacters(in: .whitespaces).isEmpty {
                        // Mid-request: keep what was said and keep listening.
                        self.continueAfterRecognizerStopped(reason: "error \(ns.code)")
                    } else {
                        // Apple ends recognition on its own after silence ("no speech").
                        // Tell the owner so it restarts while waiting for the wake word.
                        self.stopListening()
                        self.onRecognitionEnded?()
                    }
                }
            }
        }
    }

    /// Apple's recognizer finished a segment or stopped while the user may still be talking.
    /// Keep the words so far, start a fresh recognition on the same (still running) mic, and
    /// leave the silence timer running: the request ends only after a real pause.
    private func continueAfterRecognizerStopped(reason: String) {
        carried = transcribedText.trimmingCharacters(in: .whitespacesAndNewlines)
        endRecognition()
        print("[Speech] Recognizer \(reason) mid-request; continuing (\(carried.count) chars kept)")
        beginRecognition()
        if silenceTimer == nil { resetSilenceTimer() }
    }

    /// Turn the mic on: audio session, engine, and a tap that feeds whichever request is current.
    private func startMic() throws {
        stopMic()
        try? AudioSessionManager.shared.configureForVoiceChat()
        audioEngine.reset()

        let inputNode = audioEngine.inputNode
        // The node's actual format follows the route (iPhone mic 48 kHz, glasses HFP 16 kHz).
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.channelCount > 0, recordingFormat.sampleRate > 0 else {
            throw NSError(domain: "SpeechManager", code: -1,
                         userInfo: [NSLocalizedDescriptionKey: "Audio input not ready — try again"])
        }
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: recordingFormat) { [weak self] buffer, _ in
            self?.recognitionRequest?.append(buffer)
            if #available(iOS 26.0, *) { (self?.analyzerSession as? AnalyzerRecognizer)?.feed(buffer) }
            self?.bargeCheck(buffer)
            self?.voiceCheck(buffer)
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            // Never let an experiment leave the app deaf: drop the keep-alive sound and try once more.
            guard BackgroundKeeper.shared.isKeepingAlive else { throw error }
            // In the background iOS refuses to start a new recording, whatever we do. Dropping the
            // keep-alive sound then would only get the app suspended and the Mac connection lost,
            // so leave it playing; listening starts again when the app is back in front.
            guard UIApplication.shared.applicationState == .active else {
                print("[Speech] Mic can't start in the background; keeping the keep-alive sound so the connection survives")
                throw error
            }
            print("[Speech] Mic start failed with keep-alive audio playing; stopping it and retrying")
            BackgroundKeeper.shared.stopKeepAlive()
            audioEngine.prepare()
            try audioEngine.start()
            print("[Speech] Mic started once keep-alive was off")
            BackgroundKeeper.shared.startKeepAlive()
        }
        micRunning = true
        watchEngine()
        print("[Speech] Mic on (\(recordingFormat.sampleRate) Hz)")
    }

    private func stopMic() {
        if micRunning || audioEngine.isRunning { audioEngine.stop() }
        // Always: a start that failed after the tap went on leaves it behind, and installing a second
        // one crashes the app ("nullptr == Tap()"). Removing a tap that isn't there does nothing.
        audioEngine.inputNode.removeTap(onBus: 0)
        micRunning = false
    }

    /// The engine stops itself when the audio route changes (glasses reconnect etc.).
    /// Bring the mic straight back so it's never off for long.
    private func watchEngine() {
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: audioEngine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                print("[Speech] Audio route changed; restarting mic")
                self.micRunning = false
                do { try self.startMic() } catch { print("[Speech] Mic restart after route change failed: \(error.localizedDescription)") }
            }
        }
    }

    /// Throw away the audio engine and make a new one (last resort when the mic won't start).
    func rebuildAudioEngine() {
        stopListening()
        stopMic()
        audioEngine = AVAudioEngine()
        try? AVAudioSession.sharedInstance().setActive(true)
        print("[Speech] Rebuilt audio engine")
    }

    /// Stop recognizing. The mic itself keeps running (see above).
    func stopListening() {
        silenceTimer?.invalidate()
        silenceTimer = nil
        carried = ""
        endRecognition()
        isListening = false
    }

    /// Fully turn the mic off (disconnect, audio interruption).
    func shutdownMic() {
        stopListening()
        stopMic()
    }

    /// BETA: run this request on the on-device SpeechAnalyzer. Returns false (and the classic
    /// recognizer is used) when it can't run here. The mic tap feeds it; see startMic().
    @available(iOS 26.0, *)
    private func beginAnalyzerRecognition() -> Bool {
        let session = AnalyzerRecognizer()
        analyzerSession = session
        let carriedText = carried
        session.onText = { [weak self, weak session] heard in
            Task { @MainActor in
                guard let self, let session, self.analyzerSession === session else { return }
                if self.transcribedText.isEmpty && !heard.isEmpty { print("[Beta] Hearing: \"\(heard.prefix(40))\"") }
                self.transcribedText = [carriedText, heard].filter { !$0.isEmpty }.joined(separator: " ")
                if !heard.isEmpty { self.resetSilenceTimer() }
            }
        }
        session.onFailure = { [weak self, weak session] message in
            Task { @MainActor in
                guard let self, let session, self.analyzerSession === session else { return }
                print("[Beta] SpeechAnalyzer failed (\(message)); using the classic recognizer")
                self.analyzerFailedOnce = true
                self.analyzerSession = nil
                self.carried = self.transcribedText
                self.beginRecognition()
            }
        }
        let strings = contextualStrings
        Task { [weak self] in
            do {
                guard await AnalyzerRecognizer.isSupported() else { throw NSError(domain: "Beta", code: 1, userInfo: [NSLocalizedDescriptionKey: "on-device transcriber not supported here"]) }
                try await session.start(contextualStrings: strings)
            } catch {
                await MainActor.run {
                    guard let self, self.analyzerSession === session else { return }
                    print("[Beta] SpeechAnalyzer unavailable (\(error.localizedDescription)); using the classic recognizer")
                    self.analyzerFailedOnce = true
                    self.analyzerSession = nil
                    self.beginRecognition()
                }
            }
        }
        return true
    }

    private func endRecognition() {
        if #available(iOS 26.0, *), let a = analyzerSession as? AnalyzerRecognizer { a.stop() }
        analyzerSession = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    /// At least this much real silence before a request is sent, whatever the transcript says.
    private static let minQuietBeforeSend: TimeInterval = 0.9
    /// A loud room must not keep the request open for ever.
    private static let maxExtension: TimeInterval = 5
    private var firstDueAt: TimeInterval?

    private func resetSilenceTimer() {
        silenceTimer?.invalidate()
        firstDueAt = nil
        // BETA quick send / smart pause: adapt the wait to how finished the sentence sounds.
        let wait = (betaQuickSend || betaSmartPause)
            ? PauseHeuristics.wait(for: transcribedText, base: pauseThreshold, quickSend: betaQuickSend, smartPause: betaSmartPause)
            : pauseThreshold
        armSilenceTimer(after: wait)
    }

    private func armSilenceTimer(after wait: TimeInterval) {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.silenceTimerFired() }
        }
    }

    /// The transcript has been still for the wait. Only send if the room is quiet too: the recognizer
    /// can lag behind or restart while you are still talking.
    private func silenceTimerFired() {
        let now = ProcessInfo.processInfo.systemUptime
        let quiet = quietSeconds()
        let due = firstDueAt ?? now
        firstDueAt = due
        if quiet < Self.minQuietBeforeSend, now - due < Self.maxExtension {
            print("[Speech] Still hearing you (\(String(format: "%.1f", quiet)) s of quiet); waiting")
            armSilenceTimer(after: Self.minQuietBeforeSend - quiet + 0.05)
            return
        }
        firstDueAt = nil
        handleSpeechPause()
    }

    private func handleSpeechPause() {
        let text = transcribedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        stopListening()
        onSpeechPause?(text)
    }

    // MARK: - TTS

    func speak(_ text: String) {
        isSpeaking = true

        if let base = haVoiceBaseURL, !HomeAssistantToken.load().isEmpty {
            speakWithHomeAssistant(base: base, text: text)
        } else if let client = elevenLabsClient {
            speakWithElevenLabs(client, text: text)
        } else {
            speakWithApple(text)
        }
    }

    /// Short two-note tone: rising = "I'm listening", falling = "stopped listening".
    private var earconPlayer: AVAudioPlayer?
    func playEarcon(up: Bool = true) {
        playTones(up ? [660.0, 990.0] : [990.0, 660.0], duration: 0.09, gap: 0)
    }

    /// "Got it, working on it": two quick taps at one pitch, after you stop talking and the request is sent.
    func playSentEarcon() {
        playTones([1175.0, 1175.0], duration: 0.05, gap: 0.06)
    }

    private func playTones(_ freqs: [Double], duration dur: Double, gap: Double) {
        let rate = 16000
        var pcm = [Int16]()
        for (k, f) in freqs.enumerated() {
            if k > 0 && gap > 0 { pcm.append(contentsOf: [Int16](repeating: 0, count: Int(Double(rate) * gap))) }
            let n = Int(Double(rate) * dur)
            for i in 0..<n {
                let env = min(1, Double(min(i, n - i)) / 160)
                pcm.append(Int16(sin(2 * .pi * f * Double(i) / Double(rate)) * 9000 * env))
            }
        }
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm.count * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count * 2))
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        earconPlayer = try? AVAudioPlayer(data: d)
        earconPlayer?.volume = 0.6
        earconPlayer?.play()
    }

    private func updateBargeGate() {
        bargeLock.lock()
        // Without echo cancellation the phone speaker would trigger it, so require a headset/glasses mic.
        bargeActive = betaBargeIn && isSpeaking && AudioSessionManager.shared.hasGlassesMic
        bargeDetector.reset()
        bargeRing.removeAll()
        bargeLock.unlock()
    }

    private nonisolated static func rms(_ b: AVAudioPCMBuffer) -> Float {
        guard let ch = b.floatChannelData?[0], b.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(b.frameLength) { sum += ch[i] * ch[i] }
        return (sum / Float(b.frameLength)).squareRoot()
    }

    private nonisolated static func copy(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let src = b.floatChannelData,
              let c = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength),
              let dst = c.floatChannelData else { return nil }
        c.frameLength = b.frameLength
        for ch in 0..<Int(b.format.channelCount) { memcpy(dst[ch], src[ch], Int(b.frameLength) * MemoryLayout<Float>.size) }
        return c
    }

    // Voice activity from loudness, guarded by a lock (the audio thread writes, the main thread reads).
    private nonisolated let voiceLock = NSLock()
    private nonisolated(unsafe) var voice = VoiceActivity()
    private nonisolated(unsafe) var latestLevel: Float = 0

    private nonisolated func voiceCheck(_ buffer: AVAudioPCMBuffer) {
        let level = Self.rms(buffer)
        let now = ProcessInfo.processInfo.systemUptime
        voiceLock.lock(); voice.feed(rms: level, now: now); latestLevel = level; voiceLock.unlock()
    }

    /// How loud the current speech was (average of the voiced buffers), or nil if there was too little.
    func utteranceLevel() -> Float? {
        voiceLock.lock(); defer { voiceLock.unlock() }
        return voice.utteranceLevel
    }
    /// The loudness of the latest microphone buffer (0...1), for the glow that shows the app is listening.
    nonisolated func currentLevel() -> Float {
        voiceLock.lock(); defer { voiceLock.unlock() }
        return latestLevel
    }

    /// How loud the room is when nobody is speaking (0...1 loudness).
    func roomNoise() -> Float {
        voiceLock.lock(); defer { voiceLock.unlock() }
        return voice.noiseFloor
    }
    func resetUtteranceLevel() {
        voiceLock.lock(); voice.resetUtterance(); voiceLock.unlock()
    }

    private func quietSeconds() -> TimeInterval {
        voiceLock.lock(); defer { voiceLock.unlock() }
        return voice.quietFor(now: ProcessInfo.processInfo.systemUptime)
    }

    /// Runs on the audio thread for every mic buffer; cheap unless Ava is speaking with barge-in on.
    private nonisolated func bargeCheck(_ buffer: AVAudioPCMBuffer) {
        bargeLock.lock()
        guard bargeActive else { bargeLock.unlock(); return }
        if let c = Self.copy(buffer) { bargeRing.append(c); if bargeRing.count > 14 { bargeRing.removeFirst() } }
        let fired = bargeDetector.feed(rms: Self.rms(buffer), seconds: Double(buffer.frameLength) / buffer.format.sampleRate)
        var ring: [AVAudioPCMBuffer] = []
        if fired { bargeActive = false; ring = bargeRing; bargeRing.removeAll() }
        bargeLock.unlock()
        guard fired else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            print("[Beta] Barge-in: you started talking over the reply")
            self.preroll = ring
            self.onBargeIn?()
        }
    }

    func stopSpeaking() {
        appleActive.removeAll()
        stopStream()
        AudioDataPlayer.shared.stop()
        appleSynthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
    }

    /// Play TTS audio from a remote URL (used in channel mode where server generates TTS)
    func playRemoteAudio(url: URL, completion: @escaping () -> Void) {
        isSpeaking = true
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    print("[Speech] Remote audio fetch failed")
                    await MainActor.run { self.isSpeaking = false }
                    completion()
                    return
                }
                print("[Speech] Playing remote audio: \(data.count) bytes from \(url.lastPathComponent)")
                AudioDataPlayer.shared.play(data: data) { [weak self] in
                    Task { @MainActor in
                        self?.isSpeaking = false
                        print("[Speech] Remote audio playback finished")
                    }
                    completion()
                }
            } catch {
                print("[Speech] Remote audio error: \(error)")
                await MainActor.run { self.isSpeaking = false }
                completion()
            }
        }
    }

    /// Asks Home Assistant for a TTS URL as streaming WAV, then plays the audio
    /// as it arrives, so speech starts with the first chunk (~1 s for Fish
    /// Audio) instead of after the whole file is made. Any failure before audio
    /// starts falls back to the iPhone voice.
    private func speakWithHomeAssistant(base: URL, text: String) {
        let engine = haVoiceEngine
        let token = HomeAssistantToken.load()
        wavStream.stop()
        Task {
            let started = Date()
            do {
                var req = URLRequest(url: base.appendingPathComponent("api/tts_get_url"))
                req.httpMethod = "POST"
                req.timeoutInterval = 4
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: [
                    "engine_id": engine, "message": String(text.prefix(1500)), "cache": true,
                    "options": ["preferred_format": "wav", "preferred_sample_rate": 24000, "preferred_sample_channels": 1],
                ] as [String: Any])
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200,
                      let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let path = json["path"] as? String,
                      let audioURL = URL(string: path, relativeTo: base)?.absoluteURL else {
                    throw NSError(domain: "HAVoice", code: (resp as? HTTPURLResponse)?.statusCode ?? 0)
                }
                try await wavStream.play(url: audioURL, onStart: {
                    print("[Speech] Home Assistant voice started after \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                })
                await MainActor.run {
                    self.isSpeaking = false
                    self.onSpeechFinished?()
                }
            } catch is CancellationError {
                // stopped by the user
            } catch {
                print("[Speech] Home Assistant voice failed (\(error.localizedDescription))")
                if !wavStream.didStartAudio {
                    await MainActor.run { self.speakWithApple(text) }
                } else {
                    await MainActor.run { self.isSpeaking = false; self.onSpeechFinished?() }
                }
            }
        }
    }

    private func stopStream() {
        wavStream.stop()
    }

    private func speakWithElevenLabs(_ client: ElevenLabsTTSClient, text: String) {
        Task {
            do {
                let voiceName = ElevenLabsVoice.voice(for: elevenLabsVoiceId).name
                print("[Speech] ElevenLabs: synthesizing (voice: \(voiceName))...")
                let audioData = try await client.synthesize(text: text, voiceId: elevenLabsVoiceId)
                print("[Speech] ElevenLabs: received \(audioData.count) bytes, playing...")

                AudioDataPlayer.shared.play(data: audioData) { [weak self] in
                    Task { @MainActor in
                        self?.isSpeaking = false
                        self?.onSpeechFinished?()
                        print("[Speech] ElevenLabs playback finished")
                    }
                }
            } catch {
                print("[Speech] ElevenLabs error: \(error.localizedDescription)")
                print("[Speech] Falling back to Apple TTS...")
                speakWithApple(text)
            }
        }
    }

    private func speakWithApple(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AppleVoices.resolve(primary: appleVoiceId, backup: appleBackupVoiceId)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        appleActive.insert(ObjectIdentifier(utterance))
        appleSynthesizer.speak(utterance)
    }

    func setPauseThreshold(_ threshold: TimeInterval) {
        pauseThreshold = threshold
    }
}

// MARK: - AVSpeechSynthesizerDelegate (Apple TTS fallback)

extension SpeechManager: AVSpeechSynthesizerDelegate {
    // Several utterances can be queued (a quick acknowledgement, then the full answer): speaking
    // is over only when the last one is done. Late callbacks from utterances already stopped are ignored.
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.appleActive.remove(id) != nil else { return }
            if self.appleActive.isEmpty {
                self.isSpeaking = false
                self.onSpeechFinished?()
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.appleActive.remove(id) != nil else { return }
            if self.appleActive.isEmpty { self.isSpeaking = false }
        }
    }
}


// MARK: - Streaming WAV player

/// Plays a streaming 16-bit PCM WAV over HTTP while it downloads (the format
/// Home Assistant returns for preferred_format=wav). AVPlayer can't play Home
/// Assistant's chunked TTS streams, so this feeds PCM buffers to AVAudioEngine.
final class WAVStreamPlayer {
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var task: Task<Void, Error>?
    private(set) var didStartAudio = false
    private let lock = NSLock()

    struct StreamError: LocalizedError {
        let errorDescription: String?
    }

    func stop() {
        task?.cancel()
        task = nil
        node?.stop()
        engine?.stop()
        node = nil
        engine = nil
    }

    /// Returns when playback has finished. Throws if nothing arrives within
    /// `firstByteTimeout` or the stream isn't 16-bit PCM WAV.
    func play(url: URL, firstByteTimeout: TimeInterval = 5, onStart: @escaping () -> Void) async throws {
        stop()
        didStartAudio = false
        let t = Task<Void, Error> { try await self.run(url: url, firstByteTimeout: firstByteTimeout, onStart: onStart) }
        task = t
        try await t.value
    }

    private func run(url: URL, firstByteTimeout: TimeInterval, onStart: @escaping () -> Void) async throws {
        var req = URLRequest(url: url)
        req.timeoutInterval = firstByteTimeout
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw StreamError(errorDescription: "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
        }

        var header = [UInt8]()
        var format: AVAudioFormat?
        var bytesPerFrame = 2
        var pending = [UInt8]()
        var scheduled = 0
        var lastScheduled: (() -> Void)?
        let done = AsyncStream<Void>.makeStream()

        func setUp(sampleRate: Double, channels: Int) throws {
            guard let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                        channels: AVAudioChannelCount(channels), interleaved: false) else {
                throw StreamError(errorDescription: "bad audio format")
            }
            let e = AVAudioEngine()
            let n = AVAudioPlayerNode()
            e.attach(n)
            e.connect(n, to: e.mainMixerNode, format: f)
            try e.start()
            n.play()
            engine = e; node = n; format = f
            bytesPerFrame = 2 * channels
        }

        func schedule(_ raw: ArraySlice<UInt8>, last: Bool) {
            guard let f = format, let n = node else { return }
            let frames = raw.count / bytesPerFrame
            guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(frames)) else {
                if last { done.continuation.finish() }
                return
            }
            buf.frameLength = AVAudioFrameCount(frames)
            let ch = Int(f.channelCount)
            raw.withUnsafeBytes { p in
                let s16 = p.bindMemory(to: Int16.self)
                for c in 0..<ch {
                    let out = buf.floatChannelData![c]
                    for i in 0..<frames { out[i] = Float(Int16(littleEndian: s16[i * ch + c])) / 32768 }
                }
            }
            scheduled += 1
            if last {
                n.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { _ in done.continuation.finish() }
            } else {
                n.scheduleBuffer(buf, completionHandler: nil)
            }
            if !didStartAudio { didStartAudio = true; onStart() }
        }

        let chunk = 4800 // ~0.1 s at 24 kHz mono 16-bit
        for try await b in bytes {
            try Task.checkCancellation()
            if format == nil {
                header.append(b)
                // Find the "data" chunk; the stream's sizes are 0xFFFFFFFF, so ignore them.
                if header.count >= 12, let dataIdx = Self.find(Array("data".utf8), in: header), header.count >= dataIdx + 8 {
                    guard let fmtIdx = Self.find(Array("fmt ".utf8), in: header), header.count >= fmtIdx + 24 else {
                        throw StreamError(errorDescription: "not a WAV stream")
                    }
                    let audioFormat = Int(header[fmtIdx + 8]) | Int(header[fmtIdx + 9]) << 8
                    let channels = Int(header[fmtIdx + 10]) | Int(header[fmtIdx + 11]) << 8
                    let rate = (fmtIdx + 12..<fmtIdx + 16).reversed().reduce(0) { $0 << 8 | Int(header[$1]) }
                    let bits = Int(header[fmtIdx + 22]) | Int(header[fmtIdx + 23]) << 8
                    guard audioFormat == 1, bits == 16, channels > 0, rate > 0 else {
                        throw StreamError(errorDescription: "unsupported WAV (format \(audioFormat), \(bits) bit)")
                    }
                    try setUp(sampleRate: Double(rate), channels: channels)
                    pending.append(contentsOf: header[(dataIdx + 8)...])
                    header.removeAll()
                } else if header.count > 4096 {
                    throw StreamError(errorDescription: "no audio data in stream")
                }
                continue
            }
            pending.append(b)
            if pending.count >= chunk {
                let usable = pending.count - pending.count % bytesPerFrame
                schedule(pending[0..<usable], last: false)
                pending.removeFirst(usable)
            }
        }
        guard format != nil else { throw StreamError(errorDescription: "empty stream") }
        schedule(pending[0..<(pending.count - pending.count % bytesPerFrame)], last: true)
        _ = lastScheduled
        for await _ in done.stream {}
        try Task.checkCancellation()
        node?.stop()
        engine?.stop()
    }

    private static func find(_ needle: [UInt8], in hay: [UInt8]) -> Int? {
        guard hay.count >= needle.count else { return nil }
        for i in 0...(hay.count - needle.count) where Array(hay[i..<i + needle.count]) == needle { return i }
        return nil
    }
}

// MARK: - Apple voice selection

/// Installed on-device English voices, and which one to speak with.
enum AppleVoices {
    /// Premium first, then Enhanced, then standard; US English before other accents; then by name.
    static func installedEnglish() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .sorted {
                if $0.quality.rawValue != $1.quality.rawValue { return $0.quality.rawValue > $1.quality.rawValue }
                let u0 = $0.language == "en-US", u1 = $1.language == "en-US"
                if u0 != u1 { return u0 }
                return $0.name < $1.name
            }
    }

    static func qualityLabel(_ q: AVSpeechSynthesisVoiceQuality) -> String {
        switch q {
        case .premium: return "Premium"
        case .enhanced: return "Enhanced"
        default: return "Standard"
        }
    }

    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        "\(v.name) · \(qualityLabel(v.quality)) · \(v.language)"
    }

    /// The chosen voice if installed, else the backup if installed, else the best installed
    /// US English voice (Premium, Enhanced, then the default one).
    static func resolve(primary: String, backup: String) -> AVSpeechSynthesisVoice? {
        for id in [primary, backup] where !id.isEmpty {
            if let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        }
        let us = installedEnglish().filter { $0.language == "en-US" }
        return us.first ?? AVSpeechSynthesisVoice(language: "en-US")
    }
}

/// Speaks a short sample for the voice pickers in Settings.
final class VoicePreviewer {
    static let shared = VoicePreviewer()
    private let synth = AVSpeechSynthesizer()

    func preview(identifier: String, backup: String = "") {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        let u = AVSpeechUtterance(string: "Hi, I'm your assistant. This is how I sound.")
        u.voice = AppleVoices.resolve(primary: identifier, backup: backup)
        synth.speak(u)
    }
}
