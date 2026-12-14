import Foundation
import FoundationModels

/// BETA: answers the easy stuff on the phone with Apple's on-device model, so it replies in a
/// fraction of a second with no network. Anything it isn't sure about returns nil and the
/// request goes to Claude as usual (so memory, the camera, the vault and tools are untouched).
@available(iOS 26.0, *)
enum LocalAnswerer {
    /// Longest request (in words) we'll even consider answering locally.
    static let maxWords = 14

    /// Things that must always go to Claude: they need memory, files, the camera, the Mac or the web.
    private static let mustAskClaude = [
        "remember", "remind", "note", "memory", "vault", "brain", "calendar", "email", "text ", "message",
        "look", "see ", "picture", "photo", "camera", "what is in", "what's in",
        "weather", "news", "search", "google", "find", "open", "play", "turn ", "light", "lock", "alarm", "timer",
        "my ", "mac ", "slack", "code", "file", "project", "schedule",
    ]

    /// Cheap checks first. True when the request is even eligible.
    static func eligible(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.split(separator: " ").count <= maxWords else { return false }
        guard !mustAskClaude.contains(where: { t.contains($0) }) else { return false }
        // Only try the on-device model for the kinds of thing it is meant for; anything else
        // would just add its thinking time before Claude gets the request.
        let words = t.split { !$0.isLetter && $0 != "'" }.map(String.init)
        var head = words[...]
        if head.first == "hey" || head.first == "ok" || head.first == "okay" { head = head.dropFirst() }
        if head.first == assistantName.lowercased() { head = head.dropFirst() }
        let opening = head.joined(separator: " ")
        return opening.isEmpty || easyOpenings.contains { opening == $0 || opening.hasPrefix($0 + " ") }
    }

    private static let easyOpenings = [
        "hi", "hello", "thanks", "thank you", "good morning", "good afternoon", "good evening", "good night",
        "how are you", "how's it going", "what's up", "what is", "what's", "who is", "who was", "who wrote",
        "how many", "how much is", "convert", "what does", "define", "spell",
    ]

    static var modelAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    static func unavailableReason() -> String {
        switch SystemLanguageModel.default.availability {
        case .available: return "available"
        case .unavailable(let reason): return "unavailable (\(reason))"
        }
    }

    /// The name the on-device model answers as (the wake word).
    static var assistantName = "Assistant"

    private static func makeSession() -> LanguageModelSession {
        LanguageModelSession(instructions: """
            You are \(assistantName), a voice assistant on smart glasses. If the request is a greeting, thanks, small talk, \
            simple math, or a well-known fact you are certain of, answer in one short spoken sentence, plain \
            words, no lists. For anything else, or if you are at all unsure, reply with exactly: PASS
            """)
    }

    /// One session is kept loaded and ready so the first answer isn't slow (model load takes seconds).
    private final class Warm: @unchecked Sendable {
        private let lock = NSLock()
        private var session: LanguageModelSession?
        func take() -> LanguageModelSession? { lock.lock(); defer { lock.unlock() }; let s = session; session = nil; return s }
        func put(_ s: LanguageModelSession) { lock.lock(); session = s; lock.unlock() }
    }
    private static let warm = Warm()

    /// Load the model ahead of time. Safe to call often.
    static func prewarm() {
        guard modelAvailable else { return }
        let s = makeSession()
        s.prewarm()
        warm.put(s)
    }

    /// nil = let Claude handle it.
    static func answer(_ text: String, timeout: TimeInterval = 3) async -> String? {
        if let clock = ClockAnswer.answer(text) { return clock }
        guard eligible(text), modelAvailable else { return nil }
        do {
            return try await withThrowingTaskGroup(of: String?.self) { group in
                group.addTask {
                    let session = warm.take() ?? makeSession()
                    defer { prewarm() }   // a fresh one is ready for next time
                    let response = try await session.respond(to: text, options: GenerationOptions(maximumResponseTokens: 60))
                    let reply = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    return reply.isEmpty || reply.uppercased().contains("PASS") ? nil : reply
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }
        } catch {
            print("[Beta] On-device answer failed: \(error.localizedDescription)")
            return nil
        }
    }
}

/// Time and date, answered exactly and instantly with no model (works on every iOS version).
enum ClockAnswer {
    /// Time and date: exact, instant, no model needed.
    static func answer(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> String? {
        let t = text.lowercased()
        let asksTime = t.contains("what time is it") || t.contains("what's the time") || t.contains("what is the time") || t.contains("current time")
        let asksDate = t.contains("what's the date") || t.contains("what is the date") || t.contains("what day is it")
            || t.contains("today's date") || t.contains("what's today") || t.contains("what is today")
        if asksTime {
            let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
            return "It's \(f.string(from: now))."
        }
        if asksDate {
            let f = DateFormatter(); f.dateFormat = "EEEE, MMMM d"
            return "It's \(f.string(from: now))."
        }
        return nil
    }
}
