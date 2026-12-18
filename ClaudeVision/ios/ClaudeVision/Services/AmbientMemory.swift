import Foundation

/// A short-term memory picked up from what you said. Sent to the Mac's staging vault, never straight to your real vault.
struct MemoryCandidate: Equatable {
    var kind: String          // decision, todo, fact, idea, person, number, observation
    var text: String
    var confidence: Double    // 0...1
    var sensitive: Bool = false

    var json: [String: Any] { ["kind": kind, "text": text, "confidence": confidence, "sensitive": sensitive] }
}

/// Rules for what ambient listening may keep, and a plain fallback for when Apple's on-device model isn't available.
/// Pure Foundation so it can be tested on its own.
enum AmbientMemory {
    /// Passwords, card and bank numbers, keys and codes. The value is never kept, not even encrypted: only a note that one was mentioned.
    static let credentialPattern = "\\b(password|passcode|pass ?phrase|passwd|pin number|pin code|social security|ssn|credit card|debit card|card number|cvv|routing number|account number|bank account|private key|seed phrase|recovery (?:code|key|phrase)|security code|one[- ]time code|2fa code)\\b"
    /// Personal topics. These are kept, marked personal, so the Mac seals them (encrypted, readable only by you).
    static let personalPattern = "\\b(diagnos(?:is|ed)|prescription|medication|therap(?:y|ist)|doctor|surgery|symptoms?|anxiety|depress(?:ion|ed)|pregnan\\w*|cancer|lawsuit|attorney|lawyer|divorce|custody|salary|mortgage|debt|bankrupt\\w*|credit score|tax return|loan|funeral)\\b"

    /// Whether a heard line is worth keeping in the short buffer at all.
    static func worthBuffering(_ text: String, wakeWord: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.split(separator: " ").count >= 4 else { return false }
        let w = wakeWord.lowercased().trimmingCharacters(in: .whitespaces)
        let lower = t.lowercased()
        if !w.isEmpty, lower.hasPrefix(w) || lower.hasPrefix("hey \(w)") || lower.hasPrefix("ok \(w)") { return false }   // a request to the assistant, not a memory
        if lower.contains("ambient") && (lower.hasPrefix("turn") || lower.hasPrefix("stop") || lower.hasPrefix("start")) { return false }
        return true
    }

    static func isCredential(_ text: String) -> Bool {
        text.range(of: credentialPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isPersonal(_ text: String) -> Bool {
        text.range(of: personalPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// What the Mac gets when a credential was mentioned. It carries no value.
    static let credentialStub = "A password, code or account number was mentioned (not kept)"


    /// Cleans what the model returned: drops private topics, trims, caps length and count, never trusts confidence above what a short fragment deserves.
    static func sanitize(_ items: [MemoryCandidate], max count: Int = 6) -> [MemoryCandidate] {
        let kinds: Set<String> = ["decision", "todo", "fact", "idea", "person", "number", "observation"]
        var seen = Set<String>()
        var out: [MemoryCandidate] = []
        for item in items {
            let text = item.text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 8, text.count <= 300, !isCredential(text) else { continue }
            let key = text.lowercased().filter { $0.isLetter || $0.isNumber }
            guard seen.insert(key).inserted else { continue }
            out.append(MemoryCandidate(kind: kinds.contains(item.kind.lowercased()) ? item.kind.lowercased() : "observation",
                                       text: text, confidence: min(0.85, max(0, item.confidence)), sensitive: item.sensitive || isPersonal(text)))
            if out.count >= count { break }
        }
        return out
    }

    /// No model: look for clear commitments, decisions and dated plans. Always low confidence, so they wait for your review.
    static func heuristics(_ transcript: String) -> [MemoryCandidate] {
        let sentences = transcript.split(whereSeparator: { ".!?\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
        let todo = "\\b(i need to|i have to|i should|i must|remember to|don'?t forget to|make sure (?:to|i|we))\\b"
        let decision = "\\b(we|i) (?:decided|agreed|are going to|will go with|chose)\\b|\\blet'?s go with\\b"
        let plan = "\\b(deadline|due|meeting|appointment|flight|delivery|call)\\b.*\\b(monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorrow|next week|\\d{1,2}(?::\\d{2})?\\s?(?:am|pm))\\b"
        var out: [MemoryCandidate] = []
        for s in sentences where s.split(separator: " ").count >= 4 {
            func has(_ p: String) -> Bool { s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
            let text = s.prefix(1).uppercased() + s.dropFirst()
            if has(decision) { out.append(MemoryCandidate(kind: "decision", text: text, confidence: 0.55)) }
            else if has(todo) { out.append(MemoryCandidate(kind: "todo", text: text, confidence: 0.55)) }
            else if has(plan) { out.append(MemoryCandidate(kind: "fact", text: text, confidence: 0.5)) }
        }
        return sanitize(out, max: 4)
    }

    /// Splits a long buffer into pieces the on-device model can take.
    static func chunks(_ text: String, maxChars: Int = 2400) -> [String] {
        guard text.count > maxChars else { return text.isEmpty ? [] : [text] }
        var out: [String] = [], current = ""
        for part in text.split(separator: "\n") {
            if current.count + part.count + 1 > maxChars, !current.isEmpty { out.append(current); current = "" }
            current += (current.isEmpty ? "" : "\n") + String(part.prefix(maxChars))
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}
