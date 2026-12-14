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

    /// VC_SEND="first|second": typed into the chat one after another once connected.
    @MainActor
    static func autoSend(_ model: SessionViewModel) {
        guard let script = env["VC_SEND"] else { return }
        let lines = script.split(separator: "|").map(String.init)
        Task { @MainActor in
            for _ in 0..<60 where !model.isConnected { try? await Task.sleep(for: .seconds(1)) }
            for line in lines {
                try? await Task.sleep(for: .seconds(3))
                await model.sendText(line)
                for _ in 0..<30 where model.isProcessing { try? await Task.sleep(for: .seconds(1)) }
                try? await Task.sleep(for: .seconds(6))
            }
            print("[Test] script done")
        }
    }
}
#endif
