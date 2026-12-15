import Foundation
import Security

/// The few things the phone and the watch tell each other (WatchConnectivity keys).
enum WatchKey {
    static let approvals = "approvals"          // [[String: Any]] pending approvals (application context)
    static let hosts = "hosts"                  // [String] Mac addresses to try, home first
    static let port = "port"
    static let token = "token"
    static let agent = "agent"                  // the assistant's name
    static let answer = "answer"                // watch -> phone: approval id
    static let behavior = "behavior"            // "allow" / "deny"
    static let command = "command"              // watch -> phone: "ask" | "note" | "listen" | "meeting"
    static let text = "text"
    static let reply = "reply"                  // phone -> watch: the answer to "ask"
}

/// A small Keychain box. The phone app and its extensions share one access group (Info.plist `VCKeychainGroup`);
/// the watch app uses its own.
enum SharedKeychain {
    private static var group: String? { Bundle.main.object(forInfoDictionaryKey: "VCKeychainGroup") as? String }

    private static func base(_ account: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "visionclaude.shared", kSecAttrAccount as String: account]
        if let group, !group.isEmpty, !group.contains("$(") { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    static func save(_ value: String, account: String) {
        let base = base(account)
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(account: String) -> String {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }
}
