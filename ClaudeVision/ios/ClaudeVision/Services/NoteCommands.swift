import Foundation

/// Settings → Notes.
struct NotesSettings: Codable, Equatable {
    /// The word after the wake word that starts a one-line note: "Hey Ava, note: call the plumber".
    var noteWord = "note"
    /// Say out loud that notes are being taken when a meeting starts.
    var announce = true
    /// Keep the transcript with the finished note. Off: only the summary is saved.
    var keepTranscript = false
    /// Ask before a meeting on your calendar starts: "Take notes for ...?".
    var offerBeforeMeetings = false
    /// "off", "video" (meetings with a call link) or "all": start by itself, still with the tone and banner.
    var autoStart = "off"
    /// Meetings whose title contains any of these are never offered or started.
    var skipWords = "private, confidential, HR, legal, medical, therapy"
    /// After a work call ends, listen for a spoken note about it (iOS never lets an app hear the call itself).
    var callNotes = true
    /// "incoming" or "both".
    var callDirections = "incoming"
    /// Automatic starts (calls, and calendar meetings set to start by themselves) only happen during work hours.
    var workHoursOnly = true
    /// Calendar weekday numbers, 1 = Sunday ... 7 = Saturday.
    var workDays: [Int] = [2, 3, 4, 5, 6]
    /// Minutes after midnight.
    var workStart = 9 * 60
    var workEnd = 17 * 60 + 30
    /// Meeting action items also become Reminders (in a list called "Agent Vision").
    var remindersFromMeetings = false
    /// "Remind me to ..." and "add to my calendar ..." by voice (needs Reminders / Calendar access, asked when first used).
    var voiceCapture = true
    /// Write the day's agenda and reminders into a Daily note in the vault.
    var dailyNote = false
    /// Also copy finished meeting notes into Apple Notes (Mac only).
    var appleNotesCopy = false

    enum CodingKeys: String, CodingKey {
        case noteWord, announce, keepTranscript, offerBeforeMeetings, autoStart, skipWords
        case callNotes, callDirections, workHoursOnly, workDays, workStart, workEnd
        case remindersFromMeetings, voiceCapture, dailyNote, appleNotesCopy
    }
    init() {}
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        noteWord = try c.decodeIfPresent(String.self, forKey: .noteWord) ?? noteWord
        announce = try c.decodeIfPresent(Bool.self, forKey: .announce) ?? announce
        keepTranscript = try c.decodeIfPresent(Bool.self, forKey: .keepTranscript) ?? keepTranscript
        offerBeforeMeetings = try c.decodeIfPresent(Bool.self, forKey: .offerBeforeMeetings) ?? offerBeforeMeetings
        autoStart = try c.decodeIfPresent(String.self, forKey: .autoStart) ?? autoStart
        skipWords = try c.decodeIfPresent(String.self, forKey: .skipWords) ?? skipWords
        callNotes = try c.decodeIfPresent(Bool.self, forKey: .callNotes) ?? callNotes
        callDirections = try c.decodeIfPresent(String.self, forKey: .callDirections) ?? callDirections
        workHoursOnly = try c.decodeIfPresent(Bool.self, forKey: .workHoursOnly) ?? workHoursOnly
        workDays = try c.decodeIfPresent([Int].self, forKey: .workDays) ?? workDays
        workStart = try c.decodeIfPresent(Int.self, forKey: .workStart) ?? workStart
        workEnd = try c.decodeIfPresent(Int.self, forKey: .workEnd) ?? workEnd
        remindersFromMeetings = try c.decodeIfPresent(Bool.self, forKey: .remindersFromMeetings) ?? remindersFromMeetings
        voiceCapture = try c.decodeIfPresent(Bool.self, forKey: .voiceCapture) ?? voiceCapture
        dailyNote = try c.decodeIfPresent(Bool.self, forKey: .dailyNote) ?? dailyNote
        appleNotesCopy = try c.decodeIfPresent(Bool.self, forKey: .appleNotesCopy) ?? appleNotesCopy
    }

    /// True when automatic starts are allowed at this moment.
    func isWorkTime(_ date: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard workHoursOnly else { return true }
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday, workDays.contains(weekday) else { return false }
        let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return workStart <= workEnd ? (minutes >= workStart && minutes < workEnd) : (minutes >= workStart || minutes < workEnd)
    }

    var skipList: [String] {
        skipWords.split(whereSeparator: { ",;\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }
}

enum NoteCommand: Equatable {
    case quick(String)
    case startMeeting(title: String?)
    case stopMeeting
    /// "Remind me to call Bob tomorrow at 3": a reminder, with a due time if one was said.
    case reminder(title: String, due: Date?, hasTime: Bool)
    /// "Add to my calendar lunch with Dana Friday at noon".
    case event(title: String, start: Date, minutes: Int, allDay: Bool)
    /// A calendar request with no date in it.
    case needsDate(title: String)

    /// Reads what was said after the wake word. Only ever used for speech that is certainly yours.
    static func parse(_ text: String, noteWord: String = "note") -> NoteCommand? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        guard !t.isEmpty else { return nil }
        let word = NSRegularExpression.escapedPattern(for: noteWord.trimmingCharacters(in: .whitespaces).lowercased().isEmpty ? "note" : noteWord.trimmingCharacters(in: .whitespaces).lowercased())

        func match(_ pattern: String) -> NSTextCheckingResult? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            return re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t))
        }
        func group(_ m: NSTextCheckingResult, _ i: Int) -> String? {
            guard i < m.numberOfRanges, let r = Range(m.range(at: i), in: t) else { return nil }
            return String(t[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if match("^(?:stop|end|finish)\\s+(?:the\\s+)?(?:meeting\\s+)?(?:notes?|note[- ]?taking|taking\\s+notes)$") != nil { return .stopMeeting }

        if let m = match("^(?:start|begin|take)\\s+(?:taking\\s+)?(?:the\\s+)?(?:meeting\\s+)?notes?(?:\\s+(?:for|on|about)\\s+(.+))?$") {
            let title = group(m, 1).flatMap { $0.isEmpty ? nil : $0 }
            return .startMeeting(title: title)
        }

        if let m = match("^(?:remind\\s+me\\s+(?:to\\s+|about\\s+|that\\s+)?|(?:add|create|make|set|put)\\s+(?:a\\s+)?reminder(?:\\s+(?:to|for|that))?[:,]?\\s*|reminder[:,]\\s*)(.+)$"),
           let body = group(m, 1), !body.isEmpty {
            let found = DateText.find(in: body)
            let title = DateText.title(body, removing: found?.range)
            return title.isEmpty ? nil : .reminder(title: title, due: found?.date, hasTime: found?.hasTime ?? false)
        }

        // "put the dentist on my calendar on January 12"
        if let m = match("^(?:add|put|schedule|book)\\s+(.+?)\\s+(?:to|on|in)\\s+my\\s+calendar(?:\\s+(.+))?$"),
           let thing = group(m, 1) {
            let body = [thing, group(m, 2)].compactMap { $0 }.joined(separator: " ")
            guard let found = DateText.find(in: body) else { return .needsDate(title: thing) }
            let title = DateText.title(body, removing: found.range)
            return title.isEmpty ? nil : .event(title: title, start: found.date, minutes: found.minutes, allDay: !found.hasTime)
        }

        if let m = match("^(?:(?:add|put|create|schedule|book|set\\s+up)\\s+(?:an?\\s+)?(?:(?:event|meeting|appointment|call)\\s+)?(?:(?:to|on|in)\\s+)?(?:my\\s+)?calendar[:,]?\\s*|calendar[:,]\\s*|(?:add|create)\\s+an?\\s+(?:event|appointment)[:,]?\\s*|schedule\\s+(?:an?\\s+)?)(.+)$"),
           let body = group(m, 1), !body.isEmpty {
            guard let found = DateText.find(in: body) else { return .needsDate(title: body) }
            let title = DateText.title(body, removing: found.range)
            return title.isEmpty ? nil : .event(title: title, start: found.date, minutes: found.minutes, allDay: !found.hasTime)
        }

        // "note: call Bob", "take a note, call Bob", "quick note to self buy milk", "note that the budget is 4k"
        if let m = match("^(?:(?:take|make|add|save|write)\\s+(?:a\\s+)?)?(?:quick\\s+)?\(word)s?(?:\\s+to\\s+self)?(?:\\s*[:,\\-]\\s*|\\s+)(?:that\\s+)?(.+)$"),
           var body = group(m, 1), !body.isEmpty {
            body = body.prefix(1).uppercased() + body.dropFirst()
            return .quick(body)
        }
        return nil
    }
}

/// Removes things that look like card numbers, ID numbers, keys and spoken passwords before anything is stored or sent.
/// Finds a date or time in a spoken sentence with Apple's date detector (on the phone, no network).
enum DateText {
    struct Found { let date: Date; let range: Range<String.Index>; let minutes: Int; let hasTime: Bool }

    static func find(in text: String) -> Found? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let m = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let date = m.date, let range = Range(m.range, in: text) else { return nil }
        let said = text[range].lowercased()
        let timeWords = ["am", "pm", "a.m", "p.m", "noon", "midnight", "o'clock", ":", "morning", "afternoon", "evening", "tonight"]
        let hasTime = said.range(of: "\\b\\d{1,2}\\b", options: .regularExpression) != nil && timeWords.contains(where: { said.contains($0) })
            || timeWords.dropFirst(2).contains(where: { said.contains($0) && $0 != ":" }) || said.contains(":")
        let minutes = m.duration > 0 ? Int(m.duration / 60) : 60
        return Found(date: date, range: range, minutes: max(15, minutes), hasTime: hasTime)
    }

    /// The sentence without the date words, tidied: "call Bob tomorrow at 3pm" -> "Call Bob".
    static func title(_ text: String, removing range: Range<String.Index>?) -> String {
        var t = text
        if let range { t.removeSubrange(range) }
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        // dangling joiners left behind by the removed date
        t = t.replacingOccurrences(of: "\\s+(?:on|at|by|for|in|to|from|until)$", with: "", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "^(?:on|at|by|for|in|to)\\s+", with: "", options: [.regularExpression, .caseInsensitive])
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-"))
        return t.prefix(1).uppercased() + t.dropFirst()
    }
}

enum Redactor {
    private static func luhn(_ digits: [Int]) -> Bool {
        var sum = 0
        for (i, d) in digits.reversed().enumerated() {
            var v = d
            if i % 2 == 1 { v *= 2; if v > 9 { v -= 9 } }
            sum += v
        }
        return sum % 10 == 0
    }

    static func clean(_ text: String) -> String {
        var s = text
        func replace(_ pattern: String, _ template: String, options: NSRegularExpression.Options = []) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
        }
        // Card numbers: 13 to 19 digits that pass the Luhn check.
        if let re = try? NSRegularExpression(pattern: "\\b\\d(?:[ -]?\\d){12,18}\\b") {
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
                guard let r = Range(m.range, in: s) else { continue }
                let digits = s[r].compactMap { $0.wholeNumberValue }
                if (13...19).contains(digits.count), luhn(digits) { s.replaceSubrange(r, with: "[card number]") }
            }
        }
        replace("\\b\\d{3}-\\d{2}-\\d{4}\\b", "[ID number]")
        replace("\\b(?:sk|pk|rk)-[A-Za-z0-9_-]{16,}\\b", "[secret]")
        replace("\\bgh[pousr]_[A-Za-z0-9]{20,}\\b", "[secret]")
        replace("\\bAKIA[0-9A-Z]{16}\\b", "[secret]")
        replace("\\bxox[baprs]-[A-Za-z0-9-]{10,}\\b", "[secret]")
        replace("\\beyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\b", "[secret]")
        replace("\\b[A-Za-z0-9+/=_-]{40,}\\b", "[secret]")
        replace("\\b(password|passcode|pin|secret|api key|token)(\\s*(?:is|:|=)?\\s+)(\\S+)", "$1$2[hidden]", options: [.caseInsensitive])
        return s
    }
}

enum MeetingChunker {
    /// Splits a transcript into pieces of at most `maxChars`, at sentence ends where possible.
    static func chunks(_ transcript: String, maxChars: Int = 2800) -> [String] {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > maxChars else { return text.isEmpty ? [] : [text] }
        var result: [String] = []
        var current = ""
        let sentences = text.split(omittingEmptySubsequences: true, whereSeparator: { ".!?\n".contains($0) })
        for raw in sentences {
            let s = raw.trimmingCharacters(in: .whitespaces) + ". "
            if current.count + s.count > maxChars, !current.isEmpty { result.append(current.trimmingCharacters(in: .whitespaces)); current = "" }
            // A single run-on longer than the limit is cut by length.
            var rest = Substring(s)
            while rest.count > maxChars { result.append(String(rest.prefix(maxChars))); rest = rest.dropFirst(maxChars) }
            current += rest
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { result.append(current.trimmingCharacters(in: .whitespaces)) }
        return result
    }
}
