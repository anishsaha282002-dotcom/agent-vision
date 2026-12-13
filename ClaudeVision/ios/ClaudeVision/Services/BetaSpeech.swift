import Foundation
import AVFoundation
import Speech

/// BETA: Apple's on-device SpeechAnalyzer (iOS 26+). Same job as the classic recognizer in
/// SpeechManager, so SpeechManager can swap between them. Any failure reports back and
/// SpeechManager falls back to the classic recognizer for that request.
@available(iOS 26.0, *)
final class AnalyzerRecognizer: @unchecked Sendable {
    /// (text so far for this session, finalized segments + latest volatile)
    var onText: (@Sendable (String) -> Void)?
    var onFailure: (@Sendable (String) -> Void)?

    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private var targetFormat: AVAudioFormat?
    private let lock = NSLock()
    private var stopped = false
    private var ready = false
    /// Audio heard while the analyzer was still starting (first run downloads the model).
    private var pending: [AVAudioPCMBuffer] = []
    private static let maxPending = 60   // ~5 s at 4096 frames / 48 kHz

    /// Whether this device can run the on-device transcriber for English.
    static func isSupported() async -> Bool {
        guard SpeechTranscriber.isAvailable else { return false }
        let locales = await SpeechTranscriber.supportedLocales
        return locales.contains { $0.identifier(.bcp47).hasPrefix("en") }
    }

    func start(locale: Locale = Locale(identifier: "en-US"), contextualStrings: [String]) async throws {
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )
        // Download the language model the first time (a one-off, runs on the phone).
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            print("[Beta] Downloading on-device speech model…")
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw NSError(domain: "AnalyzerRecognizer", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "No audio format for on-device transcriber"])
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if !contextualStrings.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = contextualStrings
            try? await analyzer.setContext(context)
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()

        let backlog = install(transcriber: transcriber, analyzer: analyzer, continuation: continuation, format: format)
        backlog.forEach { feed($0) }

        resultsTask = Task { [weak self] in
            var finalized = ""
            do {
                for try await result in transcriber.results {
                    let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if result.isFinal {
                        finalized = [finalized, piece].filter { !$0.isEmpty }.joined(separator: " ")
                        self?.onText?(finalized)
                    } else {
                        self?.onText?([finalized, piece].filter { !$0.isEmpty }.joined(separator: " "))
                    }
                }
            } catch {
                if self?.isStopped == false { self?.onFailure?(error.localizedDescription) }
            }
        }
        try await analyzer.start(inputSequence: stream)
        print("[Beta] On-device SpeechAnalyzer running (\(Int(format.sampleRate)) Hz)")
    }

    /// Synchronous so the lock is never held across an await. Returns audio heard so far.
    private func install(transcriber: SpeechTranscriber, analyzer: SpeechAnalyzer,
                         continuation: AsyncStream<AnalyzerInput>.Continuation, format: AVAudioFormat) -> [AVAudioPCMBuffer] {
        lock.lock(); defer { lock.unlock() }
        self.transcriber = transcriber
        self.analyzer = analyzer
        self.continuation = continuation
        self.targetFormat = format
        self.ready = true
        let backlog = pending
        pending = []
        return backlog
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    /// Called from the audio tap (any thread).
    func feed(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        if !ready {
            if !stopped, pending.count < Self.maxPending, let copy = Self.copy(buffer) { pending.append(copy) }
            lock.unlock()
            return
        }
        guard !stopped, let target = targetFormat, let continuation else { lock.unlock(); return }
        if converter == nil || converterInputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
            converterInputFormat = buffer.format
        }
        let converter = self.converter
        lock.unlock()
        guard let converter else { return }

        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0 else { return }
        continuation.yield(AnalyzerInput(buffer: out))
    }

    private static func copy(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let c = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength) else { return nil }
        c.frameLength = b.frameLength
        let channels = Int(b.format.channelCount)
        if let src = b.floatChannelData, let dst = c.floatChannelData {
            for ch in 0..<channels { memcpy(dst[ch], src[ch], Int(b.frameLength) * MemoryLayout<Float>.size) }
        } else if let src = b.int16ChannelData, let dst = c.int16ChannelData {
            for ch in 0..<channels { memcpy(dst[ch], src[ch], Int(b.frameLength) * MemoryLayout<Int16>.size) }
        } else { return nil }
        return c
    }

    func stop() {
        lock.lock()
        stopped = true
        ready = false
        pending = []
        let continuation = self.continuation
        let analyzer = self.analyzer
        self.continuation = nil
        self.analyzer = nil
        lock.unlock()
        continuation?.finish()
        resultsTask?.cancel()
        Task { await analyzer?.cancelAndFinishNow() }
    }
}
