//
//  KeychainService.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import Security

/// A username and password pair.
struct Credential: Equatable {
    var username: String
    var password: String
}

/// Stores credentials in the login keychain as generic passwords.
/// Accounts are the machine UUID (or `default`) so DHCP address changes don't orphan them.
/// Don't change the `Kind` service names: existing items are looked up by them.
enum KeychainService {
    /// Which credential an item holds; the raw value is the Keychain service name.
    enum Kind: String {
        case screenSharing = "com.remoteapp.vnc"
        case ssh = "com.remoteapp.ssh"
        case keyPassphrase = "com.remoteapp.ssh-key"
    }

    /// Account for the credential used by any machine without its own.
    static let defaultAccount = "default"

    /// The attributes that identify one item: class, service and account.
    private static func baseQuery(_ kind: Kind, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: kind.rawValue,
         kSecAttrAccount as String: account]
    }

    /// Saves or replaces a credential. Returns false if the Keychain refused it.
    @discardableResult
    static func save(_ credential: Credential, kind: Kind, account: String, label: String) -> Bool {
        // Username and password go in one JSON blob so a single read returns both.
        let payload: [String: String] = ["u": credential.username, "p": credential.password]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        let query = baseQuery(kind, account: account)
        // Label and description are what Keychain Access shows; the username is also kept in the
        // generic attribute so it can be seen without unlocking the secret.
        let description = kind == .ssh ? "SSH password" : (kind == .screenSharing ? "Screen sharing password" : "SSH key passphrase")
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: "Remote Control – \(label)",
            kSecAttrDescription as String: description,
            kSecAttrGeneric as String: Data(credential.username.utf8)
        ]
        // Update in place first so an existing item keeps its access list; add only if it's missing.
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(attrs) { $1 }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    /// Reads a credential; this may show a Keychain prompt if the item's access list requires it.
    static func load(kind: Kind, account: String) -> Credential? {
        var q = baseQuery(kind, account: account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }
        return Credential(username: obj["u"] ?? "", password: obj["p"] ?? "")
    }

    /// Whether an item exists, checked without reading the secret or showing any prompt.
    static func exists(kind: Kind, account: String) -> Bool {
        var q = baseQuery(kind, account: account)
        q[kSecReturnAttributes as String] = true
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        // errSecInteractionNotAllowed means the item is there but would need a prompt to access.
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    /// Deletes an item. Succeeds if it was already gone.
    @discardableResult
    static func delete(kind: Kind, account: String) -> Bool {
        let status = SecItemDelete(baseQuery(kind, account: account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Machine-specific credential, falling back to the default credential.
    static func resolve(kind: Kind, machine: Machine) -> Credential? {
        load(kind: kind, account: machine.id.uuidString) ?? load(kind: kind, account: defaultAccount)
    }

    /// The account that `resolve` would use, found without reading any secret.
    static func resolvedAccount(kind: Kind, machine: Machine) -> String? {
        if exists(kind: kind, account: machine.id.uuidString) { return machine.id.uuidString }
        if exists(kind: kind, account: defaultAccount) { return defaultAccount }
        return nil
    }
}
