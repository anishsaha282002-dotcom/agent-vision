import Foundation

/// BETA (quick send / smart pause): how long to wait after you stop talking before sending.
enum PauseHeuristics {
    /// Words that almost never end a finished thought.
    private static let unfinishedEndings: Set<String> = [
        "and", "or", "but", "so", "because", "then", "if", "when", "while", "that", "which", "who",
        "the", "a", "an", "to", "of", "for", "with", "about", "in", "on", "at", "from", "by", "my", "your",
        "is", "are", "was", "were", "um", "uh", "like", "also", "plus", "maybe", "should", "could", "would", "can",
    ]

    /// true when the last words suggest you are mid-thought.
    static func looksUnfinished(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last else { return false }
        if ",;:-—…".contains(last) { return true }
        if ".?!".contains(last) { return false }
        let word = t.lowercased()
            .split(whereSeparator: { !$0.isLetter && $0 != "'" })
            .last.map(String.init) ?? ""
        return unfinishedEndings.contains(word)
    }

    static func looksFinished(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return ".?!".contains(last)
    }

    /// Seconds to wait before sending `text`.
    static func wait(for text: String, base: TimeInterval, quickSend: Bool, smartPause: Bool) -> TimeInterval {
        if smartPause && looksUnfinished(text) { return min(base + 1.0, 3.5) }
        if quickSend && looksFinished(text) { return min(base, BetaFeatures.quickSendPause) }
        return base
    }
}

/// BETA (interrupt by talking): decides when the microphone is hearing the user over Ava's own voice.
/// Needs sustained energy above a floor; short blips and quiet echo residue are ignored.
struct BargeInDetector {
    var threshold: Float = 0.035          // RMS (0…1); echo-cancelled speech from a person is well above this
    var requiredSeconds: Double = 0.4     // sustained loud audio before it counts
    private var loud: Double = 0

    mutating func reset() { loud = 0 }

    /// Feed one buffer's RMS and its duration. Returns true once the user has been talking long enough.
    mutating func feed(rms: Float, seconds: Double) -> Bool {
        if rms >= threshold { loud += seconds } else { loud = max(0, loud - seconds * 2) }
        return loud >= requiredSeconds
    }
}
