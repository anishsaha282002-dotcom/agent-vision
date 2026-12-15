import Foundation

/// A permission prompt from the Claude session ("may I run this command?"), as the Mac relays it.
/// Shared by the phone app and the watch app.
enum ApprovalRisk: String, Codable { case low, medium, high }
enum ApprovalDecision: String, Codable { case allow, deny }

struct Approval: Identifiable, Codable, Equatable {
    var id: String
    var tool: String
    var title: String          // "Run a command"
    var detail: String         // the command or file
    var summary: String        // Claude's own description
    var risk: ApprovalRisk
    var expiresAt: Date

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        tool = json["tool"] as? String ?? ""
        title = json["title"] as? String ?? "Use a tool"
        detail = json["detail"] as? String ?? ""
        summary = json["description"] as? String ?? ""
        risk = ApprovalRisk(rawValue: json["risk"] as? String ?? "") ?? .medium
        expiresAt = Date(timeIntervalSince1970: ((json["expires"] as? Double) ?? (Date().timeIntervalSince1970 * 1000 + 900_000)) / 1000)
    }

    var json: [String: Any] {
        ["id": id, "tool": tool, "title": title, "detail": detail, "description": summary, "risk": risk.rawValue, "expires": expiresAt.timeIntervalSince1970 * 1000]
    }

    var isExpired: Bool { expiresAt <= Date() }

    /// What is read out loud on the glasses.
    var spokenPrompt: String {
        let what = detail.isEmpty ? title : "\(title.lowercased()): \(String(detail.prefix(90)))"
        return "Claude wants to \(what). Say approve or deny."
    }

    var symbol: String {
        switch risk {
        case .high: return "exclamationmark.triangle.fill"
        case .medium: return title.lowercased().contains("file") ? "doc.text" : "terminal"
        case .low: return "eye"
        }
    }
}

/// Reads "approve" or "deny" out of what the wearer said. Only the whole utterance counts, so a sentence that merely
/// contains the word ("I would never approve of that") does nothing. A risky request needs the explicit word.
enum ApprovalVoice {
    static func parse(_ text: String, risk: ApprovalRisk) -> ApprovalDecision? {
        let t = text.lowercased()
            .replacingOccurrences(of: "[^a-z' ]", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        guard !t.isEmpty, t.count <= 40 else { return nil }
        let allowExplicit = #"^(?:(?:yes|yeah|ok|okay|sure|please|go ahead and|go ahead|you can)\s+)*(?:approve|allow|accept|confirm)(?:\s+(?:it|that|this|them|the request))?$"#
        let allowCasual = #"^(?:yes|yeah|yep|yup|sure|ok|okay|go ahead|do it|you can|that's fine|thats fine)(?:\s+(?:please|go ahead))?$"#
        let deny = #"^(?:(?:no|nope|please|hard)\s+)*(?:deny|denied|reject|decline|refuse|cancel|don't allow|dont allow|do not allow|don't do it|dont do it|do not do it|don't|dont|do not|no|nope|stop|negative)(?:\s+(?:it|that|this|them|the request))?$"#
        func matches(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        if matches(deny) { return .deny }
        if matches(allowExplicit) { return .allow }
        if risk != .high, matches(allowCasual) { return .allow }
        return nil
    }
}
