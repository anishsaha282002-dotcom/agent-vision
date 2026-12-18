import Foundation

/// What you can say about ambient mode, after the wake word. Only ever used for speech that is certainly yours.
/// "turn on ambient mode", "turn off ambient mode", "list current ambient mode rules",
/// "add my current location to auto ambient", "add my home to auto ambient", "remove home from ambient mode" ...
enum AmbientCommand: Equatable {
    case turnOn(minutes: Int?)
    case turnOff
    case status
    case list
    /// The phone's current location. `block`: ambient never runs here.
    case addHere(name: String?, block: Bool)
    case addAddress(address: String, name: String?)
    /// Home address(es) from the Contacts card on the Mac.
    case importHome
    case remove(name: String)
    case clearAll
    /// One sense on its own: pictures ("look") or memories from what you say ("listen").
    case setLook(Bool)
    case setListen(Bool)
    /// The short-term memories waiting for review.
    case inbox
    case inboxPromoteAll
    case inboxDismissAll

    static func parse(_ text: String) -> AmbientCommand? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".!?,"))
        guard !t.isEmpty, t.lowercased().contains("ambient") else { return nil }
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)

        // "ambient mode", "ambient" (the speech recogniser sometimes writes "ambient-mode")
        let A = "ambient(?:[\\s-]+mode)?"
        let LOOK = "ambient[\\s-]+(?:vision|looking|sight|camera|glances?)"
        let LISTEN = "ambient[\\s-]+(?:listening|audio|hearing|sound|memory|memories)"
        let AUTO = "(?:auto(?:matic(?:ally)?)?[\\s-]*)?"
        let NAME = "(?:as|called|named)\\s+(?:the\\s+|my\\s+)?(.+?)"
        let HERE = "(?:(?:my\\s+|the\\s+)?(?:current\\s+|this\\s+)?(?:location|place|spot|position)|here)"

        func match(_ pattern: String) -> NSTextCheckingResult? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            return re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t))
        }
        func group(_ m: NSTextCheckingResult, _ i: Int) -> String? {
            guard i < m.numberOfRanges, let r = Range(m.range(at: i), in: t) else { return nil }
            let s = String(t[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? nil : s
        }

        // The inbox of short-term memories.
        let INBOX = "(?:the\\s+|my\\s+)?ambient\\s+inbox"
        if match("^(?:promote|save|approve|keep)\\s+(?:all|everything)(?:\\s+(?:in|from))?\\s+\(INBOX)(?:\\s+(?:to|in|into)\\s+(?:the\\s+|my\\s+)?(?:real\\s+)?vault)?$") != nil { return .inboxPromoteAll }
        if match("^(?:dismiss|clear|discard|reject)\\s+(?:all|everything)(?:\\s+(?:in|from))?\\s+\(INBOX)$") != nil { return .inboxDismissAll }
        if match("^(?:review|list|show|read|open|what(?:'s|\\s+is)\\s+in)\\s+(?:me\\s+)?\(INBOX)$") != nil { return .inbox }
        // One sense: "turn on ambient listening", "turn off ambient vision".
        func senseOn(_ X: String) -> String { "^(?:(?:turn|switch|set)\\s+on\\s+(?:the\\s+)?\(X)|(?:turn|switch|set)\\s+(?:the\\s+)?\(X)\\s+on|(?:start|enable|activate|begin)\\s+(?:the\\s+)?\(X)|\(X)\\s+on)$" }
        func senseOff(_ X: String) -> String { "^(?:(?:turn|switch|set)\\s+off\\s+(?:the\\s+)?\(X)|(?:turn|switch|set)\\s+(?:the\\s+)?\(X)\\s+off|(?:stop|disable|deactivate|end|cancel)\\s+(?:the\\s+)?\(X)|\(X)\\s+off)$" }
        if match(senseOn(LISTEN)) != nil { return .setListen(true) }
        if match(senseOff(LISTEN)) != nil { return .setListen(false) }
        if match(senseOn(LOOK)) != nil { return .setLook(true) }
        if match(senseOff(LOOK)) != nil { return .setLook(false) }

        // Rules first: they contain the words "on"/"off" and "here" in other roles.
        if match("^(?:remove|delete|clear|forget)\\s+(?:all|every)(?:\\s+of)?\\s+(?:the\\s+|my\\s+)?(?:\(AUTO))?\(A)\\s+(?:rules?|places?|locations?)$") != nil { return .clearAll }

        if let m = match("^(?:list|show|read|tell|what|which)\\b.*\\b\(A)\\b.*\\b(?:rules?|places?|locations?)\\b"), m.range.length > 0 { return .list }
        if match("^(?:list|show|read)\\s+(?:me\\s+)?(?:the\\s+|my\\s+|all\\s+)*(?:current\\s+)?(?:rules?|places?)\\s+(?:for\\s+|of\\s+)?(?:the\\s+)?\(AUTO)\(A)$") != nil { return .list }

        if match("^(?:add|use|import|set\\s+up)\\s+(?:my\\s+)?(?:home|house)(?:\\s+address(?:es)?)?(?:\\s+from\\s+(?:my\\s+)?contacts)?\\s+(?:to|for|in|into|as)\\s+(?:the\\s+)?\(AUTO)\(A)(?:\\s+(?:rules?|places?|list))?$") != nil
            || match("^(?:set\\s+up|enable|turn\\s+on)\\s+auto(?:matic)?\\s+\(A)\\s+(?:at|for|when\\s+(?:i(?:'m|\\s+am)\\s+)?(?:at\\s+)?)\\s*(?:my\\s+)?home$") != nil
            || match("^(?:add|use|import)\\s+(?:my\\s+)?(?:home\\s+)?address(?:es)?\\s+from\\s+(?:my\\s+)?contacts\\s+(?:to|for)\\s+(?:the\\s+)?\(AUTO)\(A)$") != nil {
            return .importHome
        }

        // "add the address 12 Main Street Springfield to auto ambient as the office"
        if let m = match("^(?:add|save)\\s+(?:the\\s+)?address\\s+(.+?)\\s+(?:to|for)\\s+(?:the\\s+)?\(AUTO)\(A)(?:\\s+(?:rules?|places?|list))?(?:\\s+\(NAME))?$"),
           let address = group(m, 1) {
            return .addAddress(address: address, name: group(m, 2).map(Self.tidyName))
        }

        // "add my current location to auto ambient (as the garage)", also with the name before "to".
        if let m = match("^(?:add|save|put|include)\\s+\(HERE)(?:\\s+\(NAME))?\\s+(?:to|in|into|on|for)\\s+(?:the\\s+)?\(AUTO)\(A)(?:\\s+(?:rules?|places?|list))?(?:\\s+\(NAME))?$") {
            return .addHere(name: (group(m, 1) ?? group(m, 2)).map(Self.tidyName), block: false)
        }
        // "never use ambient mode here", "don't run ambient mode at this location"
        if let m = match("^(?:never|don'?t|do\\s+not)\\s+(?:use|run|turn\\s+on|start|allow)\\s+\(A)\\s+(?:here|at\\s+this\\s+(?:location|place)|in\\s+this\\s+(?:place|location))(?:\\s+\(NAME))?$") {
            return .addHere(name: group(m, 1).map(Self.tidyName), block: true)
        }
        // "add my current location to the ambient block list"
        if let m = match("^(?:add|save|put)\\s+\(HERE)\\s+(?:to|on)\\s+(?:the\\s+)?\(A)\\s+(?:block|blocked|never|no[\\s-]?go|exclusion|exclude|off)(?:\\s+(?:list|zones?|places?|rules?))?(?:\\s+\(NAME))?$") {
            return .addHere(name: group(m, 1).map(Self.tidyName), block: true)
        }
        // "always use ambient mode here", "turn on ambient mode automatically here"
        if let m = match("^(?:always\\s+(?:use|run|turn\\s+on)|auto(?:matic(?:ally)?)?\\s+(?:use|turn\\s+on|start)|(?:turn|switch)\\s+on)\\s+\(A)\\s+(?:auto(?:matic(?:ally)?)?\\s+)?(?:here|at\\s+this\\s+(?:location|place))(?:\\s+\(NAME))?$") {
            return .addHere(name: group(m, 1).map(Self.tidyName), block: false)
        }

        // "remove home from ambient mode", "remove the garage from auto ambient rules", "delete ambient rule garage"
        if let m = match("^(?:remove|delete|forget|drop|take)\\s+(?:the\\s+|my\\s+)?(.+?)\\s+(?:from|off|out\\s+of)\\s+(?:the\\s+)?\(AUTO)\(A)(?:\\s+(?:rules?|places?|list))?$"),
           let name = group(m, 1), !["rule", "place", "location"].contains(name.lowercased()) {
            return .remove(name: Self.tidyName(name))
        }
        if let m = match("^(?:remove|delete|forget)\\s+(?:the\\s+)?\(AUTO)\(A)\\s+(?:rule|place|location)\\s+(?:for\\s+|called\\s+|named\\s+)?(?:the\\s+|my\\s+)?(.+)$"),
           let name = group(m, 1) {
            return .remove(name: Self.tidyName(name))
        }

        // On / off / status. An optional duration: "turn on ambient mode for two hours".
        if let m = match("^(?:(?:turn|switch|set)\\s+on\\s+(?:the\\s+)?\(A)|(?:turn|switch|set)\\s+(?:the\\s+)?\(A)\\s+on|(?:start|enable|activate|begin|go)\\s+(?:to\\s+|into\\s+)?(?:the\\s+)?\(A)|\(A)\\s+on)(?:\\s+for\\s+(.+))?$") {
            if let spoken = group(m, 1) {
                guard let minutes = Self.minutes(from: spoken) else { return nil }
                return .turnOn(minutes: minutes)
            }
            return .turnOn(minutes: nil)
        }
        if match("^(?:(?:turn|switch|set)\\s+off\\s+(?:the\\s+)?\(A)|(?:turn|switch|set)\\s+(?:the\\s+)?\(A)\\s+off|(?:stop|disable|deactivate|end|cancel|exit|leave)\\s+(?:the\\s+)?\(A)|\(A)\\s+off)$") != nil { return .turnOff }
        if match("^(?:is\\s+)?(?:the\\s+)?\(A)\\s+(?:on|off|status|running|active|enabled)$") != nil
            || match("^(?:is|what(?:'s|\\s+is))\\s+(?:the\\s+)?\(A)(?:\\s+(?:on|off|running|active|status|doing))?$") != nil
            || match("^(?:is\\s+)?\(A)\\s+(?:on|off)\\s+right\\s+now$") != nil {
            return .status
        }
        return nil
    }

    /// Things about a saved place that aren't ambient mode: location reminders and arrival briefings.
    enum PlaceCommand: Equatable {
        case reminder(title: String, place: String, arrive: Bool)
        case brief(place: String, on: Bool)
    }

    static func parsePlace(_ text: String) -> PlaceCommand? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".!?,"))
        func match(_ p: String) -> NSTextCheckingResult? {
            try? NSRegularExpression(pattern: p, options: [.caseInsensitive]).firstMatch(in: t, range: NSRange(t.startIndex..., in: t))
        }
        func group(_ m: NSTextCheckingResult, _ i: Int) -> String? {
            guard i < m.numberOfRanges, let r = Range(m.range(at: i), in: t) else { return nil }
            let s = String(t[r]).trimmingCharacters(in: .whitespaces)
            return s.isEmpty ? nil : s
        }
        let ARRIVE = "(?:get|got|arrive|come|go|am|reach|walk)(?:\\s+(?:at|to|in|into))?"
        let LEAVE = "(?:leave|left|depart|am\\s+leaving|walk\\s+out\\s+of)(?:\\s+from)?"
        if let m = match("^(?:brief|update|catch)\\s+me(?:\\s+up)?\\s+when\\s+i\\s+\(ARRIVE)\\s+(?:the\\s+|my\\s+)?(.+)$"), let place = group(m, 1) { return .brief(place: tidyName(place), on: true) }
        if let m = match("^(?:stop|don'?t|do\\s+not)\\s+(?:briefing|brief)\\s+me\\s+(?:when\\s+i\\s+\(ARRIVE)\\s+|at\\s+)(?:the\\s+|my\\s+)?(.+)$"), let place = group(m, 1) { return .brief(place: tidyName(place), on: false) }
        for (arrive, pattern) in [(true, ARRIVE), (false, LEAVE)] {
            if let m = match("^remind\\s+me\\s+(?:to\\s+|about\\s+)?(.+?)\\s+(?:when|as\\s+soon\\s+as|once)\\s+i\\s+\(pattern)\\s+(?:the\\s+|my\\s+)?(.+)$"),
               let title = group(m, 1), let place = group(m, 2) {
                // "get home" arrives as "home"; a leading verb filler like "to" is already removed by the pattern.
                let name = place.lowercased() == "back" ? "home" : place
                return .reminder(title: title.prefix(1).uppercased() + title.dropFirst(), place: tidyName(name), arrive: arrive)
            }
        }
        return nil
    }

    /// "save that to my passwords": hands the last password-like thing you said to the Passwords app (copy, then open it).
    static func isSavePassword(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".!?,"))
        let p = "^(?:save|add|put|send|store)\\s+(?:that|it|this|what\\s+i\\s+just\\s+said)(?:\\s+password)?\\s+(?:to|in|into|on)\\s+(?:my\\s+|the\\s+|apple\\s+)*passwords?(?:\\s+app)?$"
        return t.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "the garage" -> "Garage"; keeps the words as said but drops filler and tidies the case.
    static func tidyName(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?\"'"))
        for prefix in ["the ", "my ", "our "] where s.lowercased().hasPrefix(prefix) { s = String(s.dropFirst(prefix.count)) }
        s = s.replacingOccurrences(of: "\\s+(?:please|for me)$", with: "", options: [.regularExpression, .caseInsensitive])
        guard !s.isEmpty else { return raw }
        return s.split(separator: " ").map { w in w.prefix(1).uppercased() + w.dropFirst() }.joined(separator: " ").prefix(40).description
    }

    private static let numberWords: [String: Double] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "fifteen": 15, "twenty": 20, "thirty": 30, "forty-five": 45, "forty five": 45, "sixty": 60, "ninety": 90,
    ]

    /// "two hours", "30 minutes", "an hour", "half an hour", "an hour and a half" -> minutes (5 ... 720). Nil if it isn't a length of time.
    static func minutes(from spoken: String) -> Int? {
        let s = spoken.lowercased().trimmingCharacters(in: .whitespaces)
        if s.contains("half an hour") || s.contains("half hour") { return 30 }
        guard let re = try? NSRegularExpression(pattern: "^(\\d+(?:\\.\\d+)?|[a-z]+(?:[ -]five)?)\\s*(hours?|hrs?|h|minutes?|mins?|m)\\b(?:\\s+and\\s+a\\s+half)?"),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let nr = Range(m.range(at: 1), in: s), let ur = Range(m.range(at: 2), in: s) else { return nil }
        let word = String(s[nr])
        guard let n = Double(word) ?? numberWords[word] else { return nil }
        let isHours = s[ur].hasPrefix("h")
        var total = isHours ? n * 60 : n
        if s.contains("and a half"), isHours { total += 30 }
        guard total >= 1 else { return nil }
        return Int(min(720, max(5, total.rounded())))
    }
}
