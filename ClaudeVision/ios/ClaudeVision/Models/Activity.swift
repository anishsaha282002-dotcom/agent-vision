import Foundation

/// One thing the assistant did while working on a request: a tool it used, a note to itself, or reasoning.
struct ActivityStep: Identifiable, Equatable {
    enum Kind: String { case thinking, tool, note }
    let id = UUID()
    var kind: Kind
    var title: String
    var detail: String?
}

/// A message being replied to (long-press a message, then Reply), shown above the reply like in iMessage.
struct MessageQuote: Equatable {
    var id: UUID?
    var speaker: String
    var text: String
}

enum ThoughtSplitter {
    /// Pulls <think>…</think> (or <thinking>…</thinking>) out of a reply: the rest is what is spoken and shown in the bubble.
    static func split(_ text: String) -> (spoken: String, steps: [ActivityStep]) {
        guard let re = try? NSRegularExpression(pattern: "<think(?:ing)?>([\\s\\S]*?)</think(?:ing)?>", options: [.caseInsensitive]) else { return (text, []) }
        let ns = text as NSString
        var steps: [ActivityStep] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 1 {
            let inner = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { steps.append(ActivityStep(kind: .thinking, title: "Thought", detail: String(inner.prefix(600)))) }
        }
        let spoken = re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (spoken, steps)
    }
}
