//
//  KeychainService.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import Security

struct Credential: Equatable {
    var username: String
    var password: String
}

/// Stores credentials in the login keychain as generic passwords.
/// Accounts are the machine UUID (or `default`) so DHCP address changes don't orphan them.
enum KeychainService {
    enum Kind: String {
        case screenSharing = "com.remoteapp.vnc"
        case ssh = "com.remoteapp.ssh"
        case keyPassphrase = "com.remoteapp.ssh-key"
    }

    static let defaultAccount = "default"

    private static func baseQuery(_ kind: Kind, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: kind.rawValue,
         kSecAttrAccount as String: account]
    }

    @discardableResult
    static func save(_ credential: Credential, kind: Kind, account: String, label: String) -> Bool {
        let payload: [String: String] = ["u": credential.username, "p": credential.password]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        let query = baseQuery(kind, account: account)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: "Remote Control – \(label)",
            kSecAttrDescription as String: kind == .ssh ? "SSH password" : (kind == .screenSharing ? "Screen sharing password" : "SSH key passphrase"),
            kSecAttrGeneric as String: Data(credential.username.utf8)
        ]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(attrs) { $1 }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    static func load(kind: Kind, account: String) -> Credential? {
        var q = baseQuery(kind, account: account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }
        return Credential(username: obj["u"] ?? "", password: obj["p"] ?? "")
    }

    static func exists(kind: Kind, account: String) -> Bool {
        var q = baseQuery(kind, account: account)
        q[kSecReturnAttributes as String] = true
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    @discardableResult
    static func delete(kind: Kind, account: String) -> Bool {
        let status = SecItemDelete(baseQuery(kind, account: account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Machine-specific credential, falling back to the default credential.
    static func resolve(kind: Kind, machine: Machine) -> Credential? {
        load(kind: kind, account: machine.id.uuidString) ?? load(kind: kind, account: defaultAccount)
    }

    static func resolvedAccount(kind: Kind, machine: Machine) -> String? {
        if exists(kind: kind, account: machine.id.uuidString) { return machine.id.uuidString }
        if exists(kind: kind, account: defaultAccount) { return defaultAccount }
        return nil
    }
}
