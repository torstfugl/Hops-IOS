import CryptoKit
import Foundation
import Security

/// The signed-in Google session: the youtube.com cookies the sign-in captured, and which
/// account (and brand channel) they are for. Ported from `Session` in src/webmusic.rs.
struct Session: Codable, Equatable {
    var cookie: String
    var sessionIndex: Int = 0
    /// Brand channel to act as (X-Goog-PageId), when it isn't the account's own.
    var pageId: String?
    /// The signed-in browser's visitor ID: signed-in requests carry it, as the site's do.
    var visitorData: String?

    func get(_ name: String) -> String? {
        for part in cookie.split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces)
            if kv.hasPrefix(name + "=") { return String(kv.dropFirst(name.count + 1)) }
        }
        return nil
    }

    /// `SAPISIDHASH` authorization, as the web clients send it.
    func authorization(origin: String) throws -> String {
        let ts = Int(Date().timeIntervalSince1970)
        let schemes = [("SAPISIDHASH", "SAPISID"), ("SAPISID1PHASH", "__Secure-1PAPISID"), ("SAPISID3PHASH", "__Secure-3PAPISID")]
        var parts = [String]()
        for (scheme, name) in schemes {
            guard let sid = get(name) else { continue }
            let digest = Insecure.SHA1.hash(data: Data("\(ts) \(sid) \(origin)".utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            parts.append("\(scheme) \(ts)_\(hex)")
        }
        guard !parts.isEmpty else { throw PlaybackError.network("The sign-in has no SAPISID cookie.") }
        return parts.joined(separator: " ")
    }

    /// Google keeps a session alive by replacing its cookies as it's used, and treats a
    /// copy that never takes the new ones as stolen: the session with these cookies applied
    /// (youtube.com-wide ones only, deletions left out), when they change anything.
    func updated(with cookies: [HTTPCookie]) -> Session? {
        var jar: [(String, String)] = cookie.split(separator: ";").compactMap { part in
            let kv = part.trimmingCharacters(in: .whitespaces)
            guard let eq = kv.firstIndex(of: "=") else { return nil }
            return (String(kv[..<eq]), String(kv[kv.index(after: eq)...]))
        }
        var changed = false
        for c in cookies {
            let domain = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            guard domain.lowercased() == "youtube.com", !c.value.isEmpty else { continue }
            if let exp = c.expiresDate, exp < Date() { continue }
            if let i = jar.firstIndex(where: { $0.0 == c.name }) {
                if jar[i].1 != c.value { jar[i].1 = c.value; changed = true }
            } else {
                jar.append((c.name, c.value))
                changed = true
            }
        }
        guard changed else { return nil }
        var next = self
        next.cookie = jar.map { "\($0.0)=\($0.1)" }.joined(separator: "; ")
        return next
    }
}

/// The session lives in the Keychain, readable once the phone has been unlocked after a
/// restart, so playback and refreshes keep working with the screen locked.
enum Keychain {
    private static let service = "dev.hops.session"

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    @discardableResult
    static func save(_ data: Data, account: String = "google") -> Bool {
        SecItemDelete(base(account) as CFDictionary)
        var add = base(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func load(account: String = "google") -> Data? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func delete(account: String = "google") {
        SecItemDelete(base(account) as CFDictionary)
    }
}
