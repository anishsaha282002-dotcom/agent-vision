import Foundation
import AVFoundation
import UIKit
import MediaPlayer
import UserNotifications

/// Keeps the voice session alive when the app isn't in front.
/// - Always on (safe): short background-task grace periods, audio recovery after calls/Siri/route resets.
/// - Beta "stay alive": a silent looping sound so iOS never suspends the app, plus lock-screen and
///   AirPods controls (Now Playing card + remote commands).
@MainActor
final class BackgroundKeeper {
    static let shared = BackgroundKeeper()
    private init() {}

    // MARK: Grace periods

    private var tasks: [String: UIBackgroundTaskIdentifier] = [:]

    /// Ask iOS for extra time (about 30 s) to finish something, e.g. sending a request, while backgrounded.
    func beginTask(_ name: String) {
        endTask(name)
        tasks[name] = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.endTask(name)
        }
    }

    func endTask(_ name: String) {
        if let id = tasks.removeValue(forKey: name), id != .invalid {
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    // MARK: Silent keep-alive

    private var player: AVAudioPlayer?
    var isKeepingAlive: Bool { player?.isPlaying == true }

    /// A looping buffer of near-silence (±2 LSB dither, so the system treats it as real audio).
    private static func silentWAV(seconds: Double = 2, rate: Int = 16000) -> Data {
        let n = Int(Double(rate) * seconds)
        var pcm = [Int16](repeating: 0, count: n)
        for i in 0..<n { pcm[i] = (i % 2 == 0) ? 2 : -2 }
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + n * 2)); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(n * 2))
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    func startKeepAlive() {
        guard player?.isPlaying != true else { return }
        // iOS only keeps an app running in the background for audio that plays in a playback-capable,
        // active session. Before the mic has started the session is still the default (ambient), and
        // the "keep-alive" would let the app be suspended and the connection to the Mac die.
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord && session.category != .playback {
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        try? session.setActive(true)
        do {
            let p = try AVAudioPlayer(data: Self.silentWAV())
            p.numberOfLoops = -1
            p.volume = 0.05
            p.prepareToPlay()
            p.play()
            player = p
            print("[Background] Silent keep-alive started (audio session: \(session.category.rawValue), active audio: \(p.isPlaying))")
        } catch {
            print("[Background] Keep-alive failed: \(error.localizedDescription)")
        }
    }

    func stopKeepAlive() {
        guard player != nil else { return }
        player?.stop()
        player = nil
        print("[Background] Silent keep-alive stopped")
    }

    /// iOS sometimes pauses it after an interruption; call after audio recovery.
    func ensureKeepAlive() {
        if let p = player, !p.isPlaying { p.play() }
    }

    // MARK: Lock screen / AirPods controls

    private var remoteInstalled = false
    var onRemoteToggle: (() -> Void)?

    func setNowPlaying(title: String, status: String) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: status,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyIsLiveStream: true,
        ]
    }

    func installRemoteControls() {
        guard !remoteInstalled else { return }
        remoteInstalled = true
        let c = MPRemoteCommandCenter.shared()
        for command in [c.togglePlayPauseCommand, c.playCommand, c.pauseCommand] {
            command.isEnabled = true
            command.addTarget { [weak self] _ in
                Task { @MainActor in self?.onRemoteToggle?() }
                return .success
            }
        }
    }

    func removeRemoteControls() {
        guard remoteInstalled else { return }
        remoteInstalled = false
        let c = MPRemoteCommandCenter.shared()
        for command in [c.togglePlayPauseCommand, c.playCommand, c.pauseCommand] {
            command.removeTarget(nil)
            command.isEnabled = false
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: Disconnect alerts

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            print("[Background] Notification permission: \(granted)")
        }
    }

    func notifyDisconnected(_ text: String) {
        let content = UNMutableNotificationContent()
        content.title = "Ava is offline"
        content.body = text
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let req = UNNotificationRequest(identifier: "visionclaude.disconnected", content: content,
                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
        UNUserNotificationCenter.current().add(req)
    }

    /// An answer that arrived while the app was not on screen, so it is not missed.
    func notifyReply(_ text: String) {
        let content = UNMutableNotificationContent()
        content.title = "Ava"
        content.body = String(text.prefix(240))
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.threadIdentifier = "ava.reply"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "visionclaude.reply.\(UUID().uuidString)", content: content,
                                                                     trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
    }

    func clearDisconnectedNotice() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["visionclaude.disconnected"])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["visionclaude.disconnected"])
    }
}
