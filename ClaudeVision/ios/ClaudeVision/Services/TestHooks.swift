#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Simulator-only hooks for end-to-end tests (see ClaudeVision/tools/test-rig.ts).
/// Read from the environment; compiled out of device and release builds.
enum TestHooks {
    private static var env: [String: String] { ProcessInfo.processInfo.environment }

    static func apply(to config: inout ClaudeConfig) {
        guard let host = env["VC_HOST"], let file = env["VC_TOKEN_FILE"],
              let token = try? String(contentsOfFile: file, encoding: .utf8) else { return }
        config.gatewayHost = host
        config.awayHost = ""
        config.gatewayPort = Int(env["VC_PORT"] ?? "") ?? config.gatewayPort
        config.channelToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        config.homeAssistantURL = ""
        if let brain = env["VC_BRAIN"] { config.brainProvider = brain }
        if env["VC_PHONE_ACTIONS"] == "1" { config.allowPhoneActions = true }
        if env["VC_DIGEST"] == "1" { config.notes.dailyNote = true }
        config.beta = BetaFeatures()
        let on = Set((env["VC_BETA"] ?? "").split(separator: ",").map(String.init))
        config.beta.enabled = !on.isEmpty
        config.beta.quickAnswers = on.contains("quickAnswers")
        config.beta.quickSend = on.contains("quickSend")
        config.beta.smartPause = on.contains("smartPause")
        config.beta.acknowledge = on.contains("ack")
        config.beta.fastFirstReply = on.contains("firstReply")
        config.beta.briefAnswers = on.contains("brief")
        config.beta.stayAlive = on.contains("stayAlive")
        config.beta.bargeIn = on.contains("bargeIn")
        config.beta.onDeviceSTT = on.contains("speech")
        print("[Test] Using test server \(host):\(config.gatewayPort), beta: \(on.sorted().joined(separator: ","))")
    }

    /// VC_NOTE_QUICK="text" and VC_MEETING="part one|part two": exercise quick notes and meeting notes.
    @MainActor
    static func autoNotes(_ model: SessionViewModel) {
        let quick = env["VC_NOTE_QUICK"]
        let meeting = env["VC_MEETING"].map { $0.split(separator: "|").map(String.init) }
        guard quick != nil || meeting != nil || env["VC_CALL"] != nil || env["VC_SAY"] != nil || env["VC_DIGEST"] != nil || env["VC_HISTORY"] != nil || env["VC_INTENT_ASK"] != nil || env["VC_INTENT_NOTE"] != nil || env["VC_INTENT_ACTION"] != nil else { return }
        Task { @MainActor in await model.testNotes(quick: quick, meeting: meeting) }
    }

    /// VC_OPENMIC=1: the messages in VC_SEND go out as open-microphone speech (the assistant may stay silent).
    /// VC_SEND="first|second": typed into the chat one after another once connected.
    @MainActor
    static func autoSend(_ model: SessionViewModel) {
        guard let script = env["VC_SEND"] else { return }
        let lines = script.split(separator: "|").map(String.init)
        Task { @MainActor in
            for _ in 0..<60 where !model.isConnected { try? await Task.sleep(for: .seconds(1)) }
            for line in lines {
                if line == "@reply" {
                    model.setReply(model.transcript.last(where: { $0.role == .assistant }))
                    try? await Task.sleep(for: .seconds(4))
                    continue
                }
                try? await Task.sleep(for: .seconds(3))
                await model.sendText(line, openMic: env["VC_OPENMIC"] == "1")
                for _ in 0..<30 where model.isProcessing { try? await Task.sleep(for: .seconds(1)) }
                try? await Task.sleep(for: .seconds(6))
            }
            print("[Test] script done")
        }
    }
}
#endif
